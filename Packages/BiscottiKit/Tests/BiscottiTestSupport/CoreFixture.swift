import AppCore
import AudioCapture
import AudioImport
import Calendar
import DataStore
import Foundation
import Intelligence
import LocalLLM
import MCPServer
import MeetingCatalog
import MeetingDetection
import Notifications
import Permissions
import Recording
import TranscriptionService
import UserNotifications
import Vocabulary

/// Bundles all test dependencies for AppCore-based tests.
///
/// Provides a pre-wired `AppCore` with in-memory storage and configurable
/// fakes. Shared across all UI and integration test targets.
@MainActor
public struct CoreFixture {
    public let core: AppCore
    public let store: DataStore
    public let fakeRecorder: FakeRecorder
    public let fakeEngine: FakeTranscriber
    public let storageRoot: URL
    public let permissions: Permissions
    public let calendarService: CalendarService
    public let fakeEventStore: FakeEventStore
    public let detector: MeetingDetector
    public let notificationService: NotificationService
    public let fakeNotificationCenter: FakeTestNotificationCenter
    public let fakeActivitySource: FakeActivitySource
    public let fakeScheduler: FakeScheduler?
    public let intelligence: Intelligence
    public let modelManager: ModelManager
    public let fakeLLMRunner: FakeCoreLLMRunner
    public let fakeModelProvider: FakeCoreModelProvider
    public let speechEngines: SpeechEngineManager
    public let fakeAppleSpeech: FakeAppleSpeech
    public let managerEngine: FakeTranscriber
    public let fakeAudioConverter: FakeAudioConverter

    public func cleanup() {
        try? FileManager.default.removeItem(at: storageRoot)
    }

    /// Persists an explicit speech-engine selection and refreshes the
    /// manager, so `speechEngines.target` follows it even when the engine
    /// is not yet downloaded (which `choose(_:)` would refuse).
    public func selectSpeechEngine(_ engine: SpeechEngine) async throws {
        try await store.updateSettings { $0.sttEngineSelection = engine.rawValue }
        await speechEngines.refresh()
    }

    /// Creates a meeting with present audio files and returns its ID.
    ///
    /// - Parameters:
    ///   - title: The meeting title.
    ///   - recordingDuration: Optional wall-clock recording duration (seconds).
    ///     When non-nil, stored via `setRecordingDuration(_:for:)`.
    public func createMeetingWithAudio(
        title: String = "Test Meeting",
        recordingDuration: TimeInterval? = nil
    ) async throws -> UUID {
        let meetingID = try await store.createMeeting(title: title)
        let micRef = AudioFileRef(
            role: .mic,
            path: "/tmp/test/mic.aac",
            byteSize: 1024,
            isPresent: true
        )
        let sysRef = AudioFileRef(
            role: .system,
            path: "/tmp/test/system.aac",
            byteSize: 2048,
            isPresent: true
        )
        try await store.attachAudio([micRef, sysRef], to: meetingID)
        if let recordingDuration {
            try await store.setRecordingDuration(
                recordingDuration, for: meetingID
            )
        }
        return meetingID
    }

    /// Creates an imported meeting (system-only audio, placeholder title).
    public func createImportedMeetingWithAudio(
        title: String = "Imported from test.m4a",
        duration: TimeInterval = 120
    ) async throws -> UUID {
        let meetingID = UUID()
        try await store.createImportedMeeting(
            id: meetingID,
            title: title,
            start: Date(),
            duration: duration,
            audioPath: "/tmp/test/system.aac",
            audioByteSize: 2048
        )
        return meetingID
    }
}

