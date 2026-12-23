import AppKit
import AppLinks
import AudioImport
import Calendar
import DataStore
import Foundation
import Intelligence
import MCPServer
import MeetingCatalog
import MeetingDetection
import Notifications
import os
import Permissions
import Recording
import TranscriptionService

// MARK: - Cross-module notification names

public extension Notification.Name {
    /// Posted after the "exit app on window close" setting is persisted.
    /// The app delegate observes this to refresh its cached lifecycle
    /// policy for the synchronous
    /// `applicationShouldTerminateAfterLastWindowClosed` callback.
    /// Defined here (not in SettingsUI) so the app target can observe it
    /// without importing SettingsUI directly.
    static let exitOnWindowCloseDidChange = Notification.Name(
        "net.scosman.biscotti.exitOnWindowCloseDidChange"
    )

    /// Posted after the "menu bar lead time" setting is persisted.
    /// `MenuBarViewModel` observes this to refresh its cached lead time
    /// so `iconState` reflects the new threshold without restart.
    static let menuBarLeadTimeDidChange = Notification.Name(
        "net.scosman.biscotti.menuBarLeadTimeDidChange"
    )

    /// Posted after the "global record shortcut" setting is toggled.
    /// The app delegate observes this to register/unregister the Carbon
    /// hotkey live without requiring a restart.
    static let globalRecordShortcutDidChange = Notification.Name(
        "net.scosman.biscotti.globalRecordShortcutDidChange"
    )

    /// Posted after the "monitor for meetings" setting is toggled.
    /// AppCore observes this to refresh its cached flag.
    static let monitorForMeetingsDidChange = Notification.Name(
        "net.scosman.biscotti.monitorForMeetingsDidChange"
    )

    /// Posted after the "ignored apps" list is changed.
    /// AppCore observes this to refresh its cached list.
    static let ignoredMeetingAppsDidChange = Notification.Name(
        "net.scosman.biscotti.ignoredMeetingAppsDidChange"
    )

    /// Posted after the "calendar event notifications" mode is changed.
    /// AppCore observes this to refresh its cached mode and reschedule timers.
    static let calendarNotificationModeDidChange = Notification.Name(
        "net.scosman.biscotti.calendarNotificationModeDidChange"
    )

    /// Posted after "detect meetings in browser tabs" is toggled. AppCore
    /// observes this to start or stop reading browser tabs.
    static let detectMeetingTabsDidChange = Notification.Name(
        "net.scosman.biscotti.detectMeetingTabsDidChange"
    )

    /// Posted after the "meeting prompts" style is changed. AppCore observes
    /// this to switch between the on-screen prompt and notifications.
    static let meetingPromptStyleDidChange = Notification.Name(
        "net.scosman.biscotti.meetingPromptStyleDidChange"
    )

    /// Posted after the "stop recording automatically" setting is toggled.
    /// AppCore observes this to refresh its cached flag.
    static let stopRecordingAutomaticallyDidChange = Notification.Name(
        "net.scosman.biscotti.stopRecordingAutomaticallyDidChange"
    )

    /// Posted after the "MCP server" setting is toggled. AppCore observes
    /// this to start/stop the MCP server live, without a restart.
    static let mcpServerEnabledDidChange = Notification.Name(
        "net.scosman.biscotti.mcpServerEnabledDidChange"
    )
}

// MARK: - App-link state

/// A pending open-meeting intent parsed from a `biscotti://` URL.
///
/// Set by `apply(_:)` and consumed by `MeetingDetailViewModel` once the
/// target meeting's detail view has applied the target (tab switch and/or
/// seek). `token` is monotonic: two identical URLs applied back-to-back
/// produce intents that differ, so an `.onChange` observer fires for the
/// second one too.
public struct MeetingOpenIntent: Sendable, Equatable {
    public let meetingID: UUID
    public let target: MeetingTarget
    public let token: UInt

    public init(meetingID: UUID, target: MeetingTarget, token: UInt) {
        self.meetingID = meetingID
        self.target = target
        self.token = token
    }
}

/// A well-formed app link whose target no longer exists.
///
/// Copy lives here so tests assert on a case instead of matching prose;
/// the shell presents `title`/`message` in a single-OK alert.
public enum AppLinkError: String, Sendable, Equatable {
    case meetingNotFound
    case eventNotFound

    public var title: String {
        switch self {
        case .meetingNotFound: "Meeting Not Found"
        case .eventNotFound: "Event Not Found"
        }
    }

    public var message: String {
        switch self {
        case .meetingNotFound:
            "This link points to a meeting that is no longer in Biscotti. It may have been deleted."
        case .eventNotFound:
            "This link points to a calendar event that is no longer upcoming. It may have ended, moved, or been cancelled."
        }
    }
}

// MARK: - Recording startup state

/// Observable state for the recording startup phase.
///
/// Lets the UI show a loading spinner immediately when the user clicks
/// "Record", decoupled from the heavy async startup (audio engine init,
/// calendar association, etc.).
public enum RecordingStartupState: Sendable, Equatable {
    /// The recording pane is showing but the audio pipeline hasn't started yet.
    case loading
    /// The audio pipeline started successfully; the pane shows live recording UI.
    case started
    /// Startup failed; the pane shows an error with the given message.
    case failed(String)
}

// MARK: - Auto-stop observable state

/// Observable state published while an auto-stop countdown is active.
///
/// The view layer reads `deadline` against a `TimelineView` clock to
/// derive the remaining time and bar fraction. `total` is the original
/// duration so the bar starts full and decreases to zero.
public struct AutoStopState: Sendable, Equatable {
    public let meetingID: UUID
    public let deadline: Date
    public let total: TimeInterval

    public init(meetingID: UUID, deadline: Date, total: TimeInterval) {
        self.meetingID = meetingID
        self.deadline = deadline
        self.total = total
    }
}

/// Thin MVP coordinator that wires Recording, TranscriptionService,
/// CalendarService, MeetingDetector, NotificationService, Permissions,
/// and DataStore into a single observable surface for the UI.
///
/// The UI observes `route`, `summaries`, `upcoming`, and `runState` to
/// drive navigation and lists. Heavy work is delegated to the injected
/// services; this class owns coordination logic (launch recovery,
/// start/stop sequencing, auto-transcribe on stop, routing, C4
/// auto-association, detection -> notification -> record flow,
/// calendar-start timers, auto-stop countdown).
@MainActor @Observable
// swiftlint:disable:next type_body_length
public final class AppCore {
    // MARK: - Published state

    /// The current navigation destination.
    public internal(set) var route: Route = .home

    /// All meetings, newest first (uncapped — the Meetings list uses lazy rendering).
    public package(set) var summaries: [MeetingSummary] = []

    /// Monotonically increasing token that increments every time
    /// `reloadSummaries()` runs. Observers (e.g. `RecordingViewModel`)
    /// watch this to trigger a detail reload after any summaries refresh,
    /// regardless of whether the count or content changed. More robust
    /// than watching `summaries.count` which misses same-count changes
    /// like title updates from calendar association.
    public private(set) var summariesVersion: Int = 0

    // MARK: - Meetings screen state

    /// The selected meetings shown in the detail pane. Empty = no selection
    /// (placeholder). Exactly one = detail view. More than one = multi-select
    /// placeholder with delete affordance.
    public private(set) var meetingsSelection: Set<UUID> = []

    /// Whether the Meetings screen shows its list pane beside the detail.
    /// Opening one meeting (`select(_:)`) hides it so the meeting fills the
    /// pane; browsing (`showMeetings()`) and searching show it. The user can
    /// also toggle it with `setMeetingListVisible(_:)`.
    public private(set) var isMeetingListVisible = true

    /// The search query. Empty = browse mode, non-empty = search mode.
    public private(set) var meetingsQuery: String = ""

    /// The search results (flat, ranked). Empty when in browse mode.
    public private(set) var meetingsResults: [SearchHit] = []

    /// Whether a search query is currently in flight (from dispatch until
    /// results land). Gates the no-results empty state, not the spinner.
    public private(set) var isSearchingMeetings = false

    /// Whether the search spinner should render. Flips true only when a
    /// search stays in flight longer than the 150ms grace window, so the
    /// spinner never flashes for fast searches.
    public private(set) var showsMeetingsSearchSpinner = false

    /// Monotonically increasing token that signals the UI to focus the
    /// search field. Incremented by `focusSearch()`, observed by
    /// `SearchFieldFocuser` (an `NSViewRepresentable`) which calls
    /// `window.makeFirstResponder` on the toolbar's `NSTextField`.
    public private(set) var searchFocusToken: UInt = 0

    /// Meeting-like upcoming calendar events, mirrored from CalendarService.
    public package(set) var upcoming: [CalendarEvent] = []

    /// Clock-minute-aligned tick used to refresh upcoming event filtering
    /// and relative-time labels. Updated every minute at :00 of the wall
    /// clock. Driven by the `AppScheduler` seam for testability.
    public private(set) var minuteTick: Date = .init()

    /// Upcoming events filtered to exclude those whose end < `minuteTick`.
    /// The sidebar, menu bar, and home screen should use this instead of
    /// `upcoming` directly.
    public var displayedUpcoming: [CalendarEvent] {
        upcoming.filter { $0.end > minuteTick }
    }

    /// The current run state. UI + menu bar observe this.
    public private(set) var runState: RunState = .idle

    /// Recording startup progress. Non-nil from the moment the user
    /// clicks Record until the pane dismisses or transitions to live.
    /// Drives loading/error states on the recording pane.
    public private(set) var recordingStartup: RecordingStartupState?

    /// Observable auto-stop countdown state. Non-nil while a countdown
    /// is active; the view layer renders a countdown card from this.
    public private(set) var autoStop: AutoStopState?

    /// A pending open-meeting intent from an app link. Set by
    /// `apply(_:)`, consumed by `MeetingDetailViewModel`
    /// after applying the tab switch and/or seek.
    public private(set) var pendingMeetingIntent: MeetingOpenIntent?

    /// Monotonic counter stamped onto every `pendingMeetingIntent` so two
    /// identical intents are never `Equatable`-equal (which would swallow
    /// the second in an `.onChange` observer).
    private var meetingIntentToken: UInt = 0

