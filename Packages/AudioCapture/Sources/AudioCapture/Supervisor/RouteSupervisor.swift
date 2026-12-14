import Foundation
import os
import Synchronization

private let logger = Logger(subsystem: "net.scosman.biscotti.audiocapture", category: "Supervisor")

/// What the supervisor needs from a capture engine. `CaptureEngine` refines
/// it, so `any CaptureEngine` passes straight in.
protocol SupervisedEngine: Sendable {
    /// Reconnects the hardware without reopening the recording file.
    func reconnect(_ mode: ReconnectMode) async throws
    /// What the engine was last built against; nil while it has no hardware.
    var buildInfo: EngineBuildInfo? { get }
    var healthProbe: TrackHealthProbe { get }
}

/// While recording, decides whether and when each capture engine reconnects.
///
/// Every input (listeners, the 1 s tick, engine failures, Force Reconnect) is
/// a `poke` that only wakes it. Each check reads the current route, compares
/// it with what each engine was built for and how each engine's buffers are
/// flowing, and reconnects only what needs it: one engine at a time, system
/// first. A failed track is retried until `stop()`. One per recording.
actor RouteSupervisor {
    private enum Event {
        case poke(Poke, arrivedNanos: UInt64)
        case tick
        case debounceElapsed(Int)
        case retryDue
    }

    private struct TrackState {
        /// Bumped by structural pokes.
        var epoch = 0
        /// The epoch of the last successful attempt.
        var builtEpoch = 0
        var requestedMode: ReconnectMode = .followRoute
        var recovery: Recovery?
        /// Recording start, then each successful attempt's completion.
        var stallBaseNanos: UInt64 = 0
        /// When the last successful attempt returned.
        var lastAttemptReturnedNanos: UInt64?
        var lastDecision: ReconnectDecision?
    }

    private struct TrackStates {
        var mic = TrackState()
        var system = TrackState()

        subscript(track: Track) -> TrackState {
            get { track == .mic ? mic : system }
            set {
                switch track {
                case .mic: mic = newValue
                case .system: system = newValue
                }
            }
        }
    }

    /// Closed before `start()` and after `stop()`, so pokes then are dropped.
    private struct Intake {
        var open = false
        var unhandled = 0
    }

    private let mic: any SupervisedEngine
    private let system: any SupervisedEngine
    private let reader: any RouteSnapshotReader
    private let source: any AudioEventSource
    private let clock: any SupervisorClock
    private let timing: SupervisorTiming
    private let onStatus: @Sendable (PipelineStatus) -> Void

    private let events: AsyncStream<Event>
    private let continuation: AsyncStream<Event>.Continuation
    private let intake = Mutex(Intake())

    private var tracks = TrackStates()
    private var status = PipelineStatus()
    private var started = false
    private var stopping = false
    private var debounceGeneration = 0
    private var debouncePending = false
    private var retryingListeners = false
    private var loopTask: Task<Void, Never>?
    private var tickTimer: SupervisorTimer?
    private var debounceTimer: SupervisorTimer?
    private var retryTimer: SupervisorTimer?

    /// `onStatus` is called on every status change, on the supervisor's
    /// executor; it must not block.
    init(
        mic: any SupervisedEngine,
        system: any SupervisedEngine,
        dependencies: SupervisorDependencies,
        onStatus: @escaping @Sendable (PipelineStatus) -> Void
    ) {
        self.mic = mic
        self.system = system
        reader = dependencies.reader
        source = dependencies.source
        clock = dependencies.clock
        timing = dependencies.timing
        self.onStatus = onStatus
        let stream = AsyncStream<Event>.makeStream()
        events = stream.stream
        continuation = stream.continuation
    }

    deinit {
        continuation.finish()
    }

    // MARK: - Lifecycle

    /// Registers the listeners and starts the loop and the tick. Call once,
    /// after both engines are running.
    func start() {
        guard !started, !stopping else { return }
        started = true
        let now = clock.nowNanos()
        for track in Track.allCases {
            tracks[track].stallBaseNanos = now
        }
        intake.withLock { $0.open = true }
        source.start(poke: { [weak self] poke in self?.poke(poke) })

        let events = events
        loopTask = Task { [weak self] in
            for await event in events {
                guard let self else { return }
                await handle(event)
                markHandled()
            }
        }
        armTick()
        logger.notice("Supervisor started")
    }

    /// Ends supervision: drops further pokes, cancels every timer, cancels
    /// and waits for an attempt in progress (a cancelled attempt does not
    /// rebuild), removes the listeners and resets the status. Never waits
    /// for a debounce or a retry.
    func stop() async {
        guard !stopping else { return }
        stopping = true
        intake.withLock { $0.open = false }
        continuation.finish()
        for timer in [tickTimer, debounceTimer, retryTimer] {
            timer?.cancel()
        }
        tickTimer = nil
        debounceTimer = nil
        retryTimer = nil

        let loop = loopTask
        loopTask = nil
        loop?.cancel()
        await loop?.value
        intake.withLock { $0.unhandled = 0 }

        if started { source.stop() }
        let idle = PipelineStatus()
        if status != idle {
            status = idle
            onStatus(idle)
        }
        logger.notice("Supervisor stopped")
    }

    /// Asks for a check. Cheap and idempotent; ignored before `start()` and
    /// after `stop()`.
    nonisolated func poke(_ poke: Poke) {
        emit(.poke(poke, arrivedNanos: clock.nowNanos()))
    }

    /// Events accepted but not yet handled. Test hook: zero means the
    /// supervisor has caught up with every poke and timer so far.
    nonisolated var pendingEventCount: Int {
        intake.withLock { $0.unhandled }
    }

    private nonisolated func emit(_ event: Event) {
        let accepted = intake.withLock { gate -> Bool in
            guard gate.open else { return false }
            gate.unhandled += 1
            return true
        }
        guard accepted else { return }
        if case .terminated = continuation.yield(event) {
            markHandled()
        }
    }

    private nonisolated func markHandled() {
        intake.withLock { $0.unhandled = max(0, $0.unhandled - 1) }
    }

    // MARK: - Events

    private func handle(_ event: Event) async {
        guard !stopping else { return }
        switch event {
        case let .poke(poke, arrivedNanos):
            receive(poke, arrivedNanos: arrivedNanos)
        case .tick:
            armTick()
            if !debouncePending { await check() }
        case let .debounceElapsed(generation):
            guard generation == debounceGeneration else { return }
            debouncePending = false
            await check()
        case .retryDue:
            if !debouncePending { await check() }
        }
    }

    private func receive(_ poke: Poke, arrivedNanos: UInt64) {
        let structural = Track.allCases.filter { poke.structural.contains($0) }.map { "\($0)" }
        logger.notice(
            "Poke: \(poke.reason, privacy: .public) structural=[\(structural.joined(separator: ","), privacy: .public)] mode=\("\(poke.mode)", privacy: .public)"
        )
        for track in poke.structural {
            if coveredByAttempt(track, mode: poke.mode, arrivedNanos: arrivedNanos) {
                logger.notice("Poke for \("\(track)", privacy: .public) arrived during its reconnect; the route is compared at the next check")
                continue
            }
            tracks[track].epoch += 1
            tracks[track].requestedMode = max(tracks[track].requestedMode, poke.mode)
        }
        if poke.reregistersListeners {
            source.reregister()
        }
        // A poke cuts a retry wait short.
        for track in Track.allCases where tracks[track].recovery != nil {
            tracks[track].recovery?.nextAttemptNanos = 0
        }
        // Each poke restarts the wait, so a flap collapses into one check.
        debouncePending = true
        debounceGeneration += 1
        let generation = debounceGeneration
        debounceTimer?.cancel()
        debounceTimer = clock.schedule(after: timing.debounce) { [weak self] in
            self?.emit(.debounceElapsed(generation))
        }
    }

    /// A route-following poke that arrived while this track's reconnect was in
    /// progress (it waits behind that reconnect in the queue) is served by it,
    /// as long as the engine then runs on the current default device, which
    /// the next check compares (rule 3). Without this, each change in a flap
    /// spaced wider than the debounce (AirPods removal: +0, +0.88, +1.95 s)
    /// would queue another reconnect behind the mic's voice-processing wait.
    /// The component design bumps the epoch for every structural poke; this is
    /// the one exception. Rebuild pokes (coreaudiod restart, Force Reconnect)
    /// always bump it.
    private func coveredByAttempt(_ track: Track, mode: ReconnectMode, arrivedNanos: UInt64) -> Bool {
        guard mode == .followRoute, let returned = tracks[track].lastAttemptReturnedNanos else { return false }
        return arrivedNanos <= returned
    }

    private func armTick() {
        tickTimer?.cancel()
        guard !stopping else { return }
        tickTimer = clock.schedule(after: timing.tick) { [weak self] in
            self?.emit(.tick)
        }
    }

    /// Wakes the loop when the earliest retry wait ends. A retry that fell
    /// due while this check ran (the other track's attempt outlasted the
    /// wait) wakes it at once rather than at the next tick.
    private func scheduleRetryWake() {
        retryTimer?.cancel()
        retryTimer = nil
        guard !stopping else { return }
        let now = clock.nowNanos()
        let due = Track.allCases.compactMap { track -> UInt64? in
            guard let recovery = tracks[track].recovery, recovery.awaitingAudioSinceNanos == nil else { return nil }
            return recovery.nextAttemptNanos
        }.min()
        guard let due else { return }
        retryTimer = clock.schedule(after: .nanoseconds(due > now ? due - now : 0)) { [weak self] in
            self?.emit(.retryDue)
        }
    }

    private func engine(for track: Track) -> any SupervisedEngine {
        track == .mic ? mic : system
    }
}