/// A configurable fake EventStore for tests.
public final class FakeEventStore: EventStoreProviding,
    @unchecked Sendable
{
    public var authStatus: CalendarAuthStatus
    public var requestAccessResult: Bool
    public var calendarInfos: [CalendarInfo]
    public var eventDTOs: [EKEventDTO]
    public var refreshResult: EKEventDTO?

    public init(
        authStatus: CalendarAuthStatus = .authorized,
        requestAccessResult: Bool = true,
        calendarInfos: [CalendarInfo] = [],
        eventDTOs: [EKEventDTO] = [],
        refreshResult: EKEventDTO? = nil
    ) {
        self.authStatus = authStatus
        self.requestAccessResult = requestAccessResult
        self.calendarInfos = calendarInfos
        self.eventDTOs = eventDTOs
        self.refreshResult = refreshResult
    }

    public func authorizationStatus() -> CalendarAuthStatus {
        authStatus
    }

    public func requestAccess() async throws -> Bool {
        requestAccessResult
    }

    public func calendars() -> [CalendarInfo] {
        calendarInfos
    }

    public func events(
        in _: DateInterval, calendars _: [String]?
    ) -> [EKEventDTO] {
        eventDTOs
    }

    public func refreshEvent(
        eventIdentifier _: String, occurrenceStart _: Date
    ) -> EKEventDTO? {
        refreshResult
    }
}

// MARK: - FakeScheduler

/// Controllable scheduler for deterministic timer tests.
///
/// Records `sleep` calls and lets tests advance time explicitly via
/// `advance(by:)` to fire pending sleeps.
@MainActor
public final class FakeScheduler: AppScheduler, @unchecked Sendable {
    private var currentInstant: ContinuousClock.Instant
    private var pendingSleeps: [(
        deadline: ContinuousClock.Instant,
        continuation: CheckedContinuation<Void, any Error>
    )] = []

    public init(
        now: ContinuousClock.Instant = ContinuousClock.now
    ) {
        currentInstant = now
    }

    public func sleep(for duration: Duration) async throws {
        let deadline = currentInstant + duration
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            pendingSleeps.append(
                (deadline: deadline, continuation: continuation)
            )
        }
    }

    public nonisolated func now() -> ContinuousClock.Instant {
        // Called from nonisolated context; safe because tests run
        // single-threaded on MainActor.
        MainActor.assumeIsolated { currentInstant }
    }

    /// Advance time and resume all sleeps whose deadlines have elapsed.
    public func advance(by duration: Duration) {
        currentInstant += duration
        resumeElapsed()
    }

    /// Resume all sleeps whose deadline <= currentInstant.
    private func resumeElapsed() {
        let elapsed = pendingSleeps.filter {
            $0.deadline <= currentInstant
        }
        pendingSleeps.removeAll { $0.deadline <= currentInstant }
        for entry in elapsed {
            entry.continuation.resume()
        }
    }

    /// Cancel all pending sleeps with CancellationError.
    public func cancelAll() {
        let all = pendingSleeps
        pendingSleeps.removeAll()
        for entry in all {
            entry.continuation.resume(
                throwing: CancellationError()
            )
        }
    }

    /// The number of pending sleep calls.
    public var pendingCount: Int {
        pendingSleeps.count
    }
}

// MARK: - FakeTestNotificationCenter

