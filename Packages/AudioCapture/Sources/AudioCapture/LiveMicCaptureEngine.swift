import AudioToolbox
@preconcurrency import AVFoundation
import CoreAudio
import Foundation
import os
import Synchronization

private let logger = Logger(subsystem: "net.scosman.biscotti.audiocapture", category: "LiveMicCapture")

/// Live microphone capture via **VoiceProcessingIO** (`AVAudioEngine`
/// with `inputNode.setVoiceProcessingEnabled(true)`).
///
/// VPIO is the only route to loud, normalised, noise-suppressed mono.
/// Thin hardware adapter -- orchestration lives in `AudioRecorder` and
/// `RouteSupervisor`.
///
/// When its hardware fails (a rebuild throws, or its own configuration-change
/// recovery fails) it releases the hardware but keeps the recording file open
/// and `capturingFlag` set, so a later `reconnect(_:)` records into the same
/// file. Only `stop()` closes it.
final class LiveMicCaptureEngine: CaptureEngine, @unchecked Sendable { // swiftlint:disable:this type_body_length
    /// Builds and starts a capture graph on engineQueue. See `init`.
    typealias GraphBuilder = @Sendable (LiveMicCaptureEngine) throws -> Void

    private let encoder: EncoderSettings
    private let buildGraph: GraphBuilder
    private let settleTimeout: Duration

    /// Owned by engineQueue; each start gets a separate file and callback lifetime.
    private var session: MicCaptureSession?

    /// Atomic capturing flag -- safe from async contexts.
    private let capturingFlag = Atomic<Bool>(false)

    /// `.userInitiated` matches the QoS of the `AudioRecorder` and
    /// `RouteSupervisor` tasks that `await` start()/stop()/reconnect(_:): without an explicit QoS the queue runs
    /// at Default, so a user-initiated task awaiting it is a priority inversion
    /// (the runtime flags "User-initiated … waiting on a … Default QoS thread").
    private let engineQueue = DispatchQueue(
        label: "net.scosman.biscotti.mic.engine", qos: .userInitiated
    )
    private var isTearingDown = false
    private var engine: AVAudioEngine?
    private var silenceNode: AVAudioSourceNode?
    private var configObserver: NSObjectProtocol?
    private var outputRateOverride: (deviceID: AudioObjectID, originalRate: Double)?

    /// Counts capture graphs started on engineQueue: the initial start, every
    /// restart and every rebuild. A reconnect reads it to see whether the
    /// configuration-change path has already restarted the graph.
    private let graphGeneration = Atomic<Int>(0)

    #if DEBUG
        private let rebuildWaitCount = Atomic<Int>(0)
        private let engineQueueWorkCount = Atomic<Int>(0)
    #endif

    /// Default devices the current engine was built for. Nil when there is no
    /// engine or the devices could not be read. Owned by engineQueue.
    private var engineRoute: MicRoute?

    /// The default input the current graph was built for; nil while no graph
    /// is built (before start, and after the hardware was released). Written
    /// on engineQueue, read from anywhere.
    private let buildInfoBox = Mutex<EngineBuildInfo?>(nil)

    /// Called after the engine's own recovery failed and released the
    /// hardware, so the supervisor retries.
    private let needsReconnectCallback = Mutex<(@Sendable (String) -> Void)?>(nil)

    /// Buffer flow, recorded by the session's writer thread for the route
    /// supervisor.
    let healthProbe = TrackHealthProbe()

    var buildInfo: EngineBuildInfo? {
        buildInfoBox.withLock { $0 }
    }

    /// How long a reconnect request waits for a freshly started engine's first
    /// buffer before it treats the request as a route change. On hardware, the
    /// first buffer arrived 0.13–0.37 s after a voice-processing start.
    static let reconnectFirstBufferTimeout: Duration = .seconds(1)

    /// How long a reconnect waits, by default, for voice processing to finish
    /// following a device change before it rebuilds the graph itself. On
    /// hardware, voice processing took 0.7–2.2 s to reconfigure after an
    /// AirPods change.
    static let voiceProcessingSettleTimeout: Duration = .seconds(3)

    /// How long a restart after audio delivery may run without a buffer
    /// before it is replaced by a full rebuild. An AirPods mic delivered its
    /// first buffer up to 0.9 s after the graph started.
    static let restartFirstBufferTimeout: TimeInterval = 2

    /// First mic write error from the most recent session. Cleared at
    /// the start of each recording; set during `closeSession()` after the
    /// writer thread drains. Thread-safe via `Mutex`.
    private let _micWriteError = Mutex<OSStatus?>(nil)

    /// Non-nil if the mic session's ExtAudioFileWrite failed during
    /// recording. Read after `stop()` to surface write errors.
    var writeError: OSStatus? {
        _micWriteError.withLock { $0 }
    }

    /// Registration is copied into each session before capture starts. Audio
    /// callbacks never read this mutable slot or observe a later attempt's callback.
    private let firstBufferCallback = Mutex<(@Sendable (Double) -> Void)?>(nil)

