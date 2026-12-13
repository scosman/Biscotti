import AVFoundation
import Foundation
import os
import QuartzCore
import Synchronization

private let logger = Logger(subsystem: "net.scosman.biscotti.audiocapture", category: "AudioRecorder")

/// Two-stream audio recorder composing a system-audio engine and a mic engine.
///
/// Track alignment: the mic engine fires once with its first-buffer
/// host-clock anchor (the recording's t=0). The system engine starts only
/// after this anchor is known and prepends leading silence equal to the gap
/// between its own first frame and the mic anchor. Both clocks are the same
/// mach host clock, so the gap is precise. A timeout (~3 s) prevents a
/// hung mic from blocking start indefinitely. Startup retries once, then fails
/// if the mic still delivers no audio; an empty track is never a successful start.
///
/// Each stream writes ADTS AAC directly during capture via `ExtAudioFile` —
/// no post-recording encode step. While recording, a `RouteSupervisor`
/// decides when each engine reconnects (without tearing down the session)
/// and reports the pipeline's state and warnings through `CaptureState`.
public actor AudioRecorder {
    // MARK: - Dependencies (injected via seams)

    private let systemEngine: any CaptureEngine
    private let micEngine: any CaptureEngine
    private let supervisorDependencies: SupervisorDependencies
    private let permissionChecker: any SystemPermissionChecker
    private let micPermissionChecker: any MicPermissionChecker
    private let encoder: EncoderSettings

    // MARK: - Session state

    private var paths: CapturePaths?
    private var _startTimestamp: Double = 0

    /// Single-use lifecycle: `idle → recording → finished`. A recorder
    /// records exactly once — after `stop()` it is `finished` and `start()`
    /// throws `CaptureError.recorderConsumed`. Reuse across recordings is
    /// unsupported (the capture engines were validated single-use and hoist
    /// per-session state), so it is rejected here rather than left as a
    /// latent real-time-thread teardown hazard. A *failed* start does not
    /// consume the recorder: it stays `idle` and may be retried.
    private enum Lifecycle {
        case idle
        case recording
        case finished
    }

    private var lifecycle: Lifecycle = .idle
    private var isRecording: Bool {
        lifecycle == .recording
    }

    private var stateTimer: Task<Void, Never>?
    /// One per recording: created at the end of `start()`, ended in `stop()`.
    private var supervisor: RouteSupervisor?
    /// The supervisor's latest status, written on its executor.
    private let statusBox = StatusBox()
    private var stateContinuations: [UUID: AsyncStream<CaptureState>.Continuation] = [:]

    /// Timeout for waiting on the mic engine's first buffer before
    /// proceeding to start the system engine (seconds). Prevents a
    /// VPIO DSP fault from hanging start() indefinitely.
    static let micFirstBufferTimeout: Duration = .seconds(3)

    private static let micStartMaxAttempts = 2

    /// Maximum number of retry attempts for system engine start failures.
    /// The system engine (Core Audio process tap) can fail intermittently
    /// when the audio HAL is mid-reconfiguration (e.g. VPIO just reclocked
    /// the output device). A short retry with a settle delay resolves most
    /// transient failures.
    ///
    /// 2 retries (3 total attempts) balances resilience against start-time
    /// latency (~500ms worst case). The HAL device-graph reconfiguration on
    /// Apple Silicon typically settles within 100-300ms.
    static let systemStartMaxRetries = 2

    /// Delay between system engine start retries. 250ms matches the observed
    /// HAL settle time on Apple Silicon after VPIO reclocks the output device.
    static let systemStartRetryDelay: Duration = .milliseconds(250)

    // MARK: - Init

    /// Creates a recorder with injected capture engines and seams. Internal:
    /// production uses `AudioRecorder.live(encoder:)`, which wires the real
    /// Core Audio / AVAudioEngine implementations; tests inject fakes.
    init(
        systemEngine: some CaptureEngine,
        micEngine: some CaptureEngine,
        permissionChecker: some SystemPermissionChecker,
        micPermissionChecker: some MicPermissionChecker,
        supervisor: SupervisorDependencies,
        encoder: EncoderSettings = .voice
    ) {
        self.systemEngine = systemEngine
        self.micEngine = micEngine
        supervisorDependencies = supervisor
        self.permissionChecker = permissionChecker
        self.micPermissionChecker = micPermissionChecker
        self.encoder = encoder
    }

    // MARK: - Start / Stop

    /// Starts both capture streams against caller-provided paths.
    ///
    /// Checks mic permission before starting engines. Throws
    /// `CaptureError.micPermissionDenied` if the mic is denied or restricted.
    ///
    /// The mic engine starts first so its output-device reclock completes
    /// before the system engine queries the device rate. The system engine
    /// is gated on the mic's first delivered buffer (with a timeout) so:
    ///   1. The mic input IO is confirmed live before the system aggregate
    ///      is created (avoids starving the mic cold-start).
    ///   2. The mic's first-sample host-clock anchor is known, enabling
    ///      precise two-track alignment via leading silence.
    ///
    /// If the system engine fails after the mic started, the mic engine is
    /// stopped before re-throwing.
    public func start(paths: CapturePaths) async throws {
        switch lifecycle {
        case .recording:
            return // already recording — idempotent no-op
        case .finished:
            throw CaptureError.recorderConsumed // single-use: spent
        case .idle:
            break
        }

        // Mic permission preflight.
        let micStatus = micPermissionChecker.authorizationStatus()
        switch micStatus {
        case .authorized:
            break
        case .notDetermined:
            let granted = await micPermissionChecker.requestAccess()
            guard granted else {
                throw CaptureError.micPermissionDenied
            }
        default:
            throw CaptureError.micPermissionDenied
        }

        (lastSystemWriteError, lastMicWriteError) = (nil, nil)

        // Start mic first: VPIO reclocks the output device to the input
        // sample rate. The system tap must query the device after this
        // completes so its ExtAudioFile client format matches the final rate.
        //
        // Wire the first-buffer callback BEFORE start so it's ready when
        // the real-time tap delivers the first buffer (which can happen
        // during or immediately after engine start). For fakes, the
        // callback fires synchronously inside start().
        let micAnchor = try await startMicAndWaitForAnchor(path: paths.micAAC)

        // Forward the mic anchor to the system engine for alignment.
        systemEngine.setMicAnchor(micAnchor)

        // Start system audio with retry. The system engine (Core Audio process
        // tap + aggregate device) can fail intermittently when the HAL is
        // mid-reconfiguration (e.g. VPIO just reclocked the output device).
        // A short retry with a settle delay resolves most transient failures.
        // On exhausted retries, tear down the mic engine.
        do {
            try await startSystemEngineWithRetry(path: paths.systemAAC)
        } catch {
            await micEngine.stop()
            throw error
        }

        // Both started -- stamp the shared reference time.
        let timestamp = CACurrentMediaTime()
        _startTimestamp = timestamp
        self.paths = paths
        lifecycle = .recording

        logger.info("Capture started, timestamp=\(timestamp)")
        emitState()
        startStateTimer()
        await startSupervisor()
    }

    /// Requires a delivered buffer, not just a successful engine.start().
    /// A stalled startup is fully stopped and retried once. Only unconfirmed
    /// startup audio can be replaced: the session is not recording yet.
    private func startMicAndWaitForAnchor(path: URL) async throws -> Double {
        for attempt in 1 ... Self.micStartMaxAttempts {
            do {
                try Task.checkCancellation()
                let anchor = try await startMicAttempt(path: path)
                try Task.checkCancellation()
                if let anchor { return anchor }
            } catch {
                await micEngine.stop()
                throw error
            }

            logger.warning("Mic first-buffer timeout: attempt \(attempt, privacy: .public)/\(Self.micStartMaxAttempts, privacy: .public)")
            await micEngine.stop()
        }
        logger.error("All mic startup attempts exhausted (\(Self.micStartMaxAttempts, privacy: .public)/\(Self.micStartMaxAttempts, privacy: .public))")
        throw CaptureError.micEngineFailed("Microphone did not deliver audio. Check the macOS sound input device and try again.")
    }

    /// Binds one startup attempt to its own anchor stream and releases that
    /// registration on success, timeout, cancellation or engine failure.
    private func startMicAttempt(path: URL) async throws -> Double? {
        // Create a one-shot async stream: the callback yields the anchor,
        // and we read it (with timeout) after start returns.
        let stream = AsyncStream<Double>.makeStream()
        defer {
            micEngine.setOnFirstBuffer(nil)
            stream.continuation.finish()
        }

        micEngine.setOnFirstBuffer { anchor in
            stream.continuation.yield(anchor)
            stream.continuation.finish()
        }

        try await micEngine.start(writingTo: path)

        // Wait for the first buffer or timeout. On real hardware the
        // first buffer arrives from the real-time audio thread after
        // start returns; for fakes it fires during start() and the
        // stream already has a value.
        return await waitForFirstValue(
            from: stream.stream, timeout: Self.micFirstBufferTimeout
        )
    }

    /// Returns the first value from the stream, or nil if the timeout
    /// expires before any value arrives.
    private func waitForFirstValue(
        from stream: AsyncStream<Double>, timeout: Duration
    ) async -> Double? {
        await withTaskGroup(of: Double?.self) { group in
            group.addTask {
                var iterator = stream.makeAsyncIterator()
                return await iterator.next()
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }

            // First buffer, timeout, or cancellation wins. A zero-valued anchor
            // is valid; only nil means no buffer was delivered.
            let anchor = await group.next() ?? nil
            group.cancelAll()
            return anchor
        }
    }

    /// Starts the system engine with retry on transient failures.
    ///
    /// The system engine (Core Audio process tap + aggregate device) can fail
    /// intermittently when the audio HAL is mid-reconfiguration -- typically
    /// right after VPIO reclocked the output device. A short settle delay
    /// between attempts resolves most transient failures.
    private func startSystemEngineWithRetry(path: URL) async throws {
        var lastError: (any Error)?
        for attempt in 0 ... Self.systemStartMaxRetries {
            if attempt > 0 {
                logger.info(
                    "Retrying system engine start (attempt \(attempt + 1, privacy: .public)/\(Self.systemStartMaxRetries + 1, privacy: .public))"
                )
                try await Task.sleep(for: Self.systemStartRetryDelay)
            }
            do {
                try await systemEngine.start(writingTo: path)
                if attempt > 0 {
                    logger.info("System engine start succeeded on retry \(attempt, privacy: .public)")
                }
                return
            } catch {
                lastError = error
                logger.warning(
                    "System engine start failed (attempt \(attempt + 1, privacy: .public)): \(error.localizedDescription, privacy: .public)"
                )
            }
        }
        // The loop always runs at least once, so lastError is always set here.
        guard let error = lastError else {
            preconditionFailure("startSystemEngineWithRetry: loop completed without setting lastError")
        }
        logger.error(
            "System engine start failed after \(Self.systemStartMaxRetries + 1, privacy: .public) attempts"
        )
        throw error
    }

    /// Stops capture. Idempotent — safe to call when not recording.
    ///
    /// After stopping, checks both engines for write errors and logs them.
    /// The errors are available via `lastSystemWriteError` and
    /// `lastMicWriteError`.
    public func stop() async {
        guard lifecycle == .recording else { return }

        lifecycle = .finished
        await stopSupervisor()
        stateTimer?.cancel()
        stateTimer = nil

        await systemEngine.stop()
        await micEngine.stop()

        // Surface any write errors that occurred during recording.
        if let writeErr = systemEngine.writeError {
            logger.error("System audio write error during recording (OSStatus \(writeErr, privacy: .public))")
            lastSystemWriteError = writeErr
        }
        if let writeErr = micEngine.writeError {
            logger.error("Mic audio write error during recording (OSStatus \(writeErr, privacy: .public))")
            lastMicWriteError = writeErr
        }

        logger.info("Capture stopped")
        emitState()
        finishAllContinuations()
    }

    /// Non-nil if the system engine's ExtAudioFile write failed during the
    /// last recording session. Reset on the next `start()`.
    public private(set) var lastSystemWriteError: OSStatus?

    /// Non-nil if the mic engine's ExtAudioFile write failed during the
    /// last recording session. Reset on the next `start()`.
    public private(set) var lastMicWriteError: OSStatus?

    // MARK: - State stream

    /// Returns an `AsyncStream` of periodic `CaptureState` snapshots.
    ///
    /// Multiple consumers can call this; each gets its own stream.
    /// The stream finishes when the recorder stops.
    public func stateStream() -> AsyncStream<CaptureState> {
        let id = UUID()
        return AsyncStream { continuation in
            self.stateContinuations[id] = continuation
            continuation.onTermination = { @Sendable [weak self] _ in
                // Use a detached task to avoid holding caller's isolation
                Task { [weak self] in
                    await self?.removeContinuation(id: id)
                }
            }
            // Emit current state immediately
            continuation.yield(self.currentState)
        }
    }

    // MARK: - Internal helpers

    private var currentState: CaptureState {
        let elapsed: TimeInterval = if isRecording, _startTimestamp > 0 {
            CACurrentMediaTime() - _startTimestamp
        } else {
            0
        }
        let status = isRecording ? statusBox.status : PipelineStatus()
        return CaptureState(
            isRecording: isRecording,
            elapsed: elapsed,
            micLevel: 0, // RMS unwired per phase 9
            systemLevel: 0, // RMS unwired per phase 9
            startTimestamp: _startTimestamp,
            state: status.state,
            warnings: status.warnings
        )
    }

    private func emitState() {
        let state = currentState
        for (_, continuation) in stateContinuations {
            continuation.yield(state)
        }
    }

    private func finishAllContinuations() {
        for (_, continuation) in stateContinuations {
            continuation.finish()
        }
        stateContinuations.removeAll()
    }

    private func removeContinuation(id: UUID) {
        stateContinuations.removeValue(forKey: id)
    }

    private func startStateTimer() {
        stateTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { break }
                await self?.emitState()
            }
        }
    }
}