    /// A well-formed link whose meeting/event is missing. Non-nil presents
    /// the shell alert; a second failure overwrites the first.
    public internal(set) var linkError: AppLinkError?

    /// Cached menu bar lead time setting. Drives how far before a meeting
    /// the menu bar shows the detailed "next meeting" text.
    public private(set) var menuBarLeadTime: MenuBarLeadTime = .oneHour

    /// Cached "monitor for meetings" toggle. Gates whether detection
    /// notifications are presented (the monitor itself always runs).
    public private(set) var monitorForMeetings = true

    /// Cached "ignored apps" list. A detected meeting in one of these apps
    /// (by parent bundle ID) never presents a notification.
    public private(set) var ignoredMeetingApps: Set<String> = []

    /// Cached calendar notification mode. Gates which calendar events
    /// trigger pre-meeting notifications.
    public private(set) var calendarNotificationMode: CalendarNotificationMode = .allMeetings

    /// Cached "stop recording automatically" toggle. Gates whether the
    /// auto-stop countdown fires when mic users leave.
    public private(set) var stopRecordingAutomatically = true

    // MARK: - Child services (publicly readable for the UI layer)

    /// The persistent store.
    public let store: DataStore

    /// Mic + system-audio + calendar + notifications permission state.
    public let permissions: Permissions

    /// Recording lifecycle controller.
    public let recording: RecordingController

    /// Transcription orchestration.
    public let transcription: TranscriptionService

    /// Read-only bridge to EventKit for calendar data.
    public let calendar: CalendarService

    /// Audio-activity-based meeting detector.
    public let detector: MeetingDetector

    /// Feeds the detector with "this browser has a meeting page open".
    /// Set by the live composition; nil in tests and previews, where the
    /// browser-tab setting then has no effect.
    public var meetingTabMonitor: (any MeetingTabMonitoring)?

    /// System notification presenter and action stream.
    public let notifications: NotificationService

    /// In-process LLM orchestration (speaker-ID, summarization).
    public let intelligence: Intelligence

    /// Model state owner (selection, downloads, suitability).
    public let modelManager: ModelManager

    /// Checks for newer releases on GitHub.
    public let updateChecker: UpdateChecker

    /// Serial post-processing queue (transcribe -> AI auto-enhancements).
    /// Initialized with a placeholder runner, then reassigned in `init`
    /// with the real runner once `self` is available.
    public private(set) var postProcessing = PostProcessingQueue(
        runner: { _ in }
    )

    /// Local MCP server lifecycle (loopback HTTP, read-only meeting tools).
    /// Only starts when the user enables it in Settings.
    public let mcpServer: MCPServerController

    /// Speech-engine state owner (selection, downloads, Apple locale).
    public let speechEngines: SpeechEngineManager

    /// Injectable environment for the send-to-app feature (Obsidian, Bear, Notes).
    public let sendEnvironment: SendEnvironment

    /// The session-long import controller (classifier, converter, worker).
    public let audioImport: AudioImportController

    /// File > Import Audio File... request. The App sets it; AppShellView
    /// consumes it by presenting `.fileImporter`.
    public internal(set) var importPanelRequested = false

    // MARK: - Private

    private let scheduler: any AppScheduler
    private var meetingsSearchTask: Task<Void, Never>?
    private var meetingsSearchSpinnerTask: Task<Void, Never>?

    /// The bundle ID of the detected app that triggered the current recording.
    private var activeDetectedBundleID: String?

    /// True when the mic users stopped during a recording but the auto-stop
    /// countdown was held back because a meeting page was still open (the
    /// user muted; the meeting goes on). The countdown starts when that
    /// page closes.
    private var autoStopDeferredForMeetingTab = false

    /// True when a meeting page was open at some point during the current
    /// recording. Such a recording may never have had a mic user (the user
    /// stayed muted), so no mic-stop event will ever end it: closing the
    /// last meeting page has to.
    private var meetingTabSeenDuringRecording = false

    /// Timestamp of the most recent calendar-start notification, for de-dup.
    private var lastCalendarNotificationDate: Date?

    /// Monotonic generation counter for recording startup. Incremented
    /// on cancel/retry/stop so an in-flight `completeRecordingStartup`
    /// can detect that its generation is stale and bail out.
    private var startupGeneration: UInt = 0

    /// The eventKey passed to `startRecording(eventKey:)`. Stashed so
    /// `retryRecordingStartup()` can re-attempt with the original key.
    private var pendingStartupEventKey: String?

    /// The title passed to `startRecording(title:)`. Stashed alongside
    /// `pendingStartupEventKey` so a retry keeps the caller's title.
    private var pendingStartupTitle: String?

    /// The auto-stop countdown task. Cancelled on keepRecording or manual stop.
    private var countdownTask: Task<Void, Never>?

    /// Calendar-start notification timer tasks, keyed by event composite key.
    private var calendarTimerTasks: [String: Task<Void, Never>] = [:]

    /// Removal timers for posted calendar notifications, keyed by event key.
    /// Separate from `calendarTimerTasks` so `scheduleCalendarTimers()` (which
    /// runs on every calendar refresh) never cancels them (C1).
    private var calendarNotificationExpiryTasks: [String: Task<Void, Never>] = [:]

    /// Background tasks for consuming detector events and notification actions.
    private var detectorConsumerTask: Task<Void, Never>?
    private var notificationConsumerTask: Task<Void, Never>?

    /// Task that mirrors calendar.upcoming into self.upcoming.
    private var upcomingMirrorTask: Task<Void, Never>?

    /// Fires at each clock-minute boundary to refresh `minuteTick`.
    private var minuteTickTask: Task<Void, Never>?

    /// Observes `.menuBarLeadTimeDidChange` to refresh the cached lead time.
    private var menuBarLeadTimeObserverTask: Task<Void, Never>?

    /// Observes notification setting changes to refresh cached values.
    private var notificationSettingsObserverTasks: [Task<Void, Never>] = []

    /// Auto-stop countdown duration in seconds.
    private let autoStopSeconds = 10

    /// De-dup suppression window for ad-hoc detections after calendar prompts.
    private let calendarSuppressionInterval: TimeInterval = 600 // 10 minutes

    /// Whether `onLaunch()` has already executed. Guards against
    /// double-firing when SwiftUI re-creates the window (and its
    /// `.task` modifier) while the same AppCore instance persists.
    private var hasLaunched = false

    private let logger = Logger(subsystem: "net.scosman.biscotti", category: "AppCore")
    private let detectionLogger = Logger(subsystem: "net.scosman.biscotti", category: "Detection")

    // MARK: - Init

    /// Creates an `AppCore` from pre-built services (used by tests and the
    /// `live` factory).
    public init(
        store: DataStore,
        permissions: Permissions,
        recording: RecordingController,
        transcription: TranscriptionService,
        calendar: CalendarService,
        detector: MeetingDetector,
        notifications: NotificationService,
        intelligence: Intelligence,
        modelManager: ModelManager,
        scheduler: any AppScheduler = LiveAppScheduler(),
        updateChecker: UpdateChecker? = nil,
        mcpServer: MCPServerController? = nil,
        speechEngines: SpeechEngineManager? = nil,
        sendEnvironment: SendEnvironment = .live,
        audioImport: AudioImportController? = nil
    ) {
        self.store = store
        self.permissions = permissions
        self.recording = recording
        self.transcription = transcription
        self.calendar = calendar
        self.detector = detector
        self.notifications = notifications
        self.intelligence = intelligence
        self.modelManager = modelManager
        self.scheduler = scheduler
        self.updateChecker = updateChecker ?? UpdateChecker()
        self.mcpServer = mcpServer ?? MCPServerController(store: store)
        self.speechEngines = speechEngines ?? SpeechEngineManager(
            store: store,
            transcriber: FallbackNoOpTranscribing(),
            apple: FallbackNoOpAppleSpeech(),
            diskProbe: { nil },
            isJobInFlight: { false }
        )
        self.sendEnvironment = sendEnvironment
        // The default builds one over the same store with a temp recordings
        // root. Tests inject their own via the audioImport parameter.
        self.audioImport = audioImport ?? AudioImportController(
            store: store,
            recordingsRoot: FileManager.default.temporaryDirectory
                .appendingPathComponent("biscotti-import-\(UUID().uuidString)")
        )

        // Build the queue last so it can capture self (all stored
        // properties are set above). The runner is the exact sequence
        // stopRecording used to run inline.
        postProcessing = PostProcessingQueue { [unowned self] entry in
            await runPostProcessing(entry)
        }

        // Wire the import completion callback.
        self.audioImport.onItemFinished = { [weak self] finished in
            guard let self else { return }
            guard case let .done(meetingID) = finished.item.status
            else { return }
            await reloadSummaries()
            postProcessing.enqueue(meetingID, kind: .transcribe)
            if ImportAutoNavigation.shouldNavigate(
                batchSize: finished.batchSize,
                controllerHasPendingWork: self.audioImport.hasPendingWork,
                route: route
            ) {
                select(meetingID)
            }
        }
    }

    /// Runs the full post-processing pipeline for one queue entry.
    private func runPostProcessing(
        _ entry: PostProcessingQueue.Entry
    ) async {
        switch entry.kind {
        case .transcribe:
            await transcription.transcribe(meetingID: entry.meetingID)
        case .reTranscribe:
            // A nil config uses the current engine target; a non-nil one is
            // a one-off engine override from the Re-transcribe menu.
            await transcription.reTranscribe(
                meetingID: entry.meetingID, config: entry.config
            )
        }
        await intelligence.runAutoEnhancements(
            meetingID: entry.meetingID
        )
        // Refresh cached summaries so the sidebar reflects any title or
        // metadata changes made by transcription and AI enhancements.
        await reloadSummaries()
    }

    // MARK: - Lifecycle