// MARK: - Check

extension RouteSupervisor {
    /// Decides for each engine and reconnects what needs it, system first
    /// (its reconnect is fast; the mic's may wait for voice processing).
    private func check() async {
        let snapshot = reader.read(tap: system.buildInfo?.tap)
        for track in [Track.system, .mic] {
            guard !stopping else { return }
            await check(track, snapshot: snapshot)
        }
        guard !stopping else { return }
        if source.hasMissingListeners {
            // Logged once per outage: this retries at every check.
            if !retryingListeners {
                retryingListeners = true
                logger.notice("Retrying listener registration at each check until it succeeds")
            }
            source.reregister()
        } else {
            retryingListeners = false
        }
        publishStatus()
        scheduleRetryWake()
    }

    /// `snapshot` is read once per check, before the system reconnect; the mic
    /// decision only uses the default input from it.
    private func check(_ track: Track, snapshot: RouteSnapshot) async {
        let captureEngine = engine(for: track)
        let health = captureEngine.healthProbe.reading()
        let now = clock.nowNanos()
        if let recovery = tracks[track].recovery {
            if Self.audioResumed(recovery, health: health) {
                // Still decide below: a structural poke may have arrived while
                // this track was waiting for audio.
                recovered(track, now: now)
            } else {
                await continueRecovery(track, recovery: recovery, now: now)
                return
            }
        }

        let built = captureEngine.buildInfo
        let state = tracks[track]
        let decision = ReconnectPolicy.decide(DecisionInput(
            track: track,
            snapshot: snapshot,
            built: built,
            epochStale: state.epoch != state.builtEpoch,
            requestedMode: state.requestedMode,
            health: health,
            stallBaseNanos: state.stallBaseNanos,
            nowNanos: now,
            timing: timing
        ))
        logDecision(track, decision, built: built, snapshot: snapshot)
        if case let .reconnect(mode, reason) = decision {
            await attempt(track, mode: mode, reason: reason.description)
        }
    }

