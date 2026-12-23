import AudioCapture
import MeetingCatalog
import Observation
import os

private let logger = Logger(
    subsystem: "net.scosman.biscotti",
    category: "Detection"
)

// MARK: - Per-app state machine types

private enum CallPhase {
    case idle
    /// Mic came up; waiting for it to stay up for `startDebounce` before
    /// treating this as a real meeting.
    case pendingStart
    /// Meeting confirmed — `.started` has been emitted.
    case active
    /// Mic went down while active; waiting for sustained silence
    /// (`stopDebounce`) before treating the meeting as ended.
    case pendingStop
}

private struct AppCallState {
    let app: DetectedApp
    var phase: CallPhase = .idle
}

/// OR-merges the in-call signal across processes sharing a parent app.
///
/// The signal is the microphone: a watch-listed app *holding the mic*,
/// persistently, is in a meeting. Output is intentionally not a signal: far
/// too many non-meeting apps play audio. A browser additionally counts as
/// in a call while it has a meeting page open (see
/// `setBrowsersWithMeetingTab`), which covers a call joined muted, where
/// the browser never takes the mic.
private struct MergedFlags {
    let app: DetectedApp
    var mic: Bool
}

// MARK: - MeetingDetector

/// Observes audio process activity and emits debounced detection events
/// when a watch-listed meeting app starts or stops using the microphone.
///
/// Detection is mic-driven and edge-triggered, with no instantaneous
/// polling: a meeting becomes `.started` once a watch-listed app holds the
/// mic *continuously* for `startDebounce`, and `.stopped` once the mic
/// stays released for `stopDebounce`. Any mic-drop during the start window
/// aborts (so a brief mic probe never notifies); the debounce timers are
/// cancelled on the opposite edge rather than re-sampled at fire time, so
/// the outcome never depends on which instant the timer happens to land on.
///
/// Uses the `MeetingCatalog` watchlist to filter relevant apps and resolves
/// helper processes to their parent app.
///
/// **Rule: the stop path confirms actively.** Detection is driven by Core
/// Audio notifications, but they can miss a change: a process that starts
/// input while its IO already runs (e.g. Safari after a Meet mic switch)
/// sends no notification. `.allMicUsersStopped` drives auto-stop, and a
/// false stop loses audio, so while the non-self mic-user set is empty
/// the detector also reads the state actively every
/// `micActiveCheckInterval` (for `micStopDebounce + micStopConfirmWindow`),
/// reads it again before it emits `.allMicUsersStopped`, and offers
/// `confirmMicUsersStopped()` for a last check before the stop.
@MainActor @Observable
public final class MeetingDetector {
    // MARK: - Dependencies

    private let catalog: any MeetingCatalog
    private let source: any ActivitySource
    private let clock: AnyClock

    // MARK: - State

    private var observeTask: Task<Void, Never>?
    private var eventContinuation: AsyncStream<DetectionEvent>.Continuation?
    private var diagnosticsContinuation: AsyncStream<DetectionDiagnostic>.Continuation?
    private var appStates: [String: AppCallState] = [:]
    private var debounceTasks: [String: Task<Void, Never>] = [:]

    /// The most recent audio snapshot, kept so a change in
    /// `browsersWithMeetingTab` can be applied without waiting for the next
    /// audio notification.
    private var lastSnapshot: [AudioProcess] = []

    /// Browsers (parent bundle IDs) that currently have a meeting page
    /// open. Empty unless something calls `setBrowsersWithMeetingTab`.
    private var browsersWithMeetingTab: Set<String> = []

    /// The non-self processes using the mic in the previous snapshot.
    /// Used to detect the >=1 -> 0 transition (and to log set changes).
    private var nonSelfMicUsers: [MicUser] = []

    /// `clock.elapsed()` when the non-self mic-user set last went empty;
    /// nil while mic users are present. The gap durations in diagnostics
    /// are measured from here.
    private var micUsersDroppedAt: Duration?

    /// Pending debounce task for the all-mic-users-stopped event.
    /// Cancelled when a non-self mic user reappears before the debounce elapses.
    private var micStopDebounceTask: Task<Void, Never>?