    /// Called once at app launch. Recovers orphaned recordings, checks
    /// onboarding state, starts background services, and loads the sidebar.
    /// Idempotent: subsequent calls are no-ops (guards against SwiftUI
    /// re-creating the window and its `.task` modifier while the same
    /// long-lived AppCore instance persists).
    public func onLaunch() async {
        guard !hasLaunched else {
            logger.debug("onLaunch: skipped (already launched)")
            return
        }
        hasLaunched = true
        logger.info("onLaunch: enter")

        logger.info("onLaunch: recoverOrphans starting")
        await recording.recoverOrphans()
        logger.info("onLaunch: recoverOrphans done")

        // Remove any partial import-staging files left by a crash.
        AudioImportController.cleanStaging(
            recordingsRoot: audioImport.recordingsRoot
        )

        // Resolve model selection (migration write-back for existing users)
        logger.info("onLaunch: modelManager.refresh starting")
        await modelManager.refresh()
        logger.info("onLaunch: modelManager.refresh done")

        // Resolve speech engine state (Apple availability, locale, downloads)
        logger.info("onLaunch: speechEngines.refresh starting")
        await speechEngines.refresh()
        logger.info("onLaunch: speechEngines.refresh done")

        // Check onboarding gate and load cached settings
        logger.info("onLaunch: reading settings")
        let onboardingComplete: Bool
        do {
            let settings = try await store.settings()
            onboardingComplete = settings.onboardingComplete
            loadMenuBarLeadTime(from: settings)
            loadNotificationSettings(from: settings)
        } catch {
            onboardingComplete = false
        }
        await speechEngines.pinExistingUserIfNeeded(
            onboardingComplete: onboardingComplete
        )

        startMenuBarLeadTimeObserver()
        startNotificationSettingsObservers()

        if !onboardingComplete {
            logger.info("onLaunch: routing to onboarding")
            route = .onboarding
            await reloadSummaries()
            logger.info("onLaunch: done (onboarding)")
            return
        }

        logger.info("onLaunch: routing to home")
        route = .home

        updateChecker.startPeriodicChecks()

        await startBackgroundServices()

        logger.info("onLaunch: reloadSummaries starting")
        await reloadSummaries()
        logger.info("onLaunch: done")
    }

    /// Starts calendar observation, detection, consumer tasks, and timers.
    /// Extracted from `onLaunch` to stay within the function body length
    /// lint limit.
    private func startBackgroundServices() async {
        logger.info("startBackgroundServices: calendar startObserving")
        calendar.startObserving()
        logger.info("startBackgroundServices: calendar refreshUpcoming")
        let now = Date()
        await calendar.refreshUpcoming(
            window: DateInterval(
                start: now,
                end: now.addingTimeInterval(
                    CalendarService.upcomingWindowSeconds
                )
            )
        )
        upcoming = calendar.upcoming
        logger.info("startBackgroundServices: calendar done")

        // L1: clean up stale notifications from previous process before
        // detection starts (so a fresh ad-hoc can't race the sweep).
        await cleanUpStaleNotificationsOnLaunch()

        logger.info("startBackgroundServices: detector start")
        detector.start()

        logger.info("startBackgroundServices: consumer tasks")
        detectorConsumerTask = Task { [weak self] in
            await self?.consumeDetectorEvents()
        }
        notificationConsumerTask = Task { [weak self] in
            await self?.consumeNotificationActions()
        }

        logger.info("startBackgroundServices: timers")
        scheduleCalendarTimers()
        startUpcomingMirrorTask()
        startMinuteTickTask()

        // MCP server: nothing is bound or scheduled unless the user opted in.
        // Read here (not passed in) so the completeOnboarding path is covered too.
        let mcpEnabled = await (try? store.settings())?.mcpServerEnabled ?? false
        if mcpEnabled {
            logger.info("startBackgroundServices: starting MCP server")
            await mcpServer.start()
        }
        logger.info("startBackgroundServices: done")
    }

    // MARK: - Recording coordination

    /// Starts a new recording session, optionally associated with a
    /// specific calendar event and/or created with an explicit title.
    ///
    /// A `nil` title keeps the default ("Untitled Meeting"), which stays
    /// eligible for AI titling; a non-nil title is the user's choice and
    /// is left alone by `Intelligence`.
    ///
    /// Navigation to the recording pane happens synchronously so the UI
    /// is responsive. The heavy startup (audio engine init, calendar
    /// association, summaries reload) runs asynchronously; the recording
    /// pane observes `recordingStartup` to show loading/started/failed.
    public func startRecording(
        eventKey: String? = nil,
        title: String? = nil
    ) async {
        // One-recording-at-a-time guard
        guard runState == .idle || runState == .detectedPending else {
            return
        }

        // Dismiss any lingering meeting-detected banners so they don't
        // persist on screen during an active recording.
        await notifications.cancelAdHocDetected()

        // C2: remove all calendar notifications on recording start.
        cancelAllCalendarNotificationExpiryTasks()
        await notifications.cancelAllMeetingStarting()

        // Stash the eventKey/title so retry can re-use them.
        pendingStartupEventKey = eventKey
        pendingStartupTitle = title

        // Navigate instantly -- the recording pane shows a loading state.
        startupGeneration &+= 1
        recordingStartup = .loading
        route = .recording

        // Heavy startup runs in-line (callers already `await` this).
        await completeRecordingStartup(
            eventKey: eventKey,
            title: title,
            generation: startupGeneration
        )
    }

    /// Stops the current recording, reloads the sidebar, routes to the
    /// meeting detail, and auto-enqueues transcription.
    @discardableResult
    public func stopRecording() async -> UUID? {
        await stopRecording(endingCountdownBecause: .recordingStopped)
    }

    /// `stopRecording()`, labelling why any active auto-stop countdown
    /// ends (the countdown's own expiry stops through here as `.fired`).
    @discardableResult
    private func stopRecording(
        endingCountdownBecause reason: AutoStopCountdownEnd
    ) async -> UUID? {
        // Cancel any auto-stop countdown
        if case let .recording(meetingID) = runState {
            cancelAutoStopCountdown(meetingID: meetingID, reason: reason)
        }

        guard let meetingID = await recording.stop() else {
            return nil
        }

        // Clear detection tracking and startup state
        activeDetectedBundleID = nil
        autoStopDeferredForMeetingTab = false
        meetingTabSeenDuringRecording = false
        pendingStartupEventKey = nil
        pendingStartupTitle = nil
        startupGeneration &+= 1
        recordingStartup = nil

        await reloadSummaries()
        runState = .idle
        select(meetingID)

        postProcessing.enqueue(meetingID, kind: .transcribe)

        // The audio engine and its capture buffers were just torn down;
        // reclaim that ~transient footprint back to the OS. Delayed so the
        // teardown has fully settled before we scavenge.
        MemoryPressure.relieve(after: 4, reason: "recording-stop")

        return meetingID
    }

    /// Toggles recording: stops if currently recording, starts if idle.
    /// Used by the global hotkey so a single shortcut can both start and
    /// stop a session.
    @discardableResult
    public func toggleRecording() async -> UUID? {
        if recording.state.isRecording {
            return await stopRecording()
        } else {
            await startRecording()
            return nil
        }
    }

    /// Records a detected event (from a notification action). Starts
    /// recording, optionally associated with the given calendar event.
    public func recordDetectedEvent(eventKey: String?) async {
        await startRecording(eventKey: eventKey)
    }

    // MARK: - Navigation

    /// Opens a specific meeting from OUTSIDE the list (menu bar, Home recent,
    /// stopRecording, "open this meeting"). Clears any active search, sets
    /// a single-element selection, and routes to the Meetings screen with
    /// the list hidden so the meeting fills the pane.
    public func select(_ meetingID: UUID) {
        cancelMeetingsSearch()
        meetingsQuery = ""
        meetingsResults = []
        meetingsSelection = [meetingID]
        isMeetingListVisible = false
        route = .meetings
    }

    /// Shows or hides the Meetings screen's list pane (the toolbar list toggle).
    public func setMeetingListVisible(_ visible: Bool) {
        isMeetingListVisible = visible
    }

    /// Set selection from WITHIN the list (`List(selection:)` setter).
    /// Preserves the current mode (keeps the query if searching).
    /// Empty set = placeholder (no selection).
    public func selectFromList(_ ids: Set<UUID>) {
        meetingsSelection = ids
    }

    /// "See all" (sidebar Past Meetings section and Home): browse mode,
    /// KEEP selection (D4), list visible.
    public func showMeetings() {
        cancelMeetingsSearch()
        meetingsQuery = ""
        meetingsResults = []
        isMeetingListVisible = true
        route = .meetings
    }

    /// Routes to the recording screen (sidebar recording indicator tap).
    public func navigateToRecording() {
        guard recording.state.isRecording else { return }
        route = .recording
    }

    /// Marks onboarding complete and transitions to Home.
    public func completeOnboarding() async {
        do {
            try await store.updateSettings { settings in
                settings.onboardingComplete = true
            }
        } catch {
            logger.error("Failed to persist onboarding flag: \(error)")
        }

        route = .home

        updateChecker.startPeriodicChecks()

        // Start background services deferred during onboarding
        await startBackgroundServices()
        await reloadSummaries()
    }

    // MARK: - Permission refresh

    // (refreshAllPermissions lives in an extension below to keep the class
    // body within the type_body_length lint limit.)
}

// MARK: - Data refresh

// Extracted to an extension to keep the main class body within the
// type_body_length lint limit after adding the search-spinner stored
// property (which must live in the class body for @Observable).

public extension AppCore {
    /// Reloads all meeting summaries from the store (uncapped).
    ///
    /// Increments `summariesVersion` on every call so observers
    /// (e.g. `RecordingViewModel`) detect the refresh even when the
    /// count or content is unchanged.
    func reloadSummaries() async {
        do {
            summaries = try await store.meetingSummaries()
        } catch {
            summaries = []
        }
        summariesVersion &+= 1
    }
}

// MARK: - Simple route helpers

// Extracted to an extension to keep the main class body within the
// type_body_length lint limit after adding notification-settings
// stored properties (which must live in the class body for @Observable).

public extension AppCore {
    /// Factory default summary prompt, surfaced without importing
    /// Intelligence in UI modules.
    var defaultSummaryPrompt: String {
        IntelligencePrompts.defaultSummaryPrompt
    }