    /// Moves on a recovering track that has no new audio:
    /// - waiting for audio after an attempt returned: an engine that has
    ///   released its hardware meanwhile counts as a failed attempt and is
    ///   rebuilt at once; a structural poke that
    ///   arrived meanwhile reconnects at once with the mode it asked for (a
    ///   default-device change stays `.followRoute`, #129); otherwise the
    ///   attempt fails once `stall` passes without audio, scheduling a retry;
    /// - waiting to retry: retries (`.rebuild`) when the wait is over.
    private func continueRecovery(_ track: Track, recovery: Recovery, now: UInt64) async {
        guard let since = recovery.awaitingAudioSinceNanos else {
            if now >= recovery.nextAttemptNanos {
                await attempt(track, mode: .rebuild, reason: "retry \(recovery.attempts + 1)")
            }
            return
        }
        if engine(for: track).buildInfo == nil {
            // The attempt delivered no audio, so it failed (functional spec
            // §4.4). Counting it keeps `attempts` and `no…Audio` right when
            // the mic keeps losing its hardware after each reconnect.
            fail(track, why: "hardware released while waiting for audio", now: now, retryingNow: true)
            let failures = tracks[track].recovery?.attempts ?? 0
            await attempt(track, mode: .rebuild, reason: "retry \(failures + 1)")
        } else if tracks[track].epoch != tracks[track].builtEpoch {
            await attempt(track, mode: tracks[track].requestedMode, reason: "structural poke while waiting for audio")
        } else if now > since, now - since > timing.stall.wholeNanoseconds {
            fail(track, why: "no audio within \(formatSeconds(timing.stall.wholeNanoseconds))s of reconnecting", now: now)
        }
    }

