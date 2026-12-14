import Synchronization
@testable import AudioCapture

/// A `SupervisorClock` that only moves when a test advances it. Timers fire
/// synchronously inside `advance(by:settle:)`, in deadline order, with the
/// time set to each timer's deadline.
final class ManualSupervisorClock: SupervisorClock {
    private struct PendingTimer {
        let id: Int
        let deadline: UInt64
        let action: @Sendable () -> Void
    }

    private struct State {
        var now: UInt64
        var nextID = 0
        var timers: [PendingTimer] = []
    }

    private let state: Mutex<State>

    init(startNanos: UInt64 = 1_000_000_000_000) {
        state = Mutex(State(now: startNanos))
    }

    func nowNanos() -> UInt64 {
        state.withLock { $0.now }
    }

    func schedule(after delay: Duration, _ action: @escaping @Sendable () -> Void) -> SupervisorTimer {
        let id = state.withLock { locked in
            locked.nextID += 1
            locked.timers.append(PendingTimer(id: locked.nextID, deadline: locked.now + delay.wholeNanoseconds, action: action))
            return locked.nextID
        }
        return SupervisorTimer { [weak self] in
            self?.state.withLock { $0.timers.removeAll { $0.id == id } }
        }
    }

    /// Timers not yet fired or cancelled.
    var pendingTimerCount: Int {
        state.withLock { $0.timers.count }
    }

    /// Moves time forward by `duration`. Each due timer fires at its own
    /// deadline, then `settle` runs so its effects land before time moves on.
    /// Timers scheduled while settling fire too if they fall due in time.
    func advance(by duration: Duration, settle: () async -> Void) async {
        let target = nowNanos() + duration.wholeNanoseconds
        while true {
            let due = state.withLock { locked -> PendingTimer? in
                let candidates = locked.timers.filter { $0.deadline <= target }
                guard let next = candidates.min(by: { ($0.deadline, $0.id) < ($1.deadline, $1.id) }) else {
                    locked.now = target
                    return nil
                }
                locked.timers.removeAll { $0.id == next.id }
                locked.now = max(locked.now, next.deadline)
                return next
            }
            guard let due else { break }
            due.action()
            await settle()
        }
        await settle()
    }
}