    /// Saved prompt resolved to its effective text (empty -> default).
    func effectiveSummaryPrompt() async -> String {
        let raw = await (try? store.settings())?.summaryPrompt ?? ""
        return raw.isEmpty ? defaultSummaryPrompt : raw
    }

    /// Persist with the clear-to-default rule: text == default stores "".
    func saveSummaryPrompt(_ text: String) async throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let defaultTrimmed = defaultSummaryPrompt
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let value = (trimmed == defaultTrimmed) ? "" : text
        try await store.updateSettings { $0.summaryPrompt = value }
    }

    /// Whether Biscotti's macOS notification style is currently "Banners"
    /// (auto-dismiss after ~5s). Used by the settings UI to show a
    /// guidance row nudging the user to switch to "Alerts".
    func notificationsUseBannerStyle() async -> Bool {
        await notifications.currentAlertStyle() == .banner
    }

    /// Routes to the Home screen.
    func showHome() {
        route = .home
    }

    // MARK: - Onboarding support

    /// Runs the system-audio tone-probe and updates the persisted permission
    /// state. Single entry point for onboarding and Settings.
    ///
    /// Delegates to `RecordingController.probeSystemAudioPermission()` which
    /// handles the probe lifecycle (start tap, play tone, poll, tear down)
    /// and updates `Permissions` with the result.
    func requestSystemAudioPermission() async {
        await recording.probeSystemAudioPermission()
    }

    /// Routes to in-window Settings.
    func showSettings() {
        route = .settings
    }

    /// Routes to Onboarding (re-run from Settings).
    func showOnboardingReplay() {
        route = .onboarding
    }

    /// Requests focus on the search field. Increments the focus token
    /// so `SearchFieldFocuser` (an `NSViewRepresentable` on the toolbar
    /// `TextField`) detects the change and calls
    /// `window.makeFirstResponder` on the backing `NSTextField`.
    /// Called from the Cmd+F menu command.
    func focusSearch() {
        searchFocusToken &+= 1
    }

    /// Routes to the read-only preview for an upcoming calendar event.
    func selectEvent(_ key: String) {
        route = .event(key)
    }

    // MARK: - Permission refresh

    /// Refreshes all permission statuses from their live system sources.
    ///
    /// Microphone uses its injected seam. Calendar reads the live status
    /// from `CalendarService` (which queries EventKit directly). Notifications
    /// reads the live status from `NotificationService`. System audio has no
    /// public TCC API so its status is unchanged here.
    func refreshAllPermissions() async {
        // Refresh mic (and any injected cal/notif seams)
        await permissions.refresh()

        // Sync calendar status from CalendarService (ground truth)
        let calStatus: PermissionState = switch calendar.auth {
        case .authorized: .authorized
        case .denied, .restricted: .denied
        case .notDetermined: .notDetermined
        }
        permissions.noteCalendar(calStatus)

        // Sync notification status from NotificationService (ground truth)
        if await notifications.isCurrentlyAuthorized() {
            permissions.noteNotifications(.authorized)
        } else if await notifications.isDenied() {
            permissions.noteNotifications(.denied)
        }
        // else: leave as .notDetermined
    }
}

// MARK: - Recording startup lifecycle

extension AppCore {
    /// The async heavy-lift portion of `startRecording`. Separated so
    /// the route/loading state are set synchronously before this runs.
    ///
    /// Checks `startupGeneration` after each `await` to detect a
    /// concurrent cancel/retry/stop. If the generation is stale, any
    /// partially-started recording is torn down and the method bails.
    private func completeRecordingStartup(
        eventKey: String? = nil,
        title: String? = nil,
        generation: UInt
    ) async {
        // Resolve the calendar event before starting
        let resolvedEvent: CalendarEvent? = if let eventKey {
            calendar.event(forKey: eventKey)
        } else {
            calendar.bestMatch(at: Date())
        }

        await recording.start(title: title)

        // Bail if cancelled/retried/stopped while start() was in flight.
        guard generation == startupGeneration else {
            await tearDownPartialRecording()
            return
        }

        guard recording.state.isRecording,
              let meetingID = recording.state.meetingID
        else {
            // Startup failed -- surface the error in the pane.
            let message = recording.lastError.map {
                Self.startupErrorMessage(for: $0)
            } ?? "Recording failed to start."
            recordingStartup = .failed(message)
            return
        }

        runState = .recording(meetingID)
        meetingTabSeenDuringRecording = detector.hasBrowserWithMeetingTab
        recordingStartup = .started
        pendingStartupEventKey = nil
        pendingStartupTitle = nil

        // Associate with the calendar event if resolved
        if let resolvedEvent {
            await associateEvent(resolvedEvent, with: meetingID)
        }

        guard generation == startupGeneration else {
            // Stale after association -- stop the orphan recording.
            await tearDownPartialRecording()
            return
        }

        // Reload summaries so the recording VM picks up the calendar
        // context and the sidebar/home titles are fresh.
        await reloadSummaries()
    }

    /// Stops and discards a recording that was started by a now-stale
    /// startup generation (cancel or retry raced with the in-flight start).
    private func tearDownPartialRecording() async {
        if recording.state.isRecording {
            _ = await recording.stop()
        }
    }

    /// Maps `RecordingError` to a user-facing message for the startup
    /// failure pane.
    nonisolated static func startupErrorMessage(
        for error: RecordingError
    ) -> String {
        switch error {
        case .permissionDenied(.microphone):
            "Microphone access is required to record."
        case .permissionDenied(.systemAudio):
            "System audio access is required."
        case let .permissionDenied(kind):
            "\(kind) permission is required."
        case let .engineFailed(detail):
            "Audio engine error: \(detail)"
        case let .storageFailed(detail):
            "Storage error: \(detail)"
        case .alreadyRecording:
            "A recording is already in progress."
        }
    }

    /// Cancels a pending recording startup and returns to the previous
    /// screen. Called when the user dismisses a failed startup.
    public func cancelRecordingStartup() {
        startupGeneration &+= 1
        pendingStartupEventKey = nil
        pendingStartupTitle = nil
        recordingStartup = nil
        // Only revert route if we're still on the recording screen
        // and no actual recording is running.
        if route == .recording, !recording.state.isRecording {
            route = .home
            runState = .idle
        }
    }

    /// Retries a failed recording startup from scratch, re-using the
    /// original eventKey and title from the initial `startRecording` call.
    public func retryRecordingStartup() async {
        let eventKey = pendingStartupEventKey
        let title = pendingStartupTitle
        startupGeneration &+= 1
        recordingStartup = .loading
        await completeRecordingStartup(
            eventKey: eventKey,
            title: title,
            generation: startupGeneration
        )
    }
}

// MARK: - Menu bar lead time

extension AppCore {
    /// Updates the cached `menuBarLeadTime` from a settings snapshot.
    func loadMenuBarLeadTime(from settings: AppSettingsData) {
        menuBarLeadTime = MenuBarLeadTime(
            seconds: settings.menuBarLeadTimeSeconds
        )
    }

    /// Starts an async observer that refreshes `menuBarLeadTime` when
    /// the setting is changed from SettingsUI.
    func startMenuBarLeadTimeObserver() {
        menuBarLeadTimeObserverTask = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(
                named: .menuBarLeadTimeDidChange
            ) {
                guard let self else { return }
                let settings = try? await store.settings()
                if let settings {
                    loadMenuBarLeadTime(from: settings)
                }
            }
        }
    }
}

// MARK: - Notification settings

extension AppCore {
    /// Updates the cached notification settings from a settings snapshot.
    func loadNotificationSettings(from settings: AppSettingsData) {
        monitorForMeetings = settings.monitorForMeetings
        ignoredMeetingApps = Set(settings.ignoredMeetingApps)
        calendarNotificationMode = settings.calendarNotificationMode
        stopRecordingAutomatically = settings.stopRecordingAutomatically
        notifications.presentsOffersAsOverlay = settings.meetingPromptStyle == .overlay
        applyMeetingTabMonitoring(settings)
    }

    /// Browser tabs are read only while the user both monitors for meetings
    /// and opted in to detecting them in browser tabs.
    private func applyMeetingTabMonitoring(_ settings: AppSettingsData) {
        meetingTabMonitor?.setEnabled(
            settings.monitorForMeetings && settings.detectMeetingTabs
        )
    }

    /// Starts async observers that refresh cached notification settings
    /// when they are changed from SettingsUI. Cancels any previously
    /// running observers first.
    ///
    /// The handlers capture `self` weakly, matching the `[weak self]` on the
    /// helper's Task: nothing in the task graph may hold AppCore strongly,
    /// or the stored tasks would form a retain cycle (AppCore → tasks →
    /// handler → AppCore) and leak every test fixture that launches one.
    func startNotificationSettingsObservers() {
        for task in notificationSettingsObserverTasks {
            task.cancel()
        }
        notificationSettingsObserverTasks = [
            settingsObserverTask(for: .monitorForMeetingsDidChange) { [weak self] in
                self?.monitorForMeetings = $0.monitorForMeetings
                self?.applyMeetingTabMonitoring($0)
                // Turning tab reading off drops every meeting page at once.
                await self?.startAutoStopIfMeetingPagesClosed()
            },
            settingsObserverTask(for: .detectMeetingTabsDidChange) { [weak self] in
                self?.applyMeetingTabMonitoring($0)
                await self?.startAutoStopIfMeetingPagesClosed()
            },
            settingsObserverTask(for: .ignoredMeetingAppsDidChange) { [weak self] in
                self?.ignoredMeetingApps = Set($0.ignoredMeetingApps)
            },
            settingsObserverTask(for: .calendarNotificationModeDidChange) { [weak self] in
                self?.calendarNotificationMode = $0.calendarNotificationMode
                self?.scheduleCalendarTimers()
            },
            settingsObserverTask(for: .meetingPromptStyleDidChange) { [weak self] in
                self?.notifications.presentsOffersAsOverlay = $0.meetingPromptStyle == .overlay
            },
            settingsObserverTask(for: .stopRecordingAutomaticallyDidChange) { [weak self] in
                self?.stopRecordingAutomatically = $0.stopRecordingAutomatically
            },
            settingsObserverTask(for: .mcpServerEnabledDidChange) { [weak self] in
                await self?.mcpServer.applyEnabled($0.mcpServerEnabled)
            }
        ]
    }