// MARK: - Permissions, permission inference & tone probe

public extension AudioRecorder {
    /// Surfaces both TCC permission prompts (microphone + system audio) **without**
    /// running the recording pipeline.
    ///
    /// The microphone prompt comes from the real authorization API. System-audio
    /// capture has **no** permission API — the prompt only appears when a Core Audio
    /// process tap is created — so it's surfaced by briefly starting and stopping the
    /// *system* engine alone. The microphone `AVAudioEngine`/AAC encoder is never
    /// touched here, so this can't fail for capture-pipeline reasons.
    ///
    /// - Parameter systemProbePath: scratch file the system engine writes during the
    ///   brief probe (safe to discard; a real recording overwrites the real paths).
    /// - Returns: whether microphone access is authorized.
    @discardableResult
    func requestPermissions(systemProbePath: URL) async -> Bool {
        // Microphone: real authorization API → dialog only when not yet determined.
        let micGranted: Bool = switch micPermissionChecker.authorizationStatus() {
        case .authorized:
            true
        case .notDetermined:
            await micPermissionChecker.requestAccess()
        default:
            false
        }

        // System audio: no API — creating the process tap triggers the prompt.
        // Start + stop ONLY the system engine; never the mic engine.
        do {
            try await systemEngine.start(writingTo: systemProbePath)
            await systemEngine.stop()
        } catch {
            logger.error("System-audio permission probe failed: \(error.localizedDescription, privacy: .public)")
        }

        return micGranted
    }