    /// Reads the activity state every `micActiveCheckInterval` while the
    /// non-self mic-user set is empty (see the type's stop-path rule).
    private var micActiveCheckTask: Task<Void, Never>?

    /// Whether `.allMicUsersStopped` was emitted for the current gap and
    /// no `.micUsersResumed` has followed it yet.
    private var awaitingMicUsersResume = false

    // MARK: - Debounce constants

    public let startDebounce: Duration = .seconds(3)
    public let stopDebounce: Duration = .seconds(8)
    public let micStopDebounce: Duration = .seconds(5)

    /// Interval of the active mic-user reads while the set is empty.
    public let micActiveCheckInterval: Duration = .seconds(1)

    /// How long the active reads continue after `micStopDebounce`. Covers
    /// AppCore's 10 s auto-stop countdown, so a mic user that returns
    /// without a notification cancels the countdown within about 1 s.
    public let micStopConfirmWindow: Duration = .seconds(15)

    /// The bundle ID prefix of the current app, used to exclude Biscotti's
    /// own mic usage from the "non-self mic users" set. Matches any
    /// bundle ID that starts with this prefix (covers the main app and
    /// helper XPC services like the transcriber).
    private let selfBundlePrefix: String

    // MARK: - Init

    /// Creates a detector with an injected clock for deterministic tests.
    public init(
        catalog: any MeetingCatalog,
        source: any ActivitySource,
        clock: AnyClock,
        selfBundlePrefix: String = "net.scosman.biscotti"
    ) {
        self.catalog = catalog
        self.source = source
        self.clock = clock
        self.selfBundlePrefix = selfBundlePrefix
    }

    /// Creates a detector using `ContinuousClock` and the default live
    /// activity source.
    public convenience init(
        catalog: any MeetingCatalog,
        source: any ActivitySource = LiveActivitySource()
    ) {
        self.init(
            catalog: catalog,
            source: source,
            clock: AnyClock(ContinuousClock())
        )
    }

    // MARK: - Public API

    /// Returns a stream of debounced detection events.
    ///
    /// Calling this a second time finishes the previous stream and returns
    /// a new one. Events flow only to the most recent consumer.
    public func events() -> AsyncStream<DetectionEvent> {
        eventContinuation?.finish()
        eventContinuation = nil

        return AsyncStream(bufferingPolicy: .unbounded) { continuation in
            self.eventContinuation = continuation
        }
    }

    /// Returns a stream of `DetectionDiagnostic` records — every non-self
    /// mic-user set change, mic-stop debounce decision (with gap
    /// durations) and emitted event, in order. Same single-consumer
    /// semantics as `events()`; finished by `stop()`. The records are also
    /// logged whether or not anyone subscribes.
    public func diagnostics() -> AsyncStream<DetectionDiagnostic> {
        diagnosticsContinuation?.finish()
        diagnosticsContinuation = nil

        return AsyncStream(bufferingPolicy: .unbounded) { continuation in
            self.diagnosticsContinuation = continuation
        }
    }

    /// Begin observing audio process activity.
    public func start() {
        guard observeTask == nil else { return }
        observeTask = Task { [weak self] in
            guard let self else { return }
            let stream = source.activityStream()
            for await snapshot in stream {
                guard !Task.isCancelled else { break }
                processSnapshot(snapshot)
            }
        }
    }

    /// Reads the activity state now and processes it like a notified
    /// snapshot, so a mic user that came back without a notification
    /// emits `.micUsersResumed`. Call this right before acting on
    /// `.allMicUsersStopped` (AppCore does, before an auto-stop).
    ///
    /// - Returns: `true` if no non-self process uses the mic. Also `true`
    ///   when the detector is not running (nothing to confirm against).
    public func confirmMicUsersStopped() async -> Bool {
        guard observeTask != nil else { return true }
        let snapshot = await source.currentSnapshot()
        guard observeTask != nil else { return true }
        processSnapshot(snapshot)
        return nonSelfMicUsers.isEmpty
    }