    /// One notification-observing task: on each post, re-reads the settings
    /// snapshot and hands it to `handle` on the MainActor.
    private func settingsObserverTask(
        for name: Notification.Name,
        handle: @escaping @MainActor (AppSettingsData) async -> Void
    ) -> Task<Void, Never> {
        Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: name) {
                guard let self else { return }
                let settings = try? await store.settings()
                if let settings {
                    await handle(settings)
                }
            }
        }
    }
}

// MARK: - App-link handling

public extension AppCore {
    /// Applies a parsed app link.
    ///
    /// While onboarding is active every link is dropped (R6). A link whose
    /// target does not exist sets `linkError` and leaves the current route
    /// untouched; a link that never parsed never reaches this method.
    func apply(_ link: AppLink) async {
        guard route != .onboarding else {
            logger.debug("apply: dropped link during onboarding")
            return
        }

        switch link {
        case .home:
            showHome()

        case .meetings:
            showMeetings()

        case .settings:
            showSettings()

        case let .meeting(id, target):
            await openMeeting(id: id, target: target)

        case let .search(query):
            showMeetings()
            setMeetingsQuery(query)
            focusSearch()

        case let .upcoming(key):
            guard calendar.event(forKey: key) != nil else {
                logger.debug("apply: event for key not found")
                linkError = .eventNotFound
                return
            }
            selectEvent(key)

        case let .record(title):
            // `recordingStartup != nil` also covers the loading window
            // before `runState` flips to `.recording` (and the failed
            // pane, which has its own Retry): re-entering
            // `startRecording` mid-startup would supersede the in-flight
            // start and discard its title.
            if recording.state.isRecording || recordingStartup != nil {
                route = .recording
            } else {
                await startRecording(title: title)
            }
        }
    }

    /// Clears the pending open-meeting intent after the detail VM has
    /// applied it.
    func consumeMeetingIntent() {
        pendingMeetingIntent = nil
    }

    /// Dismisses the link-error alert.
    func dismissLinkError() {
        linkError = nil
    }

    /// Copies a `biscotti://meeting/{uuid}` link for the meeting onto the
    /// general pasteboard. The link opens the meeting at its default view
    /// (Summary), matching the MCP `app_url` (functional spec §8).
    ///
    /// The write goes through the `writer` seam — the real `NSPasteboard`
    /// write by default, a capture in tests — so `make test` never
    /// mutates the developer's pasteboard (architecture §7).
    func copyMeetingLink(
        _ id: UUID,
        writer: @MainActor (String) -> Void = { string in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(string, forType: .string)
        }
    ) {
        writer(
            AppLink.meeting(id: id, target: .tab(.summary)).url.absoluteString
        )
    }

    /// Selects the meeting and stages the open intent, or fails with
    /// `.meetingNotFound` (leaving the current route untouched).
    private func openMeeting(id: UUID, target: MeetingTarget) async {
        let exists = await (try? store.meetingExists(id: id)) ?? false
        guard exists else {
            logger.debug("apply: meeting \(id) not found")
            linkError = .meetingNotFound
            return
        }
        select(id)
        meetingIntentToken &+= 1
        pendingMeetingIntent = MeetingOpenIntent(
            meetingID: id,
            target: target,
            token: meetingIntentToken
        )
    }
}

// MARK: - Queue API (MeetingDetailUI)

public extension AppCore {
    /// Enqueues a transcription for the given meeting (Retry path).
    func enqueueTranscription(meetingID: UUID) {
        postProcessing.enqueue(meetingID, kind: .transcribe)
    }

    /// Enqueues a re-transcription for the given meeting
    /// (Re-transcribe / Transcribe now path).
    ///
    /// - Parameter config: Optional one-off engine override (Re-transcribe
    ///   engine submenu). Nil uses the current engine target. Does not
    ///   change the user's engine selection.
    func enqueueReTranscription(
        meetingID: UUID,
        config: TranscriptionConfig? = nil
    ) {
        postProcessing.enqueue(meetingID, kind: .reTranscribe, config: config)
    }
}

// MARK: - Test support

package extension AppCore {
    /// Waits for the post-processing queue to drain.
    func awaitPendingTranscription() async {
        await postProcessing.awaitIdle()
    }

    /// Injects an `AutoStopState` for tests that need to verify the
    /// view model guard against mismatched meeting IDs.
    func setAutoStopForTesting(_ state: AutoStopState?) {
        autoStop = state
    }
}

// MARK: - Meetings search

extension AppCore {
    /// Search debounce: queries arriving within this window collapse into
    /// one search (skipped when typing fast).
    private static let meetingsSearchDebounce: Duration = .milliseconds(50)

    /// Grace window before the spinner appears. Searches that finish
    /// within it never show a spinner.
    private static let meetingsSearchSpinnerDelay: Duration = .milliseconds(150)

    /// Called when the toolbar query changes (bound from AppShellViewModel).
    /// Debounces via the `scheduler` seam before running the search. The
    /// spinner only appears if the search outlasts `meetingsSearchSpinnerDelay`.
    public func setMeetingsQuery(_ query: String) {
        meetingsQuery = query
        cancelMeetingsSearch()
        guard !query.isEmpty else {
            meetingsResults = []
            isSearchingMeetings = false
            return
        }
        route = .meetings
        isMeetingListVisible = true
        isSearchingMeetings = true
        meetingsResults = []
        let sched = scheduler
        let currentStore = store
        // Spinner grace: only show the spinner if the search is still
        // in flight after the delay elapses. Captured in a local so a
        // stale search task can never cancel a newer query's spinner.
        let spinnerTask = Task { [weak self] in
            do {
                try await sched.sleep(for: Self.meetingsSearchSpinnerDelay)
            } catch {
                return // cancelled
            }
            guard !Task.isCancelled else { return }
            self?.showsMeetingsSearchSpinner = true
        }
        meetingsSearchSpinnerTask = spinnerTask
        meetingsSearchTask = Task { [weak self] in
            do {
                try await sched.sleep(for: Self.meetingsSearchDebounce)
            } catch {
                return // cancelled
            }
            guard let self,
                  !Task.isCancelled,
                  meetingsQuery == query
            else { return }
            let hits = await (try? currentStore.searchHits(
                query, limit: 50
            )) ?? []
            spinnerTask.cancel()
            guard !Task.isCancelled, meetingsQuery == query
            else { return }
            meetingsResults = hits
            isSearchingMeetings = false
            showsMeetingsSearchSpinner = false
            autoSelectTopResult()
        }
    }

    /// Always selects the top search result (or empty if no results).
    /// Ensures the user sees the first match after every search, rather
    /// than a stale selection that might be below the fold.
    private func autoSelectTopResult() {
        if let topID = meetingsResults.first?.id {
            meetingsSelection = [topID]
        } else {
            meetingsSelection = []
        }
    }

    private func cancelMeetingsSearch() {
        meetingsSearchTask?.cancel()
        meetingsSearchTask = nil
        meetingsSearchSpinnerTask?.cancel()
        meetingsSearchSpinnerTask = nil
        isSearchingMeetings = false
        showsMeetingsSearchSpinner = false
    }

    /// Non-debounced search for the current query. Used after delete
    /// to refresh results immediately.
    private func rerunMeetingsSearchNow() async {
        // Cancel any in-flight debounced search (and its spinner task)
        // so a stale completion cannot land after this refresh.
        cancelMeetingsSearch()
        let currentQuery = meetingsQuery
        guard !currentQuery.isEmpty else { return }
        let hits = await (try? store.searchHits(
            currentQuery, limit: 50
        )) ?? []
        guard meetingsQuery == currentQuery else { return }
        meetingsResults = hits
        isSearchingMeetings = false
        showsMeetingsSearchSpinner = false
    }
}

// MARK: - Audio apps (Settings "Ignored Apps")

public extension AppCore {
    /// Bundle IDs of the apps using audio right now, as reported by meeting
    /// detection (helpers resolved to their parent app, Biscotti excluded).
    /// Feeds the Settings "Ignored Apps" picker.
    func currentAudioAppBundleIDs() async -> [String] {
        await detector.currentAudioAppBundleIDs()
    }
}

// MARK: - Detection handling

extension AppCore {
    private func consumeDetectorEvents() async {
        for await event in detector.events() {
            switch event {
            case let .started(app):
                await handleDetectionStarted(app: app)
            case let .stopped(app):
                await handleDetectionStopped(app: app)
            case .allMicUsersStopped:
                handleAllMicUsersStopped()
            case .micUsersResumed:
                handleMicUsersResumed()
            }
        }
    }

    private func handleDetectionStarted(
        app: DetectedApp
    ) async {
        detectionLogger.info(
            "Received .started for \(app.bundleID)"
        )

        // Suppress if monitor is off
        guard monitorForMeetings else {
            detectionLogger.info(
                "Suppressed: monitorForMeetings is off"
            )
            return
        }

        // Suppress if the user ignores this app
        guard !ignoredMeetingApps.contains(app.bundleID) else {
            detectionLogger.info(
                "Suppressed: \(app.bundleID) is an ignored app"
            )
            return
        }

        // Suppress if already recording
        if case let .recording(meetingID) = runState {
            noteMeetingPageDuringRecording(meetingID: meetingID)
            detectionLogger.info(
                "Suppressed: already recording"
            )
            return
        }

        // Suppress if a calendar notification was recently presented (de-dup)
        if let lastCal = lastCalendarNotificationDate {
            let elapsed = Date().timeIntervalSince(lastCal)
            let window = calendarSuppressionInterval
            if elapsed < window {
                detectionLogger.info(
                    "Suppressed: calendar prompt \(Int(elapsed))s ago (window \(Int(window))s)"
                )
                return
            }
        }

        detectionLogger.info(
            "Presenting ad-hoc notification for \(app.bundleID)"
        )

        // Present notification
        await notifications.present(
            .adHocDetected(
                bundleID: app.bundleID,
                appName: app.displayName
            )
        )

        // Track the detected app for stop matching
        activeDetectedBundleID = app.bundleID
        runState = .detectedPending
    }