    /// Returns `true` if the system audio buffers in the first ~2 s were
    /// all-zero, indicating a probable missing screen-recording permission.
    ///
    /// The library reports; it does not own TCC prompts.
    func probableSystemAudioDenied() async -> Bool {
        await permissionChecker.probableDenied()
    }

    /// Returns `true` if any non-zero system audio sample has been observed.
    ///
    /// Used by the tone-probe to detect permission approval as early as
    /// possible (no 2 s wait). Wraps the checker's instantaneous flag.
    func observedSystemAudio() -> Bool {
        permissionChecker.observedNonZero
    }

    /// Default timeout for the system audio tone probe.
    static let defaultProbeTimeout: Duration = .seconds(5)

    /// Poll interval for checking observedSystemAudio during a tone probe.
    internal static let probePollInterval: Duration = .milliseconds(50)

    /// Starts a fresh system tap + plays the probe tone; returns `true` as
    /// soon as non-zero system audio is observed, `false` after `timeout`.
    /// Always tears down the tap and tone before returning.
    ///
    /// Each call creates a fresh tap so a Retry after a first-time grant
    /// works (a pre-grant tap may stay silent). Never throws across this
    /// boundary -- probe failures return `false` and are logged `.public`.
    func probeSystemAudioWithTone(
        timeout: Duration = defaultProbeTimeout
    ) async -> Bool {
        // Reset the checker so prior session data doesn't cause a false positive.
        permissionChecker.reset()

        // The system engine requires a write path; the probe discards this file.
        let probePath = FileManager.default.temporaryDirectory
            .appendingPathComponent("biscotti_probe_\(UUID().uuidString).aac")
        let tonePlayer = ProbeTonePlayer()

        // Start the system engine (creates a fresh tap -> TCC prompt on first use).
        do {
            try await systemEngine.start(writingTo: probePath)
        } catch {
            logger.error(
                "Probe: system engine start failed: \(error.localizedDescription, privacy: .public)"
            )
            try? FileManager.default.removeItem(at: probePath)
            return false
        }

        // Start the probe tone.
        do {
            try tonePlayer.start()
        } catch {
            logger.error(
                "Probe: tone player start failed: \(error.localizedDescription, privacy: .public)"
            )
            await systemEngine.stop()
            try? FileManager.default.removeItem(at: probePath)
            return false
        }

        // Poll for non-zero audio or timeout.
        let observed = await pollForObservedAudio(timeout: timeout)

        // ALWAYS tear down: tone first (so the last tap buffers are silence),
        // then engine.
        tonePlayer.stop()
        await systemEngine.stop()
        try? FileManager.default.removeItem(at: probePath)

        logger.info(
            "Probe complete: observed=\(observed, privacy: .public)"
        )
        return observed
    }