/// Records notification calls for assertion in tests.
///
/// NOT `@MainActor` — conforms to `NotificationCenterProviding` (which is
/// `Sendable`, nonisolated). All mutable state lives in a reference-type
/// backing store marked `@unchecked Sendable` (safe because all tests run
/// on `@MainActor` single-threaded).
public final class FakeTestNotificationCenter: NotificationCenterProviding,
    @unchecked Sendable
{
    /// Reference-type backing for mutable state.
    public final class Backing: @unchecked Sendable {
        public var authGranted = true
        public var authStatus: UNAuthorizationStatus = .authorized
        public var addedRequests: [UNNotificationRequest] = []
        public var removedPendingIDs: [String] = []
        public var removedDeliveredIDs: [String] = []
        public var delivered: [DeliveredNotification] = []
        public var registeredCategories: Set<UNNotificationCategory> = []
        public var scriptedAlertStyle: UNAlertStyle = .banner
    }

    public let backing = Backing()

    public init() {}

    public func requestAuthorization() async throws -> Bool {
        backing.authGranted
    }

    public func authorizationStatus() async -> UNAuthorizationStatus {
        backing.authStatus
    }

    public func add(_ request: UNNotificationRequest) async throws {
        backing.addedRequests.append(request)
        // Model delivery: replace any existing entry with the same identifier.
        backing.delivered.removeAll { $0.identifier == request.identifier }
        var stringInfo: [String: String] = [:]
        for (key, value) in request.content.userInfo {
            if let strKey = key as? String, let strVal = value as? String {
                stringInfo[strKey] = strVal
            }
        }
        backing.delivered.append(DeliveredNotification(
            identifier: request.identifier,
            date: Date(),
            userInfo: stringInfo
        ))
    }

    public func removePendingRequests(withIdentifiers ids: [String]) {
        backing.removedPendingIDs.append(contentsOf: ids)
    }

    public func removeDeliveredNotifications(
        withIdentifiers ids: [String]
    ) {
        backing.removedDeliveredIDs.append(contentsOf: ids)
        let idSet = Set(ids)
        backing.delivered.removeAll { idSet.contains($0.identifier) }
    }

    public func deliveredNotifications() async -> [DeliveredNotification] {
        backing.delivered
    }

    public func setCategories(
        _ categories: Set<UNNotificationCategory>
    ) {
        backing.registeredCategories = categories
    }

    public func alertStyle() async -> UNAlertStyle {
        backing.scriptedAlertStyle
    }

    /// Convenience accessors
    public var addedRequests: [UNNotificationRequest] {
        backing.addedRequests
    }
}

// MARK: - ImmediateClock (for MeetingDetector debounce bypass)

/// A clock that completes `sleep` immediately, making debounce
/// timers fire without real delays. Used to bypass MeetingDetector's
/// 3s/8s debounce in integration tests that drive the full
/// fakeActivitySource -> MeetingDetector -> AppCore pipeline.
public struct ImmediateClock: Clock, Sendable {
    public typealias Duration = Swift.Duration

    public struct Instant: InstantProtocol {
        public var offset: Swift.Duration
        public static var zero: Instant {
            Instant(offset: .zero)
        }

        public func advanced(
            by duration: Swift.Duration
        ) -> Instant {
            Instant(offset: offset + duration)
        }

        public func duration(to other: Instant) -> Swift.Duration {
            other.offset - offset
        }

        public static func < (
            lhs: Instant, rhs: Instant
        ) -> Bool {
            lhs.offset < rhs.offset
        }
    }

    public var now: Instant {
        .zero
    }

    public var minimumResolution: Swift.Duration {
        .zero
    }

    public init() {}

    public func sleep(
        until _: Instant, tolerance _: Swift.Duration?
    ) async throws {
        try Task.checkCancellation()
        await Task.yield()
    }
}

// MARK: - FakeActivitySource

/// Yields scripted AudioProcess snapshots on demand for tests.
///
/// NOT `@MainActor` — conforms to `ActivitySource` (which is `Sendable`,
/// nonisolated). Uses `@unchecked Sendable` (safe because tests run
/// single-threaded on `@MainActor`).
public final class FakeActivitySource: ActivitySource,
    @unchecked Sendable
{
    private var continuation: AsyncStream<[AudioProcess]>.Continuation?
    private let lock = NSLock()
    private var current: [AudioProcess] = []

    public init() {}

    public func activityStream() -> AsyncStream<[AudioProcess]> {
        let (stream, cont) = AsyncStream.makeStream(
            of: [AudioProcess].self
        )
        continuation = cont
        return stream
    }

    /// The current state: the last `emit`ted snapshot, or one set by
    /// `setCurrentWithoutNotification(_:)`.
    public func currentSnapshot() async -> [AudioProcess] {
        lock.withLock { current }
    }

    /// Push a snapshot into the stream for test consumption.
    public func emit(_ processes: [AudioProcess]) {
        lock.withLock { current = processes }
        continuation?.yield(processes)
    }

    /// Changes the current state with no notification — like a process
    /// that starts input while its IO already runs.
    public func setCurrentWithoutNotification(_ processes: [AudioProcess]) {
        lock.withLock { current = processes }
    }

    /// Finish the stream.
    public func finish() {
        continuation?.finish()
    }
}