    private func handleDetectionStopped(app: DetectedApp) async {
        // D1: remove the stopped app's ad-hoc notification regardless of
        // run state. This is a no-op when the notification was already
        // dismissed or removed by a recording start.
        await notifications.cancelAdHocDetected(bundleID: app.bundleID)

        await startAutoStopIfMeetingPagesClosed()

        // If pending detection and the stopped app matches, revert to idle
        if runState == .detectedPending,
           activeDetectedBundleID == app.bundleID
        {
            runState = .idle
            activeDetectedBundleID = nil
        }
    }

    /// When all non-Biscotti mic users stop (>=1 -> 0 transition),
    /// begin auto-stop countdown regardless of how the recording started.
    private func handleAllMicUsersStopped() {
        guard stopRecordingAutomatically else {
            detectionLogger.notice("Received .allMicUsersStopped -- no countdown: stopRecordingAutomatically is off")
            return
        }
        guard case let .recording(meetingID) = runState else {
            detectionLogger.notice("Received .allMicUsersStopped -- no countdown: not recording")
            return
        }
        // A meeting page still open means the user muted, not that the
        // meeting ended. A false stop loses audio, so wait for the page to
        // close (`handleDetectionStopped`) before counting down.
        guard !detector.hasBrowserWithMeetingTab else {
            detectionLogger.notice("Received .allMicUsersStopped -- countdown deferred: a meeting page is still open")
            autoStopDeferredForMeetingTab = true
            return
        }
        beginAutoStopCountdown(meetingID: meetingID)
    }

    /// A meeting page is (again) open while recording: remember it, and if
    /// an auto-stop countdown is running, call it off. The meeting is not
    /// over, even with nobody on the mic.
    private func noteMeetingPageDuringRecording(meetingID: UUID) {
        guard detector.hasBrowserWithMeetingTab else { return }
        meetingTabSeenDuringRecording = true
        guard autoStop?.meetingID == meetingID else { return }
        autoStopDeferredForMeetingTab = true
        cancelAutoStopCountdown(meetingID: meetingID, reason: .meetingPageOpen)
    }

    /// Starts the auto-stop countdown once the last meeting page is closed,
    /// for a recording that had one: either the countdown was held back
    /// while the page was open, or the recording never had a mic user at
    /// all. Does nothing while a page is open or someone is on the mic (the
    /// mic-stop event then starts the countdown as usual).
    func startAutoStopIfMeetingPagesClosed() async {
        guard autoStopDeferredForMeetingTab || meetingTabSeenDuringRecording,
              !detector.hasBrowserWithMeetingTab,
              stopRecordingAutomatically,
              case let .recording(meetingID) = runState,
              autoStop == nil
        else { return }

        guard await detector.confirmMicUsersStopped() else { return }

        // State may have moved while the mic state was read. That includes
        // the reason for being here: another call may have started the
        // countdown and the user chosen Keep Recording, which clears both
        // flags.
        guard autoStopDeferredForMeetingTab || meetingTabSeenDuringRecording,
              !detector.hasBrowserWithMeetingTab,
              stopRecordingAutomatically,
              runState == .recording(meetingID),
              autoStop == nil
        else { return }

        autoStopDeferredForMeetingTab = false
        meetingTabSeenDuringRecording = false
        detectionLogger.notice("Last meeting page closed -- starting the auto-stop countdown")
        beginAutoStopCountdown(meetingID: meetingID)
    }

    /// When a non-Biscotti mic user comes back after the stop event,
    /// silently cancel the auto-stop countdown for the current recording
    /// (card and notification). No-op when no countdown is active.
    private func handleMicUsersResumed() {
        // Someone is on the mic again: nothing left to defer.
        autoStopDeferredForMeetingTab = false
        guard case let .recording(meetingID) = runState,
              autoStop?.meetingID == meetingID
        else {
            detectionLogger.notice("Received .micUsersResumed -- no active countdown")
            return
        }
        cancelAutoStopCountdown(meetingID: meetingID, reason: .micUsersResumed)
    }
}

// MARK: - Auto-stop countdown

/// Why an auto-stop countdown ended, for the `Detection` log.
private enum AutoStopCountdownEnd: String {
    /// The user chose Keep Recording (card button or notification action).
    case keepRecording
    /// Non-self mic users came back (`.micUsersResumed`).
    case micUsersResumed
    /// The recording was stopped some other way (e.g. manually).
    case recordingStopped
    /// The countdown ran out and stopped the recording.
    case fired
    /// A meeting page is open again: the meeting is not over.
    case meetingPageOpen
}

extension AppCore {
    /// Cancels the active auto-stop countdown (if any) so recording
    /// continues. Called from both the notification action and the
    /// on-screen "Keep Recording" button.
    public func keepRecording() {
        if case let .recording(id) = runState {
            // The user's choice stands until something new happens: forget
            // that a meeting page was open, so an event still in flight for
            // the same page (its debounced `.stopped`) cannot start another
            // countdown. A page that opens later is noted again.
            autoStopDeferredForMeetingTab = false
            meetingTabSeenDuringRecording = false
            cancelAutoStopCountdown(meetingID: id, reason: .keepRecording)
        }
    }

    private func beginAutoStopCountdown(meetingID: UUID) {
        countdownTask?.cancel()

        let seconds = autoStopSeconds
        let sched = scheduler
        let notif = notifications

        // Publish observable state so the recording pane can render
        // the countdown card alongside the existing notification.
        autoStop = AutoStopState(
            meetingID: meetingID,
            deadline: Date().addingTimeInterval(TimeInterval(seconds)),
            total: TimeInterval(seconds)
        )
        detectionLogger.notice(
            "Auto-stop countdown begin: \(seconds, privacy: .public)s, meeting=\(meetingID.uuidString, privacy: .public)"
        )

        countdownTask = Task { [weak self] in
            // Present a single static notification (no per-second updates).
            await notif.present(
                .stopCountdown(
                    meetingID: meetingID,
                    secondsRemaining: seconds
                )
            )

            do {
                try await sched.sleep(for: .seconds(seconds))
            } catch {
                return // cancelled (keepRecording or manual stop)
            }
            guard !Task.isCancelled else { return }

            // Timer reached 0. A false stop loses audio, so confirm
            // actively that the mic is still unused before stopping: Core
            // Audio does not notify every mic-user return.
            guard let self else { return }
            guard await detector.confirmMicUsersStopped() else {
                guard !Task.isCancelled else { return }
                cancelAutoStopCountdown(meetingID: meetingID, reason: .micUsersResumed)
                return
            }
            guard !Task.isCancelled else { return }
            // Same care for the other in-call signal: a meeting page that
            // is open now means the meeting goes on, mic or not.
            guard !detector.hasBrowserWithMeetingTab else {
                autoStopDeferredForMeetingTab = true
                cancelAutoStopCountdown(meetingID: meetingID, reason: .meetingPageOpen)
                return
            }
            await stopRecording(endingCountdownBecause: .fired)
        }
    }

    private func cancelAutoStopCountdown(meetingID: UUID, reason: AutoStopCountdownEnd) {
        if autoStop != nil {
            let outcome = reason == .fired ? "fired" : "cancelled"
            detectionLogger.notice(
                "Auto-stop countdown \(outcome, privacy: .public): reason=\(reason.rawValue, privacy: .public), meeting=\(meetingID.uuidString, privacy: .public)"
            )
        }
        countdownTask?.cancel()
        countdownTask = nil
        autoStop = nil
        // Fire-and-forget: removing the countdown notification is a
        // best-effort UI cleanup (remove pending + delivered banners).
        // If this races with quit-while-recording, the app terminates
        // before the notification is removed, which is acceptable --
        // the banner simply expires naturally on the next reboot or
        // notification-center clear.
        Task {
            await notifications.cancelCountdown(meetingID: meetingID)
        }
    }
}

// MARK: - Notification action handling

extension AppCore {
    private func consumeNotificationActions() async {
        for await action in notifications.actions() {
            switch action {
            case let .openAndRecord(eventKey):
                await recordDetectedEvent(eventKey: eventKey)

            case .keepRecording:
                keepRecording()
                route = .recording
            }
        }
    }
}

// MARK: - Calendar-start timers

extension AppCore {
    /// How long a calendar notification stays after the meeting starts (C1).
    nonisolated static let calendarNotificationLifetime: TimeInterval = 300

    /// Filters upcoming events by the calendar notification mode.
    /// Pure and testable.
    nonisolated static func eventsToNotify(
        _ upcoming: [CalendarEvent], mode: CalendarNotificationMode
    ) -> [CalendarEvent] {
        switch mode {
        case .never: []
        case .allMeetings: upcoming.filter(\.isMeetingLike)
        case .videoConferencing: upcoming.filter { $0.conferenceURL != nil }
        }
    }

    private func scheduleCalendarTimers() {
        // Cancel all existing timers
        for (_, task) in calendarTimerTasks {
            task.cancel()
        }
        calendarTimerTasks.removeAll()

        for event in Self.eventsToNotify(upcoming, mode: calendarNotificationMode) {
            let delay = event.start.timeIntervalSinceNow
            guard delay > 0 else { continue } // already started

            let key = event.id
            let sched = scheduler
            calendarTimerTasks[key] = Task { [weak self] in
                do {
                    try await sched.sleep(for: .seconds(delay))
                } catch {
                    return // cancelled
                }
                guard let self, !Task.isCancelled else { return }
                await handleCalendarTimerFired(event: event)
            }
        }
    }

    private func handleCalendarTimerFired(
        event: CalendarEvent
    ) async {
        // Re-check mode in case it changed since the timer was scheduled
        switch calendarNotificationMode {
        case .never:
            return
        case .videoConferencing where event.conferenceURL == nil:
            return
        default:
            break
        }

        // Suppress if already recording
        guard runState == .idle || runState == .detectedPending
        else { return }

        // Skip if the Mac slept through start + lifetime (notification
        // would already be expired).
        guard Self.shouldPostCalendarNotification(
            eventStart: event.start, now: Date()
        ) else {
            logger.info(
                "handleCalendarTimerFired: skipped expired notification for \(event.id)"
            )
            return
        }

        lastCalendarNotificationDate = Date()

        await notifications.present(
            .meetingStarting(
                eventKey: event.id,
                title: event.title,
                joinURL: event.conferenceURL,
                start: event.start
            )
        )

        let expiry = event.start.addingTimeInterval(
            Self.calendarNotificationLifetime
        )
        scheduleCalendarNotificationExpiry(
            eventKey: event.id, at: expiry
        )
    }