    /// Polls `observedSystemAudio()` at short intervals until `true` or timeout.
    private func pollForObservedAudio(timeout: Duration) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if observedSystemAudio() {
                return true
            }
            do {
                try await Task.sleep(for: Self.probePollInterval)
            } catch {
                return false // Task cancelled
            }
        }
        return observedSystemAudio() // One final check
    }
}

// MARK: - Route supervision

extension AudioRecorder {
    /// Asks for both tracks to be rebuilt, as if both engines were out of
    /// date (the Manual Test App's Force Reconnect). No-op unless recording.
    public func forceReconnect(reason: String) {
        guard isRecording else { return }
        supervisor?.poke(Poke(reason: reason, structural: [.mic, .system], mode: .rebuild))
    }

    /// Supervisor events accepted but not yet handled; 0 when not recording.
    /// Test hook: lets a test wait until the supervisor has caught up.
    var pendingSupervisorEvents: Int {
        supervisor?.pendingEventCount ?? 0
    }

    /// Creates this recording's supervisor, routes each engine's own
    /// recovery failures to it as plain pokes, and starts it.
    private func startSupervisor() async {
        let box = statusBox
        box.status = PipelineStatus()
        let created = RouteSupervisor(
            mic: micEngine,
            system: systemEngine,
            dependencies: supervisorDependencies,
            onStatus: { [weak self] status in
                box.status = status
                Task { [weak self] in await self?.emitState() }
            }
        )
        supervisor = created
        for engine in [micEngine, systemEngine] {
            engine.setOnNeedsReconnect { [weak created] reason in
                created?.poke(Poke(reason: reason))
            }
        }
        await created.start()
    }