    private func attempt(_ track: Track, mode: ReconnectMode, reason: String) async {
        let startedAt = clock.nowNanos()
        if tracks[track].recovery == nil {
            let gap = ReconnectPolicy.nanosWithoutBuffers(
                health: engine(for: track).healthProbe.reading(),
                stallBaseNanos: tracks[track].stallBaseNanos,
                nowNanos: startedAt
            ) ?? 0
            tracks[track].recovery = Recovery(
                sinceNanos: startedAt,
                startedWithoutAudio: gap > timing.stall.wholeNanoseconds
            )
        }
        let number = (tracks[track].recovery?.attempts ?? 0) + 1
        publishStatus()
        logger.notice(
            "Reconnect \("\(track)", privacy: .public) start: mode=\("\(mode)", privacy: .public) reason=\(reason, privacy: .public) attempt=\(number, privacy: .public)"
        )

        do {
            try await engine(for: track).reconnect(mode)
            guard !stopping else { return }
            let now = clock.nowNanos()
            // Pokes are handled on this same loop, after this check, so the
            // epoch cannot have moved during the attempt.
            tracks[track].builtEpoch = tracks[track].epoch
            tracks[track].requestedMode = .followRoute
            tracks[track].stallBaseNanos = now
            tracks[track].lastAttemptReturnedNanos = now
            tracks[track].recovery?.awaitingAudioSinceNanos = now
            tracks[track].recovery?.lastReturnedNanos = now
            tracks[track].lastDecision = nil
            logger.notice(
                "Reconnect \("\(track)", privacy: .public) returned in \(formatSeconds(now - startedAt), privacy: .public)s; waiting for audio"
            )
        } catch {
            guard !stopping else { return }
            // A graph from an attempt that threw is not trusted to be the one
            // delivering audio.
            tracks[track].recovery?.lastReturnedNanos = nil
            fail(track, why: error.localizedDescription, now: clock.nowNanos())
        }
        recoverIfAudioResumed(Track.allCases.filter { $0 != track })
        publishStatus()
    }

    /// Whether audio has arrived since the latest attempt returned: the rule
    /// that ends a recovery. Also audio that resumes while waiting to retry
    /// after a no-audio failure.
    private static func audioResumed(_ recovery: Recovery, health: TrackHealthReading) -> Bool {
        guard let since = recovery.awaitingAudioSinceNanos ?? recovery.lastReturnedNanos else { return false }
        return (health.lastBufferHostNanos ?? 0) > since
    }

    /// Ends the recovery of each of `tracks` whose audio has resumed. An
    /// attempt can block the loop for seconds (a mic rebuild after a device
    /// change took 7.7 s on hardware), and the other track's recovery is
    /// otherwise ended only at the next check: the status published when the
    /// attempt returns would then count its age and show `no…Audio` for a
    /// track whose audio came back long before. The decision for the track
    /// still runs at the next check.
    private func recoverIfAudioResumed(_ tracks: [Track]) {
        let now = clock.nowNanos()
        for track in tracks {
            guard let recovery = self.tracks[track].recovery,
                  Self.audioResumed(recovery, health: engine(for: track).healthProbe.reading())
            else { continue }
            recovered(track, now: now)
        }
    }