    /// Tells the detector which browsers have a meeting page open right now.
    ///
    /// A listed browser counts as in a call even without the microphone, so
    /// a meeting joined muted is detected. The signal goes through the same
    /// per-app state machine as the mic: it is debounced the same way, and a
    /// browser that has both a meeting page and the mic produces one
    /// `.started`, not two. Pass an empty set to drop the signal.
    public func setBrowsersWithMeetingTab(_ bundleIDs: Set<String>) {
        guard bundleIDs != browsersWithMeetingTab else { return }
        browsersWithMeetingTab = bundleIDs
        guard observeTask != nil else { return }
        feedCallSignals(from: lastSnapshot)
    }

    /// Whether any browser currently has a meeting page open (always false
    /// unless something feeds `setBrowsersWithMeetingTab`).
    public var hasBrowserWithMeetingTab: Bool {
        !browsersWithMeetingTab.isEmpty
    }

    /// Reads the activity state now and returns the apps using audio (see
    /// `AudioApps.bundleIDs`). Works whether or not the detector is running.
    public func currentAudioAppBundleIDs() async -> [String] {
        let snapshot = await source.currentSnapshot()
        return AudioApps.bundleIDs(
            in: snapshot,
            selfBundlePrefix: selfBundlePrefix,
            catalog: catalog
        )
    }

    /// Stop observing. Emits `.stopped` for any active/pending-stop apps
    /// and finishes the event stream.
    public func stop() {
        observeTask?.cancel()
        observeTask = nil

        for task in debounceTasks.values {
            task.cancel()
        }
        debounceTasks.removeAll()

        micStopDebounceTask?.cancel()
        micStopDebounceTask = nil
        micActiveCheckTask?.cancel()
        micActiveCheckTask = nil

        for (_, state) in appStates {
            switch state.phase {
            case .active, .pendingStop:
                emit(.stopped(app: state.app))
                report(.meetingStopped(state.app))
            case .idle, .pendingStart:
                break
            }
        }
        appStates.removeAll()
        lastSnapshot = []
        nonSelfMicUsers = []
        micUsersDroppedAt = nil
        awaitingMicUsersResume = false

        eventContinuation?.finish()
        eventContinuation = nil
        diagnosticsContinuation?.finish()
        diagnosticsContinuation = nil
    }

    // MARK: - Snapshot processing pipeline

    private func processSnapshot(_ snapshot: [AudioProcess]) {
        // Track non-self mic users across ALL processes (not just watchlist).
        // Fires .allMicUsersStopped on the >=1 -> 0 transition and
        // .micUsersResumed when users return after that event.
        updateMicUserTracking(snapshot)

        lastSnapshot = snapshot
        feedCallSignals(from: snapshot)
    }

    /// Derives each watch-listed app's in-call signal from `snapshot` and
    /// the meeting-tab set, and feeds the per-app state machines.
    private func feedCallSignals(from snapshot: [AudioProcess]) {
        // Step 1 & 2: Filter to watchlist, resolve helpers, OR-merge the
        // mic flag for processes that share a parent.
        var merged: [String: MergedFlags] = [:]

        for process in snapshot {
            guard let bundleID = process.bundleID else { continue }
            guard catalog.isMeetingApp(bundleID: bundleID) else { continue }

            let parentID = catalog.parentBundleID(
                forHelperBundleID: bundleID
            ) ?? bundleID
            let name = catalog.displayName(forBundleID: parentID) ?? parentID

            if var existing = merged[parentID] {
                existing.mic = existing.mic || process.isRunningInput
                merged[parentID] = existing
            } else {
                let app = DetectedApp(bundleID: parentID, displayName: name)
                merged[parentID] = MergedFlags(
                    app: app,
                    mic: process.isRunningInput
                )
            }
        }

        // A browser with a meeting page open is in a call, mic or not.
        for browserID in browsersWithMeetingTab {
            let name = catalog.displayName(forBundleID: browserID) ?? browserID
            merged[
                browserID,
                default: MergedFlags(
                    app: DetectedApp(bundleID: browserID, displayName: name),
                    mic: false
                )
            ].mic = true
        }

        // Step 3: Feed per-app state machines.
        for (parentID, flags) in merged {
            feedStateMachine(parentID: parentID, app: flags.app, mic: flags.mic)
        }

        // Step 4: Handle apps that disappeared from the snapshot.
        let presentParentIDs = Set(merged.keys)
        for parentID in appStates.keys where !presentParentIDs.contains(parentID) {
            guard let state = appStates[parentID] else { continue }
            feedStateMachine(parentID: parentID, app: state.app, mic: false)
        }
    }

