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
        /// `reconnect()` calls that arrived while another was running.
        var overlappingReconnects = 0
        /// Simulated buffer-flow timestamps surfaced via `streamHealth`.
        var streamHealth: StreamHealth = .unknown
    }

    private let state = Mutex(State())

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

    var streamHealth: StreamHealth {
        state.withLock { $0.streamHealth }
    }

    /// Replaces the simulated buffer-flow timestamps wholesale.
    func setStreamHealth(_ health: StreamHealth) {
        state.withLock { $0.streamHealth = health }
    }

    /// Simulates a buffer arriving now. `audible` also stamps it as non-zero.
    func simulateBuffer(audible: Bool) {
        let now = hostClockNanos()
        state.withLock {
            $0.streamHealth.lastBufferHostNanos = now
            if audible { $0.streamHealth.lastNonZeroHostNanos = now }
        }
    }

    var lastURL: URL? {
        state.withLock { $0.lastURL }
    }

    /// `stop()` calls that arrived while a `reconnect()` was running.
    var stopsDuringReconnect: Int {
        state.withLock { $0.stopsDuringReconnect }
    }

    /// Called at the start of each `reconnect()`, before its duration.
    /// Tests use it to see what else was running at that moment.
    var onReconnect: (@Sendable () -> Void)?

    /// Whether a `reconnect()` is running now.
    var isReconnecting: Bool {
        state.withLock { $0.reconnectInFlight }
    }

    /// `reconnect()` calls that arrived while another was running.
    var overlappingReconnects: Int {
        state.withLock { $0.overlappingReconnects }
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
        let (error, duration) = state.withLock { locked -> ((any Error)?, Duration?) in
            locked.reconnectCount += 1
            if locked.reconnectInFlight { locked.overlappingReconnects += 1 }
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
        onReconnect?()
        if let duration {
            // A detached task is not cancelled along with the caller.
            await Task.detached { try? await Task.sleep(for: duration) }.value
        }
        state.withLock { $0.reconnectInFlight = false }
        if let error { throw error }
    }
}