// MARK: - Fake LLM fakes for CoreFixture

/// A simple fake LLM runner for AppCore integration tests.
/// Records session usage; does not return meaningful LLM output
/// unless `generateResult` is set.
public final class FakeCoreLLMRunner: LLMRunning, @unchecked Sendable {
    /// Number of times `withSession` was called.
    public var sessionCount = 0

    /// String returned by `FakeCoreLLMSession.generate()`. Default empty.
    public var generateResult: String = ""

    public init() {}

    public func withSession<T: Sendable>(
        model _: URL,
        config _: LocalLLM.EngineConfig,
        _ body: @Sendable (any LLMSession) async throws -> T
    ) async throws -> T {
        sessionCount += 1
        return try await body(
            FakeCoreLLMSession(generateResult: generateResult)
        )
    }
}

/// A minimal fake LLM session that returns configurable responses.
public struct FakeCoreLLMSession: LLMSession, @unchecked Sendable {
    private let result: String

    public init(generateResult: String = "") {
        result = generateResult
    }

    public func countTokens(
        messages _: [LocalLLM.LLMMessage]
    ) async throws -> Int {
        100
    }

    public func reconfigure(contextSize _: Int) async throws {}

    public func generate(
        messages _: [LocalLLM.LLMMessage],
        options _: LocalLLM.GenerationOptions
    ) async throws -> String {
        result
    }

    public func generateStreaming(
        messages _: [LocalLLM.LLMMessage],
        options _: LocalLLM.GenerationOptions
    ) async -> AsyncThrowingStream<LocalLLM.StreamEvent, Error> {
        AsyncThrowingStream { $0.finish() }
    }
}

/// A fake model provider for AppCore integration tests.
/// Supports multi-model protocol with configurable per-model download state.
public final class FakeCoreModelProvider: ModelProviding,
    @unchecked Sendable
{
    public var downloaded: Bool
    public let catalog: [LLMModel]
    private var downloadedIDs: Set<String>

    public init(downloaded: Bool = false) {
        self.downloaded = downloaded
        catalog = LLMModelCatalog.all
        // When downloaded=true, mark the first catalog model as downloaded
        // (simulates existing 12B-downloaded users)
        if downloaded {
            downloadedIDs = [LLMModelCatalog.all.first?.id ?? ""]
        } else {
            downloadedIDs = []
        }
    }

    public func url(for id: String) -> URL? {
        LLMModelCatalog.model(id: id).map {
            URL(fileURLWithPath: "/fake/\($0.fileName)")
        }
    }

    public func isDownloaded(_ id: String) -> Bool {
        downloadedIDs.contains(id)
    }

    public func downloadedModelIDs() -> [String] {
        catalog.filter { downloadedIDs.contains($0.id) }.map(\.id)
    }

    public func download(
        _ id: String,
        progress _: @Sendable @escaping (Int64, Int64?) -> Void
    ) async throws {
        downloadedIDs.insert(id)
        downloaded = true
    }

    public func delete(_ id: String) throws {
        downloadedIDs.remove(id)
        downloaded = !downloadedIDs.isEmpty
    }
}

/// A fake hardware probe for CoreFixture tests.
public struct FakeCoreHardwareProbe: HardwareProbing {
    public var physicalMemoryBytes: UInt64
    public var diskBytes: Int64?

