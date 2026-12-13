import Foundation
import Synchronization
@testable import AudioCapture

/// A fake `CaptureEngine` that records start/stop/reconnect calls for assertions.
///
/// Uses `Mutex` for state so it's safe from both sync and async contexts.
final class FakeCaptureEngine: CaptureEngine, @unchecked Sendable {
    struct State {
        var startCount = 0
        var stopCount = 0
        var reconnectCount = 0
        var lastURL: URL?
        var startError: (any Error)?
        /// Number of start() calls that should fail before succeeding.
        /// Decremented on each failing call. When 0 and `startError` is
        /// set, the error is permanent; when >0, the error clears after
        /// this many failures.
        var startFailuresRemaining = 0
        var reconnectError: (any Error)?
        /// Number of reconnect() calls that should fail before succeeding.
        var reconnectFailuresRemaining = 0
        var micAnchor: Double = 0
        /// Anchor value the fake fires via `onFirstBuffer` on start. Set
        /// via `setFirstBufferAnchor(_:)` before calling start. Default 0.
        var firstBufferAnchor: Double = 0
        var startsWithoutBuffers = 0
        /// Simulated write error surfaced via `writeError`.
        var simulatedWriteError: OSStatus?
        /// How long each `reconnect()` takes. Task cancellation does not cut
        /// it short, like the real engine's tap rebuild.
        var reconnectDuration: Duration?
        var reconnectInFlight = false
        /// `stop()` calls that arrived while a `reconnect()` was running.
        var stopsDuringReconnect = 0
        /// The mode of every reconnect, in order.
        var reconnectModes: [ReconnectMode] = []
        /// What the engine was last built against.
        var buildInfo: EngineBuildInfo?
        /// Recorded as `buildInfo` by each successful reconnect; nil keeps it.
        var reconnectBuildInfo: EngineBuildInfo?
        /// While true, each reconnect waits for `releaseHangingReconnect()`
        /// or its task's cancellation.
        var reconnectHangs = false
        var hangingReconnect: CheckedContinuation<Void, any Error>?
        /// Called at the start of every reconnect.
        var onReconnect: (@Sendable () -> Void)?
        /// Registered with `setOnNeedsReconnect(_:)`.
        var onNeedsReconnect: (@Sendable (String) -> Void)?
    }

    private let state = Mutex(State())

    /// Real probe; tests record buffers with `feed(hostNanos:zeros:)`.
    let healthProbe = TrackHealthProbe()

    /// Callback fired once when the engine delivers its first buffer.
    /// For fakes used as the mic engine in tests, setting this and then
    /// calling `simulateFirstBuffer(anchor:)` exercises the alignment path.
    private var onFirstBuffer: (@Sendable (Double) -> Void)?

    /// Optional callback fired after each successful `start()`. Used by
    /// probe tests to simulate audio arriving once the engine is running
    /// (e.g. setting `observedNonZero` on the permission checker).
    var onStart: (@Sendable () -> Void)?

    func setOnFirstBuffer(_ callback: (@Sendable (Double) -> Void)?) {
        onFirstBuffer = callback
    }

    /// The mic anchor passed via `setMicAnchor(_:)`.
    var micAnchor: Double {
        state.withLock { $0.micAnchor }
    }

    var startCount: Int {
        state.withLock { $0.startCount }
    }

    var stopCount: Int {
        state.withLock { $0.stopCount }
    }

    var reconnectCount: Int {
        state.withLock { $0.reconnectCount }
    }

    var lastURL: URL? {
        state.withLock { $0.lastURL }
    }

    /// `stop()` calls that arrived while a `reconnect()` was running.
    var stopsDuringReconnect: Int {
        state.withLock { $0.stopsDuringReconnect }
    }

    /// Makes every `reconnect()` take `duration` before it finishes.
    func setReconnectDuration(_ duration: Duration?) {
        state.withLock { $0.reconnectDuration = duration }
    }

    /// Set to make `start()` throw permanently (every call fails).
    func setStartError(_ error: (any Error)?) {
        state.withLock {
            $0.startError = error
            $0.startFailuresRemaining = 0
        }
    }

    /// Set a transient start error: `start()` will throw for the next
    /// `count` calls, then succeed on the (count+1)-th call.
    func setTransientStartError(_ error: any Error, failureCount count: Int) {
        state.withLock {
            $0.startError = error
            $0.startFailuresRemaining = count
        }
    }

    /// Set to make `reconnect()` throw permanently.
    func setReconnectError(_ error: (any Error)?) {
        state.withLock {
            $0.reconnectError = error
            $0.reconnectFailuresRemaining = 0
        }
    }

    /// Set a transient reconnect error: `reconnect()` will throw for the
    /// next `count` calls, then succeed.
    func setTransientReconnectError(_ error: any Error, failureCount count: Int) {
        state.withLock {
            $0.reconnectError = error
            $0.reconnectFailuresRemaining = count
        }
    }

    /// Set the anchor value fired via `onFirstBuffer` when start is called.
    func setFirstBufferAnchor(_ anchor: Double) {
        state.withLock { $0.firstBufferAnchor = anchor }
    }

    /// Model a successful hardware start that never services the input tap.
    func suppressFirstBuffer(forStarts count: Int) {
        state.withLock { $0.startsWithoutBuffers = count }
    }

    /// Simulate the mic engine delivering its first buffer. Fires
    /// `onFirstBuffer` with the given anchor, just like the real mic engine.
    func simulateFirstBuffer(anchor: Double) {
        onFirstBuffer?(anchor)
    }

    /// Set a simulated write error returned by `writeError`.
    func setWriteError(_ status: OSStatus?) {
        state.withLock { $0.simulatedWriteError = status }
    }

