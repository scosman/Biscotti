import CoreAudio
import Foundation

/// A pending one-shot timer from `SupervisorClock.schedule(after:_:)`.
struct SupervisorTimer {
    private let onCancel: @Sendable () -> Void

    init(onCancel: @escaping @Sendable () -> Void) {
        self.onCancel = onCancel
    }

    /// Stops the action from running if it has not run yet. Idempotent.
    func cancel() {
        onCancel()
    }
}

/// Time for the supervisor, on the same base as buffer host times.
///
/// Timers are scheduled synchronously rather than awaited with a `sleep`, so a
/// manual clock in tests knows every pending deadline the moment the
/// supervisor sets one and can fire it deterministically.
protocol SupervisorClock: Sendable {
    /// Host-clock nanoseconds, the base `TrackHealthProbe` records buffers in.
    func nowNanos() -> UInt64

    /// Runs `action` once after `delay`, unless the returned timer is
    /// cancelled first. `action` must be cheap and must not block.
    func schedule(after delay: Duration, _ action: @escaping @Sendable () -> Void) -> SupervisorTimer
}

/// The production clock. Host time does not advance while the Mac sleeps, so a
/// sleep never looks like a stall.
struct HostSupervisorClock: SupervisorClock {
    func nowNanos() -> UInt64 {
        AudioConvertHostTimeToNanos(AudioGetCurrentHostTime())
    }

    func schedule(after delay: Duration, _ action: @escaping @Sendable () -> Void) -> SupervisorTimer {
        let task = Task {
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            action()
        }
        return SupervisorTimer { task.cancel() }
    }
}

// Declared explicitly (not left to inference) so the test target, which sees
// these through `@testable import`, can rely on the conformances.

extension SupervisorTimer: Sendable {}