    /// False once the notification would already be expired
    /// (now >= start + lifetime).
    nonisolated static func shouldPostCalendarNotification(
        eventStart: Date, now: Date
    ) -> Bool {
        let expiry = eventStart.addingTimeInterval(
            calendarNotificationLifetime
        )
        return now < expiry
    }

    private func scheduleCalendarNotificationExpiry(
        eventKey: String, at expiry: Date
    ) {
        calendarNotificationExpiryTasks[eventKey]?.cancel()
        let delay = expiry.timeIntervalSinceNow
        let sched = scheduler
        calendarNotificationExpiryTasks[eventKey] = Task { [weak self] in
            if delay > 0 {
                do {
                    try await sched.sleep(for: .seconds(delay))
                } catch { return }
            }
            guard let self, !Task.isCancelled else { return }
            calendarNotificationExpiryTasks[eventKey] = nil
            await notifications.cancelMeetingStarting(eventKey: eventKey)
        }
    }

    private func cancelAllCalendarNotificationExpiryTasks() {
        for (_, task) in calendarNotificationExpiryTasks {
            task.cancel()
        }
        calendarNotificationExpiryTasks.removeAll()
    }

    /// Mirrors `calendar.upcoming` into `self.upcoming` and reschedules
    /// calendar-start timers whenever the upstream changes.
    ///
    /// NOTE: The `[weak self]` closure captures self weakly, but the
    /// `while let self` loop holds a strong reference for the duration
    /// of each iteration. If `calendar.upcoming` never changes, the
    /// task blocks in `withCheckedContinuation` holding self strongly.
    /// This is acceptable because AppCore is process-lifetime -- it is
    /// never deallocated while the app is running.
    private func startUpcomingMirrorTask() {
        upcomingMirrorTask?.cancel()
        upcomingMirrorTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                // Register tracking on the calendar's upcoming property.
                // onChange fires when the property changes; we then read
                // the new value on the MainActor.
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    withObservationTracking {
                        _ = self.calendar.upcoming
                    } onChange: {
                        continuation.resume()
                    }
                }
                guard !Task.isCancelled else { return }
                upcoming = calendar.upcoming
                scheduleCalendarTimers()
            }
        }
    }

    /// Fires at each wall-clock minute boundary to update `minuteTick`.
    ///
    /// Computes the delay to the next :00 second mark, sleeps via the
    /// scheduler seam (deterministic in tests), then reschedules. The
    /// `minuteTick` update triggers `displayedUpcoming` recomputation
    /// and re-renders any view reading relative-time labels from it.
    private func startMinuteTickTask() {
        minuteTickTask?.cancel()
        let sched = scheduler
        minuteTickTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                // Compute delay to the next minute boundary.
                let now = Date()
                let cal = Foundation.Calendar.current
                let nextMinute = cal.nextDate(
                    after: now,
                    matching: DateComponents(second: 0),
                    matchingPolicy: .nextTime
                ) ?? now.addingTimeInterval(60)
                let delay = max(
                    nextMinute.timeIntervalSince(now), 0.1
                )

                do {
                    try await sched.sleep(
                        for: .milliseconds(Int(delay * 1000))
                    )
                } catch {
                    return // cancelled
                }
                guard !Task.isCancelled else { return }
                minuteTick = Date()
            }
        }
    }

    /// Test-only: directly sets `minuteTick` to a specific date so
    /// tests can verify filtering/label recomputation without real delays.
    package func setMinuteTick(_ date: Date) {
        minuteTick = date
    }
}

// MARK: - Notification cleanup (L1)

extension AppCore {
    struct ScheduledExpiry: Equatable {
        let eventKey: String
        let expiry: Date
    }

    struct LaunchNotificationCleanupPlan: Equatable {
        var adHocBundleIDsToRemove: [String] = []
        var meetingEventKeysToRemove: [String] = []
        var meetingExpiriesToSchedule: [ScheduledExpiry] = []
    }

    nonisolated static func launchNotificationCleanupPlan(
        _ delivered: [DeliveredOfferNotification], now: Date
    ) -> LaunchNotificationCleanupPlan {
        var plan = LaunchNotificationCleanupPlan()
        for item in delivered {
            switch item {
            case let .adHocDetected(bundleID):
                plan.adHocBundleIDsToRemove.append(bundleID)
            case let .meetingStarting(eventKey, meetingStart):
                let expiry = meetingStart.addingTimeInterval(
                    calendarNotificationLifetime
                )
                if expiry <= now {
                    plan.meetingEventKeysToRemove.append(eventKey)
                } else {
                    plan.meetingExpiriesToSchedule.append(
                        ScheduledExpiry(
                            eventKey: eventKey, expiry: expiry
                        )
                    )
                }
            }
        }
        return plan
    }

    private func cleanUpStaleNotificationsOnLaunch() async {
        let delivered = await notifications
            .deliveredOfferNotifications()
        let plan = Self.launchNotificationCleanupPlan(
            delivered, now: Date()
        )
        logger.info(
            "L1 cleanup: \(plan.adHocBundleIDsToRemove.count) ad-hoc, \(plan.meetingEventKeysToRemove.count) expired cal, \(plan.meetingExpiriesToSchedule.count) deferred cal"
        )
        for bundleID in plan.adHocBundleIDsToRemove {
            await notifications.cancelAdHocDetected(
                bundleID: bundleID
            )
        }
        for eventKey in plan.meetingEventKeysToRemove {
            await notifications.cancelMeetingStarting(
                eventKey: eventKey
            )
        }
        for item in plan.meetingExpiriesToSchedule {
            scheduleCalendarNotificationExpiry(
                eventKey: item.eventKey, at: item.expiry
            )
        }
    }
}

// MARK: - Association

extension AppCore {
    /// Fetches calendar events near a given date for the association
    /// picker. Delegates to `CalendarService.eventsNear(_:)` which
    /// uses a +/- 1.5h window and caches DTOs for snapshot resolution.
    public func eventsNear(_ date: Date) async -> [CalendarEvent] {
        await calendar.eventsNear(date)
    }

    /// Corrects the calendar association for a meeting. Pass `nil` to
    /// remove the association entirely.
    ///
    /// Non-destructive: fetches/builds the new snapshot FIRST. Only
    /// after success does it clear the old association and persist the
    /// new one. A failed lookup leaves the existing association intact.
    public func correctAssociation(
        meetingID: UUID,
        eventKey: String?
    ) async {
        do {
            if let eventKey {
                // Fetch the new snapshot BEFORE clearing the old one.
                // If this fails, the existing association is preserved.
                guard let input = await calendar.snapshot(forKey: eventKey)
                else {
                    logger.warning(
                        "Association correction: snapshot lookup failed for key \(eventKey); existing association preserved"
                    )
                    return
                }
                try await store.clearSnapshot(for: meetingID)
                try await store.setParticipants(
                    [], organizer: nil, for: meetingID
                )
                try await persistSnapshot(input, for: meetingID)
            } else {
                // Explicit unlink: clear the association.
                try await store.clearSnapshot(for: meetingID)
                try await store.setParticipants(
                    [], organizer: nil, for: meetingID
                )
            }
        } catch {
            logger.error("Association correction failed: \(error)")
        }
    }

    private func associateEvent(
        _ event: CalendarEvent,
        with meetingID: UUID
    ) async {
        guard let input = await calendar.snapshot(forKey: event.id)
        else { return }

        do {
            try await persistSnapshot(input, for: meetingID)
        } catch {
            logger.error("Calendar association failed: \(error)")
        }
    }

    /// Builds a `CalendarSnapshot` from a `CalendarSnapshotInput`, persists
    /// it and any associated participants for the given meeting.
    ///
    /// NOTE: Field-by-field coupling -- `CalendarSnapshotInput` and
    /// `CalendarSnapshot` live in separate modules (Calendar vs DataStore)
    /// with deliberately no shared dependency. When either type gains a
    /// new field, this mapping must be updated manually.
    private func persistSnapshot(
        _ input: CalendarSnapshotInput,
        for meetingID: UUID
    ) async throws {
        let snapshot = CalendarSnapshot(
            eventIdentifier: input.eventIdentifier,
            calendarItemIdentifier: input.calendarItemIdentifier,
            calendarItemExternalIdentifier: input.calendarItemExternalIdentifier,
            occurrenceStartDate: input.occurrenceStartDate,
            compositeKey: input.compositeKey,
            title: input.title,
            startDate: input.startDate,
            endDate: input.endDate,
            isAllDay: input.isAllDay,
            location: input.location,
            url: input.url,
            timeZone: input.timeZone,
            eventNotes: input.eventNotes,
            status: input.status,
            availability: input.availability,
            calendarTitle: input.calendarTitle,
            calendarColorHex: input.calendarColorHex,
            conferenceURL: input.conferenceURL,
            conferencePlatform: input.conferencePlatform
        )
        try await store.setSnapshot(snapshot, for: meetingID)
        try await persistParticipants(from: input, for: meetingID)

        // Apply the event title to the meeting (unless the user
        // has manually edited the title).
        if !input.title.isEmpty {
            try await store.applyEventTitle(input.title, for: meetingID)
        }
    }

    /// Creates or resolves Person rows from the input's participants and sets
    /// them on the meeting, including the current-user marker.
    private func persistParticipants(
        from input: CalendarSnapshotInput,
        for meetingID: UUID
    ) async throws {
        var personIDs: [UUID] = []
        var organizerID: UUID?
        var currentUserID: UUID?

        if let org = input.organizer {
            let pid = try await store.findOrCreatePerson(
                name: org.name ?? "Unknown", email: org.email
            )
            organizerID = pid
            if org.isCurrentUser { currentUserID = pid }
        }
        for attendee in input.attendees {
            let pid = try await store.findOrCreatePerson(
                name: attendee.name ?? "Unknown", email: attendee.email
            )
            personIDs.append(pid)
            if currentUserID == nil, attendee.isCurrentUser { currentUserID = pid }
        }

        try await store.setParticipants(
            personIDs, organizer: organizerID,
            currentUser: currentUserID, for: meetingID
        )
    }
}