    public init(
        physicalMemoryBytes: UInt64 = 32_000_000_000,
        diskBytes: Int64? = 100_000_000_000
    ) {
        self.physicalMemoryBytes = physicalMemoryBytes
        self.diskBytes = diskBytes
    }

    public func availableDiskBytes(at _: URL) -> Int64? {
        diskBytes
    }
}

/// Creates a `CoreFixture` with configurable fakes.
///
/// `mcpServerPort` defaults to 0 (ephemeral): tests must never bind the
/// production port 8516, which the real app dogfoods. Bind-conflict tests
/// pass a port held by another controller.
@MainActor
// swiftlint:disable:next function_body_length
public func makeCoreFixture(
    micStatus: PermissionState = .authorized,
    micRequestResult: Bool = true,
    startError: (any Error)? = nil,
    probableDenied: Bool = false,
    stateValues: [CaptureState] = [],
    denialCheckDelay: Duration = .seconds(60),
    calendarAuthStatus: CalendarAuthStatus = .authorized,
    calendarInfos: [CalendarInfo] = [],
    calendarEventDTOs: [EKEventDTO] = [],
    calendarRefreshResult: EKEventDTO? = nil,
    calendarAuthorizer: (any CalendarAuthorizing)? = nil,
    notificationAuthorizer: (any NotificationAuthorizing)? = nil,
    useFakeScheduler: Bool = false,
    useImmediateDetectorClock: Bool = false,
    modelDownloaded: Bool = false,
    hardwareRAMBytes: UInt64 = 32_000_000_000,
    hardwareDiskBytes: Int64? = 100_000_000_000,
    mcpServerPort: Int = 0,
    appleAvailability: AppleSpeechAvailability = .requiresOSUpdate(currentMajor: 15),
    appleLocales: [String] = [],
    appleEquivalent: String? = nil,
    appleInstalled: Set<String> = [],
    whisperPresent: Bool = false,
    speakerIDPresent: Bool = false,
    coherePresent: Bool = false,
    parakeetPresent: Bool = false,
    ramGB: Int = 16,
    sendEnvironment: SendEnvironment? = nil,
    testName: String = "Test"
) throws -> CoreFixture {
    let store = try DataStore(storage: .inMemory)
    let micAuth = FakeMicAuthorizer(
        status: micStatus, requestResult: micRequestResult
    )
    let permissions = Permissions(
        mic: micAuth,
        cal: calendarAuthorizer,
        notif: notificationAuthorizer,
        systemAudioStore: InMemorySystemAudioPermissionStore()
    )

    let storageRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(testName)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(
        at: storageRoot, withIntermediateDirectories: true
    )

    let fakeRecorder = FakeRecorder(
        startError: startError,
        probableDenied: probableDenied,
        stateValues: stateValues
    )

    let recording = RecordingController(
        store: store,
        permissions: permissions,
        storageRoot: storageRoot,
        makeRecorder: { fakeRecorder },
        denialCheckDelay: denialCheckDelay
    )

    let fakeEngine = FakeTranscriber()
    // Separate engine for the SpeechEngineManager (mirrors production dual-Transcriber)
    let managerEngine = FakeTranscriber()
    managerEngine.backing.componentPresent[.whisper] = whisperPresent
    managerEngine.backing.componentPresent[.speakerID] = speakerIDPresent
    managerEngine.backing.componentPresent[.cohere] = coherePresent
    managerEngine.backing.componentPresent[.parakeet] = parakeetPresent
    let fakeAppleSpeech = FakeAppleSpeech(
        availability: appleAvailability,
        locales: appleLocales,
        equivalent: appleEquivalent,
        installed: appleInstalled
    )
    var transcriptionRef: TranscriptionService?
    let speechEngines = SpeechEngineManager(
        store: store,
        transcriber: managerEngine,
        apple: fakeAppleSpeech,
        diskProbe: { hardwareDiskBytes },
        isJobInFlight: { transcriptionRef?.isJobInFlight ?? false },
        ramGB: ramGB
    )
    let transcription = TranscriptionService(
        store: store, engine: fakeEngine,
        vocabulary: VocabularyService(store: store),
        engines: speechEngines
    )
    transcriptionRef = transcription

    let fakeEventStore = FakeEventStore(
        authStatus: calendarAuthStatus,
        requestAccessResult: true,
        calendarInfos: calendarInfos,
        eventDTOs: calendarEventDTOs,
        refreshResult: calendarRefreshResult
    )
    let catalog = BundledMeetingCatalog()
    let calendarService = CalendarService(
        store: store,
        catalog: catalog,
        provider: fakeEventStore
    )

    let fakeActivitySource = FakeActivitySource()
    let detector = if useImmediateDetectorClock {
        MeetingDetector(
            catalog: catalog,
            source: fakeActivitySource,
            clock: AnyClock(ImmediateClock())
        )
    } else {
        MeetingDetector(
            catalog: catalog,
            source: fakeActivitySource
        )
    }

    let fakeNotifCenter = FakeTestNotificationCenter()
    let notificationService = NotificationService(
        provider: fakeNotifCenter
    )

    let fakeScheduler: FakeScheduler? = useFakeScheduler
        ? FakeScheduler() : nil
    let scheduler: any AppScheduler = fakeScheduler
        ?? LiveAppScheduler()

    let fakeLLMRunner = FakeCoreLLMRunner()
    let fakeModelProvider = FakeCoreModelProvider(
        downloaded: modelDownloaded
    )
    let fakeHardwareProbe = FakeCoreHardwareProbe(
        physicalMemoryBytes: hardwareRAMBytes,
        diskBytes: hardwareDiskBytes
    )
    let modelManager = ModelManager(
        store: store,
        models: fakeModelProvider,
        hardware: fakeHardwareProbe
    )
    // Pre-populate download states so modelManager reflects the fake provider
    if modelDownloaded {
        for id in fakeModelProvider.downloadedModelIDs() {
            modelManager.downloads[id] = .downloaded
        }
    }

    let intelligence = Intelligence(
        store: store,
        llm: fakeLLMRunner,
        modelManager: modelManager,
        settings: {
            AISettings(
                enabled: true,
                summaryPrompt: IntelligencePrompts.defaultSummaryPrompt
            )
        }
    )

    let fakeAudioConverter = FakeAudioConverter()
    let audioImportCtrl = AudioImportController(
        store: store,
        recordingsRoot: storageRoot,
        converter: fakeAudioConverter
    )

    let core = AppCore(
        store: store,
        permissions: permissions,
        recording: recording,
        transcription: transcription,
        calendar: calendarService,
        detector: detector,
        notifications: notificationService,
        intelligence: intelligence,
        modelManager: modelManager,
        scheduler: scheduler,
        mcpServer: MCPServerController(store: store, port: mcpServerPort),
        speechEngines: speechEngines,
        sendEnvironment: sendEnvironment ?? .live,
        audioImport: audioImportCtrl
    )

    return CoreFixture(
        core: core,
        store: store,
        fakeRecorder: fakeRecorder,
        fakeEngine: fakeEngine,
        storageRoot: storageRoot,
        permissions: permissions,
        calendarService: calendarService,
        fakeEventStore: fakeEventStore,
        detector: detector,
        notificationService: notificationService,
        fakeNotificationCenter: fakeNotifCenter,
        fakeActivitySource: fakeActivitySource,
        fakeScheduler: fakeScheduler,
        intelligence: intelligence,
        modelManager: modelManager,
        fakeLLMRunner: fakeLLMRunner,
        fakeModelProvider: fakeModelProvider,
        speechEngines: speechEngines,
        fakeAppleSpeech: fakeAppleSpeech,
        managerEngine: managerEngine,
        fakeAudioConverter: fakeAudioConverter
    )
}