    // MARK: - State machine transitions

    private func feedStateMachine(
        parentID: String,
        app: DetectedApp,
        mic: Bool
    ) {
        let state = appStates[parentID] ?? AppCallState(app: app)

        switch state.phase {
        case .idle:
            if mic {
                enterPendingStart(parentID: parentID, app: app)
            }

        case .pendingStart:
            if !mic {
                // Mic dropped before it stayed up for `startDebounce`. Abort
                // back to idle — a meeting requires the mic to come up AND
                // stay up. A later sustained mic starts a fresh window. The
                // timer firing therefore *proves* the mic never dropped, so
                // there is no instantaneous resolve check.
                cancelDebounce(for: parentID)
                appStates.removeValue(forKey: parentID)
                logger.debug(
                    "Start aborted for \(app.displayName) — mic dropped before sustained"
                )
            }

        case .active:
            if !mic {
                enterPendingStop(parentID: parentID, app: app)
            }

        case .pendingStop:
            if mic {
                // Mic returned before sustained silence elapsed — still in
                // the meeting. Cancel the stop and return to active.
                cancelDebounce(for: parentID)
                appStates[parentID]?.phase = .active
                logger.debug(
                    "Stop cancelled for \(app.displayName) — mic resumed"
                )
            }
            // If still no mic, the debounce timer handles the transition.
        }
    }

    // MARK: - Debounce scheduling

    /// Mic came up while idle. Enter `pendingStart` and schedule the
    /// sustained-mic timer. If the mic drops before it fires,
    /// `feedStateMachine` cancels this task and returns to idle, so the
    /// timer only ever fires when the mic stayed up the whole window.
    private func enterPendingStart(parentID: String, app: DetectedApp) {
        var newState = AppCallState(app: app)
        newState.phase = .pendingStart
        appStates[parentID] = newState

        let clock = clock
        let debounce = startDebounce
        debounceTasks[parentID] = Task { [weak self] in
            try? await clock.sleep(for: debounce)
            guard !Task.isCancelled else { return }
            self?.resolveStartDebounce(for: parentID)
        }
    }

    /// The sustained-mic timer fired without being cancelled — i.e. the mic
    /// stayed up for the whole `startDebounce` window — so promote to active
    /// and emit `.started`. No instantaneous flag check: the
    /// cancel-on-mic-drop path guarantees the mic never dropped.
    private func resolveStartDebounce(for parentID: String) {
        guard let state = appStates[parentID],
              case .pendingStart = state.phase
        else { return }

        debounceTasks.removeValue(forKey: parentID)
        appStates[parentID]?.phase = .active
        emit(.started(app: state.app))
        report(.meetingStarted(state.app))
    }

    private func enterPendingStop(parentID: String, app _: DetectedApp) {
        appStates[parentID]?.phase = .pendingStop

        let clock = clock
        let debounce = stopDebounce
        debounceTasks[parentID] = Task { [weak self] in
            try? await clock.sleep(for: debounce)
            guard !Task.isCancelled else { return }
            self?.resolveStopDebounce(for: parentID)
        }
    }

    private func resolveStopDebounce(for parentID: String) {
        guard let state = appStates[parentID],
              case .pendingStop = state.phase
        else { return }

        debounceTasks.removeValue(forKey: parentID)
        appStates.removeValue(forKey: parentID)
        emit(.stopped(app: state.app))
        report(.meetingStopped(state.app))
    }

    private func cancelDebounce(for parentID: String) {
        debounceTasks[parentID]?.cancel()
        debounceTasks.removeValue(forKey: parentID)
    }

    // MARK: - Event emission

    private func emit(_ event: DetectionEvent) {
        eventContinuation?.yield(event)
    }

    /// Logs a diagnostic at `.notice` (persisted without `log config`)
    /// and yields it to the `diagnostics()` consumer, if any.
    private func report(_ diagnostic: DetectionDiagnostic) {
        logger.notice("\(diagnostic.logDescription, privacy: .public)")
        diagnosticsContinuation?.yield(diagnostic)
    }
}