    /// Registers the first-buffer callback for the next capture attempt.
    func setOnFirstBuffer(_ callback: (@Sendable (Double) -> Void)?) {
        firstBufferCallback.withLock { $0 = callback }
    }

    func setOnNeedsReconnect(_ callback: (@Sendable (String) -> Void)?) {
        needsReconnectCallback.withLock { $0 = callback }
    }

    /// `encoder` configures each recording's file. `buildGraph` builds and
    /// starts a capture graph on engineQueue (production: voice processing,
    /// `buildVoiceProcessingGraph()`); tests pass one without hardware.
    /// `voiceProcessingSettleTimeout` bounds a reconnect's wait for voice
    /// processing to restart the graph by itself.
    init(
        encoder: EncoderSettings = .voice,
        buildGraph: @escaping GraphBuilder = { try $0.buildVoiceProcessingGraph() },
        voiceProcessingSettleTimeout: Duration = LiveMicCaptureEngine.voiceProcessingSettleTimeout
    ) {
        self.encoder = encoder
        self.buildGraph = buildGraph
        settleTimeout = voiceProcessingSettleTimeout
    }

    // MARK: - CaptureEngine conformance

    /// Opens a fresh recording session and starts VPIO on the lifecycle queue.
    func start(writingTo url: URL) async throws {
        guard !capturingFlag.load(ordering: .acquiring) else { return }
        let callback = firstBufferCallback.withLock { $0 }
        _micWriteError.withLock { $0 = nil }
        healthProbe.reset()
        capturingFlag.store(true, ordering: .releasing)

        // Run the initial engine build on engineQueue via a continuation so
        // we don't block a cooperative thread. The build (including the ~1 s
        // output-device reclock poll) completes before start() returns, so
        // AudioRecorder can start the system engine against a stable rate.
        // Route-change rebuilds remain fire-and-forget via handleConfigurationChange.
        //
        // Install the observer after initial setup so enabling VPIO does not
        // queue recovery for an unfinished graph. Later settling notifications
        // are handled according to the current engine's running/buffer state.
        do {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                engineQueue.async { [self] in
                    isTearingDown = false
                    do {
                        session = try MicCaptureSession(
                            url: url, encoder: encoder, onFirstBuffer: callback, healthProbe: healthProbe
                        )
                        try buildAndStartEngineOrThrow()
                        installConfigChangeObserver()
                        cont.resume()
                    } catch {
                        teardownEngine()
                        restoreOutputRate()
                        closeSession()
                        capturingFlag.store(false, ordering: .releasing)
                        cont.resume(throwing: error)
                    }
                }
            }
        } catch {
            throw CaptureError.micEngineFailed(
                error.localizedDescription
            )
        }
    }

    /// Invalidates tap callbacks, tears down VPIO and finalizes the session file.
    func stop() async {
        guard capturingFlag.exchange(false, ordering: .acquiringAndReleasing) else {
            return
        }

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            engineQueue.async { [self] in
                isTearingDown = true
                removeConfigChangeObserver()
                teardownEngine()
                restoreOutputRate()
                closeSession()
                cont.resume()
            }
        }
    }

    /// Reconnects while retaining the session file and its first anchor.
    ///
    /// `.followRoute` follows a default-device change. Requests can be stale:
    /// a route flap can be over by the time the supervisor gets to it. If the
    /// engine runs on the current default devices and delivers audio, it is
    /// kept (see `MicReconnectPolicy`). `.rebuild` never keeps it.
    ///
    /// Voice processing follows a default-device change by itself. When it has
    /// finished, AVAudioEngine stops and posts a configuration change, and
    /// `handleConfigurationChange` restarts the graph. Disabling voice
    /// processing while it is still reconfiguring can crash (#124) or deadlock
    /// inside AudioDSP. So both modes wait for that restart, and rebuild here
    /// only if none comes within the settle timeout.
    ///
    /// With no graph built (an earlier attempt released the hardware) there is
    /// no voice-processing unit to wait for: both modes build at once.
    func reconnect(_ mode: ReconnectMode) async throws {
        guard capturingFlag.load(ordering: .acquiring) else { return }
        if buildInfo == nil {
            try await buildAfterRelease()
            return
        }
        let generation = graphGeneration.load(ordering: .acquiring)
        #if DEBUG
            rebuildWaitCount.wrappingAdd(1, ordering: .releasing)
        #endif
        let waitStart = Date()
        if mode == .followRoute, await keepsEngineForStaleRequest(since: waitStart) { return }
        // The wait also ends if the engine's own recovery releases the
        // hardware meanwhile: no restart will come, so it builds at once below.
        await Self.waitForGraphRebuild(
            after: generation,
            timeout: settleTimeout,
            currentGeneration: { self.graphGeneration.load(ordering: .acquiring) },
            isCapturing: { self.capturingFlag.load(ordering: .acquiring) && self.buildInfo != nil }
        )
        let waited = Date().timeIntervalSince(waitStart)
        // The waits end early when the recorder stops: the supervisor's
        // `stop()` cancels this task and waits for it before the recorder
        // stops the engines. A rebuild now would disable voice processing
        // while it may still be reconfiguring (#124), and delay Stop by the
        // rebuild, only for `stop()` to tear the new graph down.
        guard Self.mayRebuildAfterWait(
            isCancelled: Task.isCancelled,
            isCapturing: capturingFlag.load(ordering: .acquiring)
        ) else {
            logger.notice("Mic reconnect: recording is stopping; not rebuilding (waited \(waited, privacy: .public)s)")
            return
        }
        if buildInfo == nil {
            try await buildAfterRelease()
            return
        }
        try await onEngineQueueUnlessCancelled { [self] in
            try rebuildUnlessRestarted(since: generation, waited: waited, force: mode == .rebuild)
        }
    }

    /// Builds a graph at once after an earlier failure released the hardware.
    private func buildAfterRelease() async throws {
        guard Self.mayRebuildAfterWait(
            isCancelled: Task.isCancelled,
            isCapturing: capturingFlag.load(ordering: .acquiring)
        ) else { return }
        try await onEngineQueueUnlessCancelled { [self] in
            guard !isTearingDown, capturingFlag.load(ordering: .acquiring), buildInfo == nil else { return }
            logger.notice("Mic reconnect: no graph built (an earlier attempt released the hardware); building now")
            teardownEngine() // any partial engine left by the failed attempt
            do {
                try buildAndStartEngineOrThrow()
            } catch {
                releaseHardwareKeepingSession("build failed: \(error.localizedDescription)")
                throw CaptureError.micEngineFailed(error.localizedDescription)
            }
        }
    }

    /// Runs a reconnect's hardware `work` on engineQueue and waits for it;
    /// rethrows its error. Skips `work` if the calling task is cancelled
    /// before it starts: queued behind another block, it can start after
    /// Stop cancelled the reconnect, while `capturingFlag` is still set.
    private func onEngineQueueUnlessCancelled(_ work: @escaping @Sendable () throws -> Void) async throws {
        let cancellation = CancellationFlag()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                #if DEBUG
                    engineQueueWorkCount.wrappingAdd(1, ordering: .releasing)
                #endif
                engineQueue.async {
                    guard !cancellation.isSet else {
                        logger.notice("Mic reconnect: cancelled while queued; not rebuilding")
                        cont.resume()
                        return
                    }
                    do {
                        try work()
                        cont.resume()
                    } catch {
                        cont.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            cancellation.set()
        }
    }

    /// Returns true, and logs it, when the engine already runs on the current
    /// default devices and delivers audio. A fresh engine gets up to
    /// `reconnectFirstBufferTimeout` for its first buffer.
    private func keepsEngineForStaleRequest(since waitStart: Date) async -> Bool {
        var detail = ""
        let decision = await Self.settleReconnectDecision(
            timeout: Self.reconnectFirstBufferTimeout,
            decision: {
                let state = await self.reconnectState()
                detail = state.detail
                return state.decision
            },
            isCapturing: { self.capturingFlag.load(ordering: .acquiring) }
        )
        guard decision == .keepEngine else { return false }
        let waited = Date().timeIntervalSince(waitStart)
        logger.notice("Mic reconnect: keeping current engine; \(detail, privacy: .public), waited=\(waited, privacy: .public)s")
        return true
    }

    /// Rebuilds the graph for a reconnect unless the configuration-change
    /// path has restarted it since `generation`, or (unless `force`) the
    /// engine is current by now. A failed rebuild releases the hardware but
    /// keeps the recording, then throws so the supervisor retries. Runs on
    /// engineQueue.
    private func rebuildUnlessRestarted(since generation: Int, waited: TimeInterval, force: Bool) throws {
        // `stop()` clears the flag before its own engineQueue block sets
        // `isTearingDown`, so check both.
        guard !isTearingDown, capturingFlag.load(ordering: .acquiring) else { return }
        guard graphGeneration.load(ordering: .acquiring) == generation else {
            logger.notice("Mic reconnect: configuration change already restarted the graph (waited \(waited, privacy: .public)s)")
            return
        }
        let state = reconnectStateOnQueue()
        if Self.keepsEngineAfterWait(force: force, decision: state.decision) {
            logger.notice("Mic reconnect: keeping current engine; \(state.detail, privacy: .public), waited=\(waited, privacy: .public)s")
            return
        }
        let why = force ? "rebuild requested" : "rebuilding"
        logger.notice("Mic reconnect: no configuration change after \(waited, privacy: .public)s; \(why, privacy: .public); \(state.detail, privacy: .public)")
        teardownEngine()
        do {
            try buildAndStartEngineOrThrow()
        } catch {
            releaseHardwareKeepingSession("rebuild failed: \(error.localizedDescription)")
            throw CaptureError.micEngineFailed(error.localizedDescription)
        }
    }

    /// Whether a reconnect whose wait saw no restart keeps the current
    /// engine: only a route-following one (`force` is false for
    /// `.followRoute`), and only when `MicReconnectPolicy` keeps it. A
    /// `.rebuild` always rebuilds.
    static func keepsEngineAfterWait(force: Bool, decision: MicReconnectDecision) -> Bool {
        !force && decision == .keepEngine
    }

    /// Releases the hardware after a failure but keeps the recording: the
    /// session (file open), `capturingFlag`, the configuration observer and
    /// the saved output rate stay, so a later reconnect records into the same
    /// file and `stop()` still closes it. Runs on engineQueue.
    private func releaseHardwareKeepingSession(_ reason: String) {
        teardownEngine()
        logger.error("Mic hardware released after failure; recording continues: \(reason, privacy: .public)")
    }

    /// Releases the observer and recording resources when no capture task owns us.
    deinit {
        // Remove the observer first so no config-change fires during teardown.
        removeConfigChangeObserver()
        teardownEngine()
        restoreOutputRate()
        closeSession()
    }

    // MARK: - Engine lifecycle (engineQueue)

    /// Throwing core of the engine build (initial start, reconnects and
    /// recovery rebuilds).
    private func buildAndStartEngineOrThrow() throws {
        guard capturingFlag.load(ordering: .acquiring) else { return }
        try buildGraph(self)
    }

    /// The production graph builder: matches the output rate to the input,
    /// enables voice processing and ducking, and installs and starts the
    /// capture graph. Runs on engineQueue.
    ///
    /// The output-rate match lives here, inside the `buildGraph` seam, so
    /// that tests with a fake builder never change the test machine's output
    /// device rate.
    func buildVoiceProcessingGraph() throws {
        ensureOutputRateMatchesInput()

        let newEngine = AVAudioEngine()
        engine = newEngine // store early so teardownEngine() works on failure
        let input = newEngine.inputNode

        try input.setVoiceProcessingEnabled(true)
        input.voiceProcessingOtherAudioDuckingConfiguration = .init(
            enableAdvancedDucking: false, duckingLevel: .min
        )

        try installCaptureGraphAndStart(newEngine)
    }

    /// A tap handler that writes into the current recording session. For
    /// graph builders; runs on engineQueue.
    func makeSessionTapHandler() throws -> @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void {
        guard let session else {
            throw CaptureError.micEngineFailed("No microphone recording session is open.")
        }
        return session.makeTapHandler()
    }

    /// Records a started capture graph: the route and input device it was
    /// built for, and a new graph generation. Every graph builder calls this
    /// last; runs on engineQueue.
    func recordGraphStarted(input: DeviceFacts, route: MicRoute?) {
        engineRoute = route
        buildInfoBox.withLock { $0 = EngineBuildInfo(device: input) }
        graphGeneration.wrappingAdd(1, ordering: .releasing)
    }

    /// Re-query the hardware format for initial setup, rebuilds and restarts.
    /// The existing voice-processing unit stays enabled when restarting a stopped
    /// engine, so a restart does not recreate the aggregate device that just settled.
    private func installCaptureGraphAndStart(_ engine: AVAudioEngine) throws {
        let input = engine.inputNode
        let tapFormat = input.outputFormat(forBus: 0)
        guard tapFormat.sampleRate > 0, tapFormat.channelCount > 0 else {
            throw CaptureError.micEngineFailed("The microphone has no usable audio format.")
        }
        let inputID = CoreAudioHelpers.defaultInputDeviceID() ?? 0
        let outputID = CoreAudioHelpers.defaultOutputDeviceID() ?? 0
        let inputNominalRate = CoreAudioHelpers.nominalSampleRate(for: inputID)
        let inputRate = inputNominalRate ?? 0
        let outputRate = CoreAudioHelpers.nominalSampleRate(for: outputID) ?? 0
        let inputName = CoreAudioHelpers.deviceName(for: inputID) ?? "unknown"
        let outputName = CoreAudioHelpers.deviceName(for: outputID) ?? "unknown"
        logger.notice("Mic setup: input=\(inputName) id=\(inputID, privacy: .public) rate=\(inputRate, privacy: .public); output=\(outputName) id=\(outputID, privacy: .public) rate=\(outputRate, privacy: .public); tap rate=\(tapFormat.sampleRate, privacy: .public) channels=\(tapFormat.channelCount, privacy: .public)")
        attachSilentOutput(to: engine, inputRate: tapFormat.sampleRate)

        let tapHandler = try makeSessionTapHandler()
        input.installTap(onBus: 0, bufferSize: 1024, format: tapFormat, block: tapHandler)

        engine.prepare()
        try engine.start()
        // The rate is read again now the graph runs, so the supervisor
        // compares the next snapshot with the device as it is while
        // capturing, not as it was before voice processing started.
        let builtInput = DeviceFacts(
            id: inputID,
            nominalRate: CoreAudioHelpers.nominalSampleRate(for: inputID) ?? inputNominalRate
        )
        recordGraphStarted(
            input: builtInput,
            route: inputID != 0 && outputID != 0 ? MicRoute(inputID: inputID, outputID: outputID) : nil
        )
    }

    /// The reconnect decision for the current engine, with the facts behind it
    /// for the log. Runs on engineQueue.
    private func reconnectStateOnQueue() -> (decision: MicReconnectDecision, detail: String) {
        let builtRoute = engineRoute
        let currentRoute = MicRoute.currentDefault()
        let running = engine?.isRunning ?? false
        let delivered = session?.hasDeliveredBuffer ?? false
        let decision = MicReconnectPolicy.decide(
            builtRoute: builtRoute, currentRoute: currentRoute,
            isRunning: running, hasDeliveredAudio: delivered
        )
        let built = builtRoute.map(String.init(describing:)) ?? "none"
        let current = currentRoute.map(String.init(describing:)) ?? "unknown"
        return (decision, "built for \(built), current \(current), running=\(running), bufferDelivered=\(delivered)")
    }

    /// Reads `reconnectStateOnQueue()` from outside engineQueue.
    private func reconnectState() async -> (decision: MicReconnectDecision, detail: String) {
        await withCheckedContinuation { cont in
            engineQueue.async { [self] in cont.resume(returning: reconnectStateOnQueue()) }
        }
    }

    /// Polls `decision()` while it is `.awaitFirstBuffer`, until `timeout`
    /// passes or capture stops. Returns the last decision.
    static func settleReconnectDecision(
        timeout: Duration,
        pollInterval: Duration = .milliseconds(25),
        decision: () async -> MicReconnectDecision,
        isCapturing: () -> Bool
    ) async -> MicReconnectDecision {
        let deadline = ContinuousClock.now + timeout
        var current = await decision()
        while current == .awaitFirstBuffer, isCapturing(), ContinuousClock.now < deadline {
            do {
                try await Task.sleep(for: pollInterval)
            } catch {
                break // the recorder is stopping
            }
            current = await decision()
        }
        return current
    }

    /// Whether a reconnect may rebuild the graph once its waits are over: not
    /// when its task was cancelled (the recorder is stopping) or capture has
    /// stopped. Both waits end early in those cases, so the caller must check
    /// before it falls through to a rebuild.
    static func mayRebuildAfterWait(isCancelled: Bool, isCapturing: Bool) -> Bool {
        !isCancelled && isCapturing
    }

    /// Polls until `currentGeneration()` differs from `generation`, `timeout`
    /// passes, or capture stops. Returns true if a new graph started.
    @discardableResult
    static func waitForGraphRebuild(
        after generation: Int,
        timeout: Duration,
        pollInterval: Duration = .milliseconds(50),
        currentGeneration: () -> Int,
        isCapturing: () -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while currentGeneration() == generation, isCapturing(), ContinuousClock.now < deadline {
            do {
                try await Task.sleep(for: pollInterval)
            } catch {
                break // the recorder is stopping
            }
        }
        return currentGeneration() != generation
    }

    /// Restarts the existing engine and its voice-processing unit after a
    /// configuration change. After audio delivery, rebuilds only if the
    /// restart fails or the restarted tap stays silent.
    ///
    /// Voice processing follows a default-device change by itself, so when
    /// AVAudioEngine stops after the change, the unit already runs on the new
    /// device. A rebuild would disable it (0.9–2.8 s on hardware, and it can
    /// crash or hang while the unit is still reconfiguring, #124) and create a
    /// new aggregate device (1.3–2.7 s).
    private func recoverEngineAfterConfigurationChange(_ current: AVAudioEngine, hasDeliveredBuffer: Bool) {
        do {
            if hasDeliveredBuffer {
                logger.notice("Config-change honoured — restarting existing mic engine after audio delivery")
                do {
                    try restartExistingEngine(current)
                    logger.notice("Mic restart completed: running=\(current.isRunning, privacy: .public)")
                    scheduleRestartCheck(for: current)
                } catch {
                    logger.notice("Mic restart failed: \(error.localizedDescription, privacy: .public); rebuilding")
                    teardownEngine()
                    try buildAndStartEngineOrThrow()
                }
            } else {
                // Recreating VPIO on every pre-buffer stop repeatedly provokes the
                // same startup configuration change on some Bluetooth/display routes.
                // Keep the stopped engine and VPIO unit; refresh only our tap/output.
                logger.notice("Config-change honoured — restarting existing mic engine during startup")
                try restartExistingEngine(current)
                logger.notice("Mic startup restart completed: running=\(current.isRunning, privacy: .public)")
            }
        } catch {
            recoveryFailed(error)
        }
    }

    /// Keeps the engine and its voice-processing unit; re-queries the format,
    /// then reinstalls the tap and silent output and starts the engine again.
    private func restartExistingEngine(_ current: AVAudioEngine) throws {
        session?.invalidateTap()
        engineRoute = nil
        current.inputNode.removeTap(onBus: 0)
        if current.isRunning { current.stop() }
        if let node = silenceNode { current.detach(node) }
        silenceNode = nil
        try installCaptureGraphAndStart(current)
    }

    /// Rebuilds the graph if a restart after audio delivery has delivered no
    /// buffer within `restartFirstBufferTimeout`. Nothing else will: the
    /// engine stays running, so no further configuration change arrives.
    private func scheduleRestartCheck(for restarted: AVAudioEngine) {
        let generation = graphGeneration.load(ordering: .acquiring)
        let restartedID = ObjectIdentifier(restarted)
        engineQueue.asyncAfter(deadline: .now() + Self.restartFirstBufferTimeout) { [weak self] in
            guard let self, !isTearingDown, capturingFlag.load(ordering: .acquiring),
                  let engine, ObjectIdentifier(engine) == restartedID,
                  graphGeneration.load(ordering: .acquiring) == generation,
                  session?.hasDeliveredBuffer == false else { return }
            logger.notice("Mic restart delivered no audio in \(Self.restartFirstBufferTimeout, privacy: .public)s; rebuilding")
            do {
                teardownEngine()
                try buildAndStartEngineOrThrow()
            } catch {
                recoveryFailed(error)
            }
        }
    }

    /// The engine's own configuration-change recovery failed: releases the
    /// hardware, keeps the recording, and asks the supervisor to retry.
    /// Runs on engineQueue.
    private func recoveryFailed(_ error: Error) {
        releaseHardwareKeepingSession("configuration recovery failed: \(error.localizedDescription)")
        // Keep the callback off the serial engine lifecycle queue.
        let callback = needsReconnectCallback.withLock { $0 }
        let reason = "mic recovery failed: \(error.localizedDescription)"
        DispatchQueue.global().async { callback?(reason) }
    }

    #if DEBUG
        /// Reconnects that have read the graph generation, before any wait: a
        /// graph change after this is seen by that reconnect. Tests wait for it
        /// before they change the graph under a reconnect's wait.
        var rebuildWaitsStarted: Int {
            rebuildWaitCount.load(ordering: .acquiring)
        }

        /// Reconnect blocks submitted to engineQueue, run or skipped.
        var engineQueueWorkSubmitted: Int {
            engineQueueWorkCount.load(ordering: .acquiring)
        }

        /// Runs the recovery-failure path on engineQueue, as a failed
        /// configuration-change recovery would. Tests only: that path needs
        /// a real voice-processing engine to reach.
        func simulateRecoveryFailure(_ error: Error) async {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                engineQueue.async { [self] in
                    recoveryFailed(error)
                    cont.resume()
                }
            }
        }

        /// Records a restarted graph on engineQueue, as the configuration-change
        /// path does after voice processing followed a device change. Tests
        /// only, for the same reason.
        func simulateConfigurationRestart() async {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                engineQueue.async { [self] in
                    recordGraphStarted(
                        input: buildInfo?.device ?? DeviceFacts(id: kAudioObjectUnknown, nominalRate: nil),
                        route: engineRoute
                    )
                    cont.resume()
                }
            }
        }
    #endif

    /// Reconciles duplex device rates before creating the voice-processing graph.
    private func ensureOutputRateMatchesInput() {
        guard let inID = CoreAudioHelpers.defaultInputDeviceID(),
              let inRate = CoreAudioHelpers.nominalSampleRate(for: inID),
              let outID = CoreAudioHelpers.defaultOutputDeviceID(),
              let outRate = CoreAudioHelpers.nominalSampleRate(for: outID)
        else { return }
        guard abs(inRate - outRate) > 1 else { return }
        if outputRateOverride == nil {
            outputRateOverride = (outID, outRate)
        }
        let status = CoreAudioHelpers.setNominalSampleRate(inRate, for: outID)
        logger.notice("Mic output rate request: device=\(outID, privacy: .public), from=\(outRate, privacy: .public), target=\(inRate, privacy: .public), status=\(status, privacy: .public)")
        // A rejected request leaves the rate unchanged, so waiting for it only
        // lengthens the mic gap (AirPods output refuses 24 kHz with 'nope').
        guard status == noErr else { return }
        for _ in 0 ..< 40 {
            if let now = CoreAudioHelpers.nominalSampleRate(for: outID),
               abs(now - inRate) < 1
            { break }
            usleep(25000)
        }
        let rateAfter = CoreAudioHelpers.nominalSampleRate(for: outID) ?? 0
        logger.notice("Mic output rate after request: device=\(outID, privacy: .public), actual=\(rateAfter, privacy: .public)")
    }

    /// Restores the output rate saved before this capture changed it.
    private func restoreOutputRate() {
        guard let override = outputRateOverride else { return }
        CoreAudioHelpers.setNominalSampleRate(override.originalRate, for: override.deviceID)
        outputRateOverride = nil
    }

    /// Connects a silent source node straight to `outputNode` (not through
    /// `mainMixerNode`) with sample rate forced to the VPIO input rate.
    private func attachSilentOutput(to engine: AVAudioEngine, inputRate: Double) {
        let output = engine.outputNode
        let hwChannels = max(1, output.outputFormat(forBus: 0).channelCount)
        guard let format = AVAudioFormat(
            standardFormatWithSampleRate: inputRate, channels: hwChannels
        ) else { return }

        let node = AVAudioSourceNode(format: format) { isSilence, _, _, bufList in
            isSilence.pointee = ObjCBool(true)
            let abl = UnsafeMutableAudioBufferListPointer(bufList)
            for buf in abl {
                if let data = buf.mData { memset(data, 0, Int(buf.mDataByteSize)) }
            }
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: output, format: format)
        silenceNode = node
    }

    /// Tears down the current engine. Crash-safe sequence based on WWDC19
    /// Session 510 ("What's New in AVAudioEngine"): VP toggling requires the
    /// engine to be in a **stopped** state. The previous code called
    /// `setVoiceProcessingEnabled(false)` while the engine was still running,
    /// which threw on every teardown — leaving VPIO enabled for dealloc.
    ///
    /// Correct order:
    ///   1. Remove the input tap (stop the real-time callback).
    ///   2. Stop the engine (required before VP can be toggled).
    ///   3. Disable voice processing (engine is stopped → succeeds).
    ///   4. Detach the silence node and nil out references.
    ///   5. Hand the engine to `retiredEngines`, which releases it 10 s later.
    private func teardownEngine() {
        session?.invalidateTap()
        engineRoute = nil
        buildInfoBox.withLock { $0 = nil }
        guard let eng = engine else {
            silenceNode = nil
            return
        }

        // 1. Invalidate before removal: an already queued callback may still
        //    arrive, but it no longer owns access to the recording session.
        eng.inputNode.removeTap(onBus: 0)

        // 2. Stop the engine. WWDC19-510: "Voice processing cannot be enabled
        //    dynamically … the engine needs to be in a stop state."
        if eng.isRunning { eng.stop() }

        // 3. Disable voice processing AFTER stop. The crash in Failure Mode A
        //    shows AVAudioEngine.dealloc hitting
        //    AUGraphNodeIOV3::DeallocateInputBlock on a node that still has
        //    VPIO enabled. Disabling VP while stopped tears down the
        //    AUVoiceProcessor graph cleanly under our control (not in dealloc).
        //    The previous code tried this before stop() — which always threw
        //    because VP toggling requires a stopped engine.
        do {
            try eng.inputNode.setVoiceProcessingEnabled(false)
            logger.notice("Teardown: voice processing disabled")
        } catch {
            // Not fatal — we're tearing down anyway, but a failure here means
            // VPIO is still enabled at dealloc, which risks the original crash.
            logger.error("Teardown: setVoiceProcessingEnabled(false) failed: \(error.localizedDescription, privacy: .public)")
        }

        // 4. Detach the silence node and nil out references.
        if let node = silenceNode { eng.detach(node) }
        silenceNode = nil
        engine = nil

        // 5. Release the engine later, not now (`retiredEngines`).
        Self.retiredEngines.retire(eng)
    }

    /// Holds each torn-down engine for 10 s before it is released.
    ///
    /// Disabling voice processing gives the engine plain I/O units that
    /// follow the default-device aggregate. When the default devices have
    /// just changed, Core Audio can still be rebuilding that aggregate, and
    /// AVAudioEngine queues I/O-unit property callbacks for the engine on its
    /// own queue; those blocks do not keep it alive. Released at once, the
    /// engine was freed under such a block: crash in
    /// `AVAudioIOUnit::IOUnitPropertyListener` (`objc_msgSend`), 10 ms after
    /// `Teardown: voice processing disabled`, when the input moved to a
    /// Studio Display mic while the outputs were still being switched
    /// (2026-12-13). A retired engine is stopped, has no tap and no voice
    /// processing, and its configuration changes are ignored
    /// (`handleConfigurationChange` acts only for the current engine).
    static let retiredEngines = DeferredRelease(delay: retiredEnginesDelay)
    static let retiredEnginesDelay: Duration = .seconds(10)

    // MARK: - Config-change observer

    /// Installs the config-change observer. Must run on `engineQueue`
    /// (same as `removeConfigChangeObserver`) so `configObserver` is
    /// accessed from a single serial context.
    private func installConfigChangeObserver() {
        // Follow rebuilt engines, but ignore queued notifications from an old
        // graph or another AVAudioEngine in this process.
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: nil, queue: nil
        ) { [weak self] notification in
            guard let source = notification.object as? AVAudioEngine else { return }
            self?.handleConfigurationChange(engineID: ObjectIdentifier(source))
        }
    }

    /// Removes the config-change observer. Must run on `engineQueue`
    /// (same as `installConfigChangeObserver`) so `configObserver` is
    /// accessed from a single serial context. Exception: `deinit`, where
    /// no concurrent access is possible.
    private func removeConfigChangeObserver() {
        if let observer = configObserver {
            NotificationCenter.default.removeObserver(observer)
            configObserver = nil
        }
    }

    /// A configuration notification may arrive after VPIO starts but before its
    /// first buffer. Ignore it only if the current engine is still running. If it
    /// stopped, restart the existing graph without toggling voice processing;
    /// recreating that unit can reproduce the startup change indefinitely.
    /// AudioRecorder independently bounds the wait for the first written buffer.
    /// After audio delivery (a device change), restart the existing graph too;
    /// see `recoverEngineAfterConfigurationChange`.
    private func handleConfigurationChange(engineID: ObjectIdentifier) {
        engineQueue.async { [weak self] in
            guard let self, !isTearingDown, capturingFlag.load(ordering: .acquiring),
                  let engine, ObjectIdentifier(engine) == engineID else { return }

            let settled = session?.hasDeliveredBuffer ?? false
            let running = engine.isRunning
            logger.notice("Mic config change: running=\(running, privacy: .public), bufferDelivered=\(settled, privacy: .public)")

            if !settled, running {
                // Absorb: this is the VPIO startup-settle config change.
                logger.info("Config-change absorbed during startup settle (no buffer yet)")
                return
            }

            recoverEngineAfterConfigurationChange(engine, hasDeliveredBuffer: settled)
        }
    }

    /// Finalizes the current attempt after its hardware has been stopped.
    /// Transfers any write error from the session before releasing it.
    private func closeSession() {
        session?.close()
        if let sessionError = session?.writeError {
            _micWriteError.withLock { $0 = $0 ?? sessionError }
        }
        session = nil
    }
}