    /// Counts a failed attempt and schedules the next one. `retryingNow` is
    /// for a caller that retries straight away: the retry is due at once and
    /// the log says so, instead of naming a wait that will not happen.
    private func fail(_ track: Track, why: String, now: UInt64, retryingNow: Bool = false) {
        guard var recovery = tracks[track].recovery else { return }
        recovery.attempts += 1
        recovery.hadFailedAttempt = true
        recovery.awaitingAudioSinceNanos = nil
        let delay = retryingNow ? 0 : timing.retryDelay(afterFailures: recovery.attempts).wholeNanoseconds
        recovery.nextAttemptNanos = now + delay
        tracks[track].recovery = recovery
        let failures = recovery.attempts
        let next = retryingNow ? "retrying now" : "next in \(formatSeconds(delay))s"
        logger.error(
            "Reconnect \("\(track)", privacy: .public) failed (attempt \(failures, privacy: .public)): \(why, privacy: .public); \(next, privacy: .public)"
        )
    }

    private func recovered(_ track: Track, now: UInt64) {
        guard let recovery = tracks[track].recovery else { return }
        tracks[track].recovery = nil
        let elapsed = now >= recovery.sinceNanos ? now - recovery.sinceNanos : 0
        logger.notice(
            "Reconnect \("\(track)", privacy: .public) recovered after \(formatSeconds(elapsed), privacy: .public)s, \(recovery.attempts + 1, privacy: .public) attempt(s)"
        )
    }

    // MARK: - Status and logs

    private func publishStatus() {
        guard !stopping else { return }
        let newStatus = StatusPolicy.compute(
            mic: statusInput(.mic),
            system: statusInput(.system),
            nowNanos: clock.nowNanos(),
            timing: timing
        )
        guard newStatus != status else { return }
        let raised = newStatus.warnings.subtracting(status.warnings).names.joined(separator: ",")
        let cleared = status.warnings.subtracting(newStatus.warnings).names.joined(separator: ",")
        status = newStatus
        logger.notice(
            "Status: \("\(newStatus.state)", privacy: .public) warnings=[\(newStatus.warnings.names.joined(separator: ","), privacy: .public)] raised=[\(raised, privacy: .public)] cleared=[\(cleared, privacy: .public)]"
        )
        onStatus(newStatus)
    }

    private func statusInput(_ track: Track) -> TrackStatusInput {
        TrackStatusInput(
            recovery: tracks[track].recovery,
            health: engine(for: track).healthProbe.reading(),
            stallBaseNanos: tracks[track].stallBaseNanos
        )
    }

    /// Logs a decision when it differs from the last one logged for the track.
    private func logDecision(_ track: Track, _ decision: ReconnectDecision, built: EngineBuildInfo?, snapshot: RouteSnapshot) {
        guard decision != tracks[track].lastDecision else { return }
        tracks[track].lastDecision = decision
        guard case let .reconnect(mode, reason) = decision else {
            logger.notice("Check \("\(track)", privacy: .public): keep")
            return
        }
        let current = track == .mic ? snapshot.input : snapshot.output
        var details = "built=\(built.map { "\($0.device)" } ?? "none") current=\(current.map { "\($0)" } ?? "unreadable")"
        if track == .system {
            details += " builtTap=\(built?.tapFormat.map { "\($0)" } ?? "none") currentTap=\(snapshot.tapFormat.map { "\($0)" } ?? "unreadable")"
        }
        let fields = details
        logger.notice(
            "Check \("\(track)", privacy: .public): reconnect (\(reason.description, privacy: .public)) mode=\("\(mode)", privacy: .public) \(fields, privacy: .public)"
        )
    }
}

private func formatSeconds(_ nanos: UInt64) -> String {
    String(format: "%.2f", Double(nanos) / 1e9)
}
