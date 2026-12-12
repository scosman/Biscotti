import Foundation
import Synchronization
import Transcription
import TranscriptionService

/// A configurable fake `Transcribing` for tests.
///
/// Uses a reference-type backing store so mutations are visible through
/// protocol existentials. The backing store is `@unchecked Sendable` --
/// all access is confined to `@MainActor` test functions in practice.
public struct FakeTranscriber: Transcribing, @unchecked Sendable {
    public final class Backing: @unchecked Sendable {
        public var ensureModelsCalled = false
        public var processAudioCalled = false
        public var shutdownCalled = false
        public var modelsPresentCalled = false
        public var lastMicURL: URL?
        public var lastSystemURL: URL?
        public var lastVocabulary: [String]?
        public var lastConfig: TranscriptionConfig?
        public var lastComponents: Set<ModelComponent>?
        public var lastDeleteComponents: Set<ModelComponent>?

        /// Number of times `ensureModelsDownloaded` has been called.
        public var ensureModelsCallCount = 0

        /// Number of times `shutdown` has been called.
        public var shutdownCallCount = 0

        /// Number of times `modelsPresent` has been called.
        public var modelsPresentCallCount = 0

        /// Error to throw from `ensureModelsDownloaded`, if any.
        public var ensureModelsError: (any Error)?

        /// Pauses the next `ensureModelsDownloaded` call until released.
        public var ensureModelsGate: FakeCallGate?

        /// Pauses the next `modelsPresent` call until released.
        public var modelsPresentGate: FakeCallGate?

        /// Error to throw from `processAudio`, if any.
        public var processAudioError: (any Error)?

        /// Error to throw from `deleteModels`, if any.
        public var deleteModelsError: (any Error)?

        /// The canned result to return from `processAudio`.
        public var cannedResult: TranscriptResult

        /// Status messages to emit during `ensureModelsDownloaded`.
        public var statusMessages: [String]

        /// Progress fractions to emit during `ensureModelsDownloaded`.
        public var progressFractions: [Double] = []

        /// When true, `ensureModelsDownloaded` blocks after emitting all
        /// progress fractions. Call the stored `ensureModelsResume` to
        /// unblock. Used to observe mid-flight `.downloading(fraction:)`.
        public var ensureModelsShouldBlock = false

        /// Resume closure stored when `ensureModelsShouldBlock` is true.
        /// Call it to unblock `ensureModelsDownloaded`. Set from a
        /// background thread; read from `@MainActor` test code.
        public var ensureModelsResume: (@Sendable () -> Void)?

        /// When true, `processAudio` suspends on a continuation stored in
        /// `processAudioResume`. Call `processAudioResume` to let it finish.
        public var processAudioShouldBlock = false

        /// Resume closure stored when `processAudioShouldBlock` is true.
        /// Call it to unblock `processAudio`.
        public var processAudioResume: (() -> Void)?

        /// Per-component presence. Defaults to `true` for all.
        public var componentPresent: [ModelComponent: Bool] = [
            .whisper: true,
            .speakerID: true
        ]

        /// Convenience: sets all components at once. Backward-compatible
        /// with old tests that used `modelsPresentResult`.
        public var modelsPresentResult: Bool {
            get { componentPresent.values.allSatisfy(\.self) }
            set {
                componentPresent[.whisper] = newValue
                componentPresent[.speakerID] = newValue
            }
        }

        public init(
            cannedResult: TranscriptResult,
            ensureModelsError: (any Error)? = nil,
            processAudioError: (any Error)? = nil,
            statusMessages: [String] = []
        ) {
            self.cannedResult = cannedResult
            self.ensureModelsError = ensureModelsError
            self.processAudioError = processAudioError
            self.statusMessages = statusMessages
        }
    }

    public let backing: Backing

    public init(
        cannedResult: TranscriptResult? = nil,
        ensureModelsError: (any Error)? = nil,
        processAudioError: (any Error)? = nil,
        statusMessages: [String] = []
    ) {
        backing = Backing(
            cannedResult: cannedResult ?? FakeTranscriber.defaultResult,
            ensureModelsError: ensureModelsError,
            processAudioError: processAudioError,
            statusMessages: statusMessages
        )
    }