// MARK: - Delete

extension AppCore {
    /// Deletes a meeting's on-disk recording files and its DataStore row.
    ///
    /// **Order:** files are deleted first (best-effort), then the DB row.
    /// Rationale: if the DB delete fails after files are removed, the
    /// meeting row lingers but its audio refs already show `isPresent ==
    /// false` on next reconciliation -- a recoverable state. The reverse
    /// (DB deleted, files orphaned) is unrecoverable without a separate
    /// storage scan.
    ///
    /// After deletion, reloads summaries, computes the nearest neighbor
    /// in the active order (browse or search), and selects it so the
    /// user sees the next meeting instead of a dead detail pane. When the
    /// list is hidden (a single meeting was open full-width) there is no
    /// list context for a neighbor, so it clears the selection and goes Home.
    public func deleteMeeting(meetingID: UUID) async {
        // Recording guard is in deleteSingleMeetingInternal; if it
        // refuses (returns false), return early so route/selection
        // stay unchanged (e.g. route stays .recording).
        let deleted = await deleteSingleMeetingInternal(meetingID: meetingID)
        guard deleted else { return }

        guard isMeetingListVisible else {
            await reloadSummaries()
            meetingsSelection = []
            route = .home
            return
        }

        // 4. Compute neighbor before refresh.
        let activeOrder: [UUID] = meetingsQuery.isEmpty
            ? summaries.map(\.id)
            : meetingsResults.map(\.id)
        let neighbor = Self.neighborID(
            in: activeOrder, removing: meetingID
        )

        // 5. Refresh UI.
        await reloadSummaries()
        if !meetingsQuery.isEmpty {
            await rerunMeetingsSearchNow()
        }

        // 6. Validate neighbor still exists, else empty (placeholder).
        let refreshed: [UUID] = meetingsQuery.isEmpty
            ? summaries.map(\.id)
            : meetingsResults.map(\.id)
        if let neighbor, refreshed.contains(neighbor) {
            meetingsSelection = [neighbor]
        } else {
            meetingsSelection = []
        }
        route = .meetings
    }

    /// Batch-deletes multiple meetings' on-disk recording files and DB rows.
    ///
    /// Computes the post-delete neighbor from the first selected meeting in
    /// the active order (browse or search), then deletes all selected
    /// meetings. Resilient: individual failures are logged but do not abort
    /// the batch.
    public func deleteMeetings(_ ids: Set<UUID>) async {
        guard !ids.isEmpty else { return }

        // Compute a surviving neighbor: the first element after the last
        // deleted item in active order that is NOT itself being deleted,
        // falling back to the first element before the first deleted item.
        let activeOrder: [UUID] = meetingsQuery.isEmpty
            ? summaries.map(\.id)
            : meetingsResults.map(\.id)
        let neighbor: UUID? = Self.batchNeighborID(
            in: activeOrder, removing: ids
        )

        // Delete each meeting (files + DB row). Skip actively-recording
        // meetings (the single-delete guard handles this per call).
        var deletedAny = false
        for id in ids {
            let deleted = await deleteSingleMeetingInternal(meetingID: id)
            if deleted { deletedAny = true }
        }

        // If every requested id was refused, return early without
        // changing route or selection.
        guard deletedAny else { return }

        // Refresh UI.
        await reloadSummaries()
        if !meetingsQuery.isEmpty {
            await rerunMeetingsSearchNow()
        }

        // Resolve post-delete selection.
        let refreshed: [UUID] = meetingsQuery.isEmpty
            ? summaries.map(\.id)
            : meetingsResults.map(\.id)
        if let neighbor, refreshed.contains(neighbor) {
            meetingsSelection = [neighbor]
        } else {
            meetingsSelection = []
        }
        route = .meetings
    }

    /// Deletes a single meeting's files and DB row without touching
    /// selection or refreshing summaries. Used by both `deleteMeeting`
    /// and `deleteMeetings` to avoid duplicated file/DB logic.
    ///
    /// - Returns: `true` if the meeting was deleted, `false` if deletion
    ///   was refused (e.g. the meeting is actively recording).
    @discardableResult
    private func deleteSingleMeetingInternal(meetingID: UUID) async -> Bool {
        // Guard: refuse to delete a meeting that is actively recording.
        if recording.state.isRecording,
           recording.state.meetingID == meetingID
        {
            logger.warning(
                "deleteSingleMeetingInternal: refusing to delete actively-recording meeting \(meetingID)"
            )
            return false
        }

        // Drop any waiting queue entry so a queued import/recording
        // doesn't start transcribing a deleted meeting. A running entry
        // is left alone; its services will fail gracefully.
        postProcessing.remove(meetingID)

        // 1. Collect on-disk paths from the store BEFORE deleting the row.
        let filePaths: [String]
        do {
            filePaths = try await store.audioFilePaths(
                meetingID: meetingID
            )
        } catch {
            filePaths = []
            logger.warning(
                "deleteSingleMeetingInternal: failed to read audio paths for \(meetingID): \(error)"
            )
        }

        // 2. Delete files best-effort (missing files are fine).
        deleteRecordingFiles(filePaths)

        // 3. Delete the DB row.
        do {
            try await store.delete(meetingID: meetingID)
        } catch {
            logger.error(
                "deleteSingleMeetingInternal: DB delete failed for \(meetingID): \(error)"
            )
        }

        return true
    }

    /// The element AFTER `id` (next/older), or the one BEFORE if `id`
    /// was last, or nil if `id` was the only element / not found.
    /// Pure and unit-tested.
    static func neighborID(
        in ordered: [UUID], removing id: UUID
    ) -> UUID? {
        guard let idx = ordered.firstIndex(of: id) else { return nil }
        if idx + 1 < ordered.count { return ordered[idx + 1] }
        if idx - 1 >= 0 { return ordered[idx - 1] }
        return nil
    }

    /// Finds the best surviving neighbor after a batch removal.
    ///
    /// Prefers the nearest survivor after the last removed index, then
    /// the nearest before the first removed index, then any survivor at
    /// all (handles non-contiguous gaps like ⌘-click skip-selection).
    static func batchNeighborID(
        in ordered: [UUID], removing ids: Set<UUID>
    ) -> UUID? {
        guard !ids.isEmpty else { return nil }
        let removedIndices = ordered.indices.filter { ids.contains(ordered[$0]) }
        guard let firstRemoved = removedIndices.first,
              let lastRemoved = removedIndices.last
        else { return nil }

        // Prefer: nearest after the last removed element
        let afterSlice = ordered.suffix(from: min(lastRemoved + 1, ordered.count))
        if let neighbor = afterSlice.first(where: { !ids.contains($0) }) {
            return neighbor
        }
        // Then: nearest before the first removed element
        let beforeSlice = ordered.prefix(firstRemoved)
        if let neighbor = beforeSlice.last(where: { !ids.contains($0) }) {
            return neighbor
        }
        // Fallback: any survivor (covers non-contiguous gaps)
        return ordered.first(where: { !ids.contains($0) })
    }

    /// Best-effort removal of audio files and their per-meeting directory.
    private func deleteRecordingFiles(_ paths: [String]) {
        let fileManager = FileManager.default
        var parentDirectories: Set<String> = []

        for path in paths {
            let url = URL(fileURLWithPath: path)
            do {
                try fileManager.removeItem(at: url)
            } catch let error as NSError
                where error.domain == NSCocoaErrorDomain
                && error.code == NSFileNoSuchFileError
            {
                // File already gone -- not an error.
            } catch {
                logger.warning(
                    "deleteMeeting: failed to remove \(path): \(error)"
                )
            }
            parentDirectories.insert(
                url.deletingLastPathComponent().path
            )
        }

        // Remove empty per-meeting directories.
        for dirPath in parentDirectories {
            let dirURL = URL(fileURLWithPath: dirPath)
            if let contents = try? fileManager.contentsOfDirectory(
                at: dirURL, includingPropertiesForKeys: nil
            ), contents.isEmpty {
                try? fileManager.removeItem(at: dirURL)
            }
        }
    }
}

// MARK: - Fallback no-op types for default speechEngines init

/// No-op `Transcribing` used when `AppCore` is created without an explicit
/// `speechEngines` parameter (tests, previews). All calls return defaults.
private struct FallbackNoOpTranscribing: Transcribing {
    func ensureModelsDownloaded(
        _: Set<ModelComponent>,
        status _: (@Sendable (String) -> Void)?,
        progress _: (@Sendable (Double) -> Void)?
    ) async throws {}

    func processAudio(
        mic _: URL?,
        system _: URL?,
        customVocabulary _: [String],
        config _: TranscriptionConfig
    ) async throws -> TranscriptResult {
        TranscriptResult(
            id: UUID(),
            createdAt: Date(),
            transcriptionMethodId: "noop",
            language: "en",
            speakerCount: 0,
            segments: [],
            processingDuration: 0
        )
    }

    func modelsPresent(_: Set<ModelComponent>) async -> Bool {
        false
    }

    func deleteModels(_: Set<ModelComponent>) async throws {}
    func shutdown() async {}
}

/// No-op `AppleSpeechProviding` used when `AppCore` is created without
/// an explicit `speechEngines` parameter.
private struct FallbackNoOpAppleSpeech: AppleSpeechProviding {
    func availability() -> AppleSpeechAvailability {
        .requiresOSUpdate(
            currentMajor: ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        )
    }

    func supportedLocales() async -> [String] {
        []
    }

    func supportedLocale(equivalentTo _: String) async -> String? {
        nil
    }

    func assetsInstalled(locale _: String) async -> Bool {
        false
    }

    func installAssets(
        locale _: String,
        progress _: @escaping @Sendable (Double?) -> Void
    ) async throws {}
}