    /// Ends supervision before the engines stop: drops further pokes, cancels
    /// and waits for a reconnect in progress (otherwise it could build a tap
    /// after `stop()` closed the system file, and nothing would tear that tap
    /// down), and removes the listeners.
    private func stopSupervisor() async {
        let running = supervisor
        supervisor = nil
        await running?.stop()
        for engine in [micEngine, systemEngine] {
            engine.setOnNeedsReconnect(nil)
        }
        statusBox.status = PipelineStatus()
    }
}

/// The supervisor's latest status, shared with its status callback.
private final class StatusBox: Sendable {
    private let value = Mutex(PipelineStatus())

    var status: PipelineStatus {
        get { value.withLock { $0 } }
        set { value.withLock { $0 = newValue } }
    }
}

// MARK: - Live factory

public extension AudioRecorder {
    /// Creates a recorder wired to real Core Audio / AVAudioEngine backends.
    ///
    /// Use this for production; tests use the internal `init` with fakes.
    static func live(encoder: EncoderSettings = .voice) -> AudioRecorder {
        let permissionChecker = LiveSystemPermissionChecker()
        return AudioRecorder(
            systemEngine: LiveSystemCaptureEngine(permissionChecker: permissionChecker, encoder: encoder),
            micEngine: LiveMicCaptureEngine(encoder: encoder),
            permissionChecker: permissionChecker,
            micPermissionChecker: LiveMicPermissionChecker(),
            supervisor: .live(),
            encoder: encoder
        )
    }
}