    public func ensureModelsDownloaded(
        _ components: Set<ModelComponent>,
        status: (@Sendable (String) -> Void)?,
        progress: (@Sendable (Double) -> Void)?
    ) async throws {
        backing.ensureModelsCalled = true
        backing.ensureModelsCallCount += 1
        backing.lastComponents = components
        if let gate = backing.ensureModelsGate {
            backing.ensureModelsGate = nil
            await gate.wait()
        }
        for message in backing.statusMessages {
            status?(message)
        }
        for fraction in backing.progressFractions {
            progress?(fraction)
        }
        if backing.ensureModelsShouldBlock {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                backing.ensureModelsResume = { cont.resume() }
            }
        }
        if let error = backing.ensureModelsError {
            throw error
        }
    }

    public func processAudio(
        mic: URL?,
        system: URL?,
        customVocabulary: [String],
        config: TranscriptionConfig
    ) async throws -> TranscriptResult {
        backing.processAudioCalled = true
        backing.lastMicURL = mic
        backing.lastSystemURL = system
        backing.lastVocabulary = customVocabulary
        backing.lastConfig = config
        if backing.processAudioShouldBlock {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                backing.processAudioResume = { continuation.resume() }
            }
        }
        if let error = backing.processAudioError {
            throw error
        }
        return backing.cannedResult
    }

    public func modelsPresent(_ components: Set<ModelComponent>) async -> Bool {
        backing.modelsPresentCalled = true
        backing.modelsPresentCallCount += 1
        backing.lastComponents = components
        if let gate = backing.modelsPresentGate {
            backing.modelsPresentGate = nil
            await gate.wait()
        }
        // All requested components must be present
        return components.allSatisfy { backing.componentPresent[$0] ?? false }
    }

    public func deleteModels(_ components: Set<ModelComponent>) async throws {
        backing.lastDeleteComponents = components
        if let error = backing.deleteModelsError {
            throw error
        }
        for component in components {
            backing.componentPresent[component] = false
        }
    }

    public func shutdown() async {
        backing.shutdownCalled = true
        backing.shutdownCallCount += 1
    }

    /// Deterministic UUIDs for test assertions.
    private static let resultID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")
        ?? UUID()
    private static let segment0ID = UUID(uuidString: "00000000-0000-0000-0000-000000000010")
        ?? UUID()
    private static let segment1ID = UUID(uuidString: "00000000-0000-0000-0000-000000000011")
        ?? UUID()

    /// A minimal valid `TranscriptResult` for tests.
    public static let defaultResult = TranscriptResult(
        id: resultID,
        createdAt: Date(timeIntervalSince1970: 1_700_000_000),
        transcriptionMethodId: "v1",
        language: "en",
        speakerCount: 2,
        segments: [
            TranscriptSegment(
                id: segment0ID,
                speakerID: 0,
                speakerLabel: "Speaker 0",
                startTime: 0.0,
                endTime: 5.0,
                text: "Hello, how are you?",
                confidence: 0.95,
                noSpeechProbability: 0.01,
                words: nil
            ),
            TranscriptSegment(
                id: segment1ID,
                speakerID: 1,
                speakerLabel: "Speaker 1",
                startTime: 5.0,
                endTime: 10.0,
                text: "I'm doing well, thanks.",
                confidence: 0.92,
                noSpeechProbability: 0.02,
                words: nil
            )
        ],
        processingDuration: 3.5
    )
}

/// Holds one fake call until the test releases it. The test checks
/// ``isEntered`` (with a bounded poll) to know the call is paused, and must
/// call ``release()`` on every path (e.g. in a `defer`) so nothing hangs.
public final class FakeCallGate: Sendable {
    private let state = Mutex((entered: false, released: false))

    public init() {}

    /// Whether the paused call has reached the gate.
    public var isEntered: Bool {
        state.withLock { $0.entered }
    }

    /// Lets the paused call (and any later one) through.
    public func release() {
        state.withLock { $0.released = true }
    }

    func wait() async {
        state.withLock { $0.entered = true }
        while !state.withLock({ $0.released }), !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}