// MARK: - Non-self mic user tracking

extension MeetingDetector {
    /// Classifies the snapshot's mic users (see `MicUserClassification`)
    /// and acts on changes to the non-self set: the >=1 -> 0 transition
    /// starts the `micStopDebounce` timer, after which `.allMicUsersStopped`
    /// is emitted if the set is still empty; the 0 -> >=1 transition
    /// cancels a pending debounce, or emits `.micUsersResumed` if the stop
    /// event was already emitted.
    private func updateMicUserTracking(_ snapshot: [AudioProcess]) {
        let classification = MicUserClassification(
            snapshot: snapshot,
            selfBundlePrefix: selfBundlePrefix,
            catalog: catalog
        )
        let previous = nonSelfMicUsers
        nonSelfMicUsers = classification.nonSelf
        guard Set(previous) != Set(classification.nonSelf) else { return }

        report(.micUsersChanged(MicUsersChange(previous: previous, current: classification)))

        if classification.nonSelf.isEmpty {
            enterMicStopDebounce()
        } else if previous.isEmpty {
            handleMicUsersReturned()
        }
    }

    private func enterMicStopDebounce() {
        // Cancel any existing debounce (shouldn't normally exist, but
        // guards against double-fire).
        micStopDebounceTask?.cancel()

        let clock = clock
        let debounce = micStopDebounce
        micUsersDroppedAt = clock.elapsed()
        report(.micStopDebounceStarted(debounce: debounce))
        micStopDebounceTask = Task { [weak self] in
            try? await clock.sleep(for: debounce)
            guard !Task.isCancelled, let self else { return }
            // Confirm actively before emitting: a mic user that came back
            // without a notification cancels this task (absorbed dropout).
            let snapshot = await source.currentSnapshot()
            guard !Task.isCancelled else { return }
            processSnapshot(snapshot)
            guard !Task.isCancelled else { return }
            resolveMicStopDebounce()
        }
        startMicActiveChecks()
    }

    /// Reads the activity state every `micActiveCheckInterval` until mic
    /// users return (`handleMicUsersReturned` cancels this task) or
    /// `micStopDebounce + micStopConfirmWindow` has passed.
    private func startMicActiveChecks() {
        micActiveCheckTask?.cancel()

        let clock = clock
        let interval = micActiveCheckInterval
        let checks = Int((micStopDebounce + micStopConfirmWindow) / interval)
        micActiveCheckTask = Task { [weak self] in
            for _ in 0 ..< checks {
                try? await clock.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                let snapshot = await source.currentSnapshot()
                guard !Task.isCancelled else { return }
                processSnapshot(snapshot)
            }
        }
    }

    private func resolveMicStopDebounce() {
        micStopDebounceTask = nil
        // Self-verify: only emit if non-self mic users are still absent.
        // A snapshot arriving between timer-start and resolve may have
        // restored mic users (cancellation is the primary guard, but
        // this is the belt-and-suspenders check).
        guard nonSelfMicUsers.isEmpty else {
            logger.debug(
                "Mic-stop debounce resolved but non-self mic users reappeared -- suppressing"
            )
            return
        }
        awaitingMicUsersResume = true
        emit(.allMicUsersStopped)
        report(.allMicUsersStopped(gap: gapSinceMicUsersDropped()))
    }

    /// Non-self mic users came back after the set was empty. A first
    /// appearance (no prior drop) only gets the set-change diagnostic.
    private func handleMicUsersReturned() {
        let gap = gapSinceMicUsersDropped()
        micUsersDroppedAt = nil
        micActiveCheckTask?.cancel()
        micActiveCheckTask = nil

        if let pending = micStopDebounceTask {
            pending.cancel()
            micStopDebounceTask = nil
            report(.micStopDebounceCancelled(gap: gap))
        }
        if awaitingMicUsersResume {
            awaitingMicUsersResume = false
            emit(.micUsersResumed)
            report(.micUsersResumed(gap: gap))
        }
    }

    private func gapSinceMicUsersDropped() -> Duration {
        guard let droppedAt = micUsersDroppedAt else { return .zero }
        return clock.elapsed() - droppedAt
    }
}