    var writeError: OSStatus? {
        state.withLock { $0.simulatedWriteError }
    }

    func setMicAnchor(_ seconds: Double) {
        state.withLock { $0.micAnchor = seconds }
    }

    /// Records the attempt, applies configured failures and optionally delivers
    /// an anchor before notifying the test that hardware startup completed.
    func start(writingTo url: URL) async throws {
        let (error, anchor) = state.withLock { locked -> ((any Error)?, Double) in
            locked.startCount += 1
            locked.lastURL = url
            if let err = locked.startError {
                if locked.startFailuresRemaining > 0 {
                    locked.startFailuresRemaining -= 1
                    // Transient: will clear when count reaches 0
                    if locked.startFailuresRemaining == 0 {
                        locked.startError = nil
                    }
                }
                return (err, locked.firstBufferAnchor)
            }
            return (nil, locked.firstBufferAnchor)
        }

        if let error {
            throw error
        }

        // For a fake mic engine: auto-fire the first-buffer callback so
        // AudioRecorder's startMicAndWaitForAnchor completes without a
        // timeout. Real engines fire this from the actual audio tap.
        let shouldDeliver = state.withLock { locked in
            if locked.startsWithoutBuffers > 0 {
                locked.startsWithoutBuffers -= 1
                return false
            }
            return true
        }
        if shouldDeliver { onFirstBuffer?(anchor) }

        // Notify test hooks that the engine started successfully.
        onStart?()
    }

    func stop() async {
        state.withLock {
            if $0.reconnectInFlight { $0.stopsDuringReconnect += 1 }
            $0.stopCount += 1
        }
    }

    func reconnect() async throws {
        try await reconnect(.followRoute)
    }

    func reconnect(_ mode: ReconnectMode) async throws {
        let (error, duration) = state.withLock { locked -> ((any Error)?, Duration?) in
            locked.reconnectCount += 1
            locked.reconnectModes.append(mode)
            locked.reconnectInFlight = true
            if let err = locked.reconnectError {
                if locked.reconnectFailuresRemaining > 0 {
                    locked.reconnectFailuresRemaining -= 1
                    if locked.reconnectFailuresRemaining == 0 {
                        locked.reconnectError = nil
                    }
                }
                return (err, locked.reconnectDuration)
            }
            return (nil, locked.reconnectDuration)
        }
        state.withLock { $0.onReconnect }?()
        if state.withLock({ $0.reconnectHangs }) {
            do {
                try await hangUntilReleased()
            } catch {
                state.withLock { $0.reconnectInFlight = false }
                throw error
            }
        }
        if let duration {
            // A detached task is not cancelled along with the caller.
            await Task.detached { try? await Task.sleep(for: duration) }.value
        }
        state.withLock { locked in
            locked.reconnectInFlight = false
            if error == nil, let info = locked.reconnectBuildInfo {
                locked.buildInfo = info
            }
        }
        if let error { throw error }
    }

    // MARK: - Supervisor controls

    /// The mode of every reconnect so far, in order.
    var reconnectModes: [ReconnectMode] {
        state.withLock { $0.reconnectModes }
    }

    var buildInfo: EngineBuildInfo? {
        state.withLock { $0.buildInfo }
    }

    func setBuildInfo(_ info: EngineBuildInfo?) {
        state.withLock { $0.buildInfo = info }
    }

    /// Makes each later successful reconnect record `info` as its build info.
    func setReconnectBuildInfo(_ info: EngineBuildInfo?) {
        state.withLock { $0.reconnectBuildInfo = info }
    }

    /// Calls `callback` at the start of every reconnect.
    func setOnReconnect(_ callback: (@Sendable () -> Void)?) {
        state.withLock { $0.onReconnect = callback }
    }

    /// While `hangs`, each reconnect waits until released or cancelled.
    func setReconnectHangs(_ hangs: Bool) {
        state.withLock { $0.reconnectHangs = hangs }
    }

    /// True while a reconnect is waiting to be released.
    var isReconnectHanging: Bool {
        state.withLock { $0.hangingReconnect != nil }
    }

    /// Lets the waiting reconnect continue to its scripted outcome.
    func releaseHangingReconnect() {
        let waiter = state.withLock { locked in
            defer { locked.hangingReconnect = nil }
            return locked.hangingReconnect
        }
        waiter?.resume()
    }

    func setOnNeedsReconnect(_ callback: (@Sendable (String) -> Void)?) {
        state.withLock { $0.onNeedsReconnect = callback }
    }

    /// True while a needs-reconnect callback is registered.
    var hasNeedsReconnectCallback: Bool {
        state.withLock { $0.onNeedsReconnect != nil }
    }

    /// Calls the registered needs-reconnect callback, as an engine does after
    /// its own recovery failed and released the hardware.
    func triggerNeedsReconnect(_ reason: String) {
        state.withLock { $0.onNeedsReconnect }?(reason)
    }

    /// Records one buffer of sound (or exact zeros) in the health probe.
    func feed(hostNanos: UInt64, zeros: Bool = false) {
        let samples = [Float](repeating: zeros ? 0 : 0.01, count: 32)
        samples.withUnsafeBufferPointer { healthProbe.record(hostNanos: hostNanos, samples: $0) }
    }

    private func hangUntilReleased() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let cancelled = state.withLock { locked -> Bool in
                    if Task.isCancelled { return true }
                    locked.hangingReconnect = continuation
                    return false
                }
                if cancelled { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let waiter = state.withLock { locked in
                defer { locked.hangingReconnect = nil }
                return locked.hangingReconnect
            }
            waiter?.resume(throwing: CancellationError())
        }
    }
}