// MARK: - Buffer helpers (pure, testable)

/// Pure audio-buffer operations used by the VPIO mic tap. Extracted from the
/// engine class so they can be unit-tested without hardware.
enum VPIOBufferHelper {
    /// Extracts channel 0 of a multichannel non-interleaved float PCM buffer
    /// into a mono buffer at the same sample rate. With VPIO, channel 0 is
    /// the processed/beamformed mono; the rest are raw-array reference feeds.
    static func extractChannel0(_ source: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let frames = Int(source.frameLength)
        guard frames > 0, let srcData = source.floatChannelData else { return nil }
        guard let monoFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: source.format.sampleRate,
            channels: 1,
            interleaved: false
        ), let mono = AVAudioPCMBuffer(
            pcmFormat: monoFormat,
            frameCapacity: AVAudioFrameCount(frames)
        ) else { return nil }
        mono.frameLength = AVAudioFrameCount(frames)
        guard let dst = mono.floatChannelData?[0] else { return nil }
        dst.update(from: srcData[0], count: frames)
        return mono
    }

    /// Resamples a PCM buffer to `targetFormat` via the supplied converter.
    static func convert(
        _ source: AVAudioPCMBuffer,
        to targetFormat: AVAudioFormat,
        using converter: AVAudioConverter
    ) -> AVAudioPCMBuffer? {
        let frameCapacity = AVAudioFrameCount(
            Double(source.frameLength) * targetFormat.sampleRate / source.format.sampleRate
        )
        guard frameCapacity > 0,
              let output = AVAudioPCMBuffer(
                  pcmFormat: targetFormat, frameCapacity: frameCapacity
              )
        else { return nil }

        var error: NSError?
        nonisolated(unsafe) var hasProvidedData = false
        let inputBlock: AVAudioConverterInputBlock = { _, outStatus in
            if hasProvidedData { outStatus.pointee = .noDataNow; return nil }
            hasProvidedData = true
            outStatus.pointee = .haveData
            return source
        }
        converter.convert(to: output, error: &error, withInputFrom: inputBlock)
        if let error {
            logger.error("AVAudioConverter error: \(error.localizedDescription)")
            return nil
        }
        guard output.frameLength > 0 else { return nil }
        return output
    }

    /// Submits PCM frames to the AAC writer and reports encoder failures.
    @discardableResult
    static func writeBuffer(
        _ buffer: AVAudioPCMBuffer, to file: ExtAudioFileRef
    ) -> OSStatus {
        let status = ExtAudioFileWrite(
            file, buffer.frameLength, buffer.mutableAudioBufferList
        )
        if status != noErr {
            logger.error("ExtAudioFileWrite error: \(status)")
        }
        return status
    }
}

/// Set from a task cancellation handler, read on engineQueue. `Atomic` is
/// noncopyable, so a closure cannot capture one directly.
private final class CancellationFlag: Sendable {
    private let flag = Atomic<Bool>(false)

    var isSet: Bool {
        flag.load(ordering: .acquiring)
    }

    func set() {
        flag.store(true, ordering: .releasing)
    }
}
