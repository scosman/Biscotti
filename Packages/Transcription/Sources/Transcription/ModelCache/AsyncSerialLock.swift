import Synchronization

/// A first-in, first-out lock for async code: one holder at a time, waiters
/// resume in arrival order.
///
/// An actor is re-entered at every `await`, so actor isolation alone does not
/// stop two calls from interleaving their model downloads, repairs and loads.
/// Holders call ``acquire()`` then `defer { release() }`, so the lock is freed
/// however the holder exits (including by throwing or being cancelled), and a
/// failed or cancelled holder never fails the next one.
///
/// Waiting is not cancellable: a waiter whose task is cancelled still waits
/// its turn. A caller that should stop when cancelled checks
/// `Task.checkCancellation()` once it holds the lock.
final class AsyncSerialLock: Sendable {
    private struct State {
        var isHeld = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    /// Waits until every earlier holder has released, then holds the lock.
    func acquire() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let acquired = state.withLock { current in
                guard current.isHeld else {
                    current.isHeld = true
                    return true
                }
                current.waiters.append(continuation)
                return false
            }
            if acquired {
                continuation.resume()
            }
        }
    }

    /// How many callers are waiting for the lock (not counting the holder).
    var waiterCount: Int {
        state.withLock { $0.waiters.count }
    }

    /// Hands the lock to the next waiter, or frees it if none is waiting.
    func release() {
        let next = state.withLock { current -> CheckedContinuation<Void, Never>? in
            guard !current.waiters.isEmpty else {
                current.isHeld = false
                return nil
            }
            return current.waiters.removeFirst()
        }
        next?.resume()
    }
}
