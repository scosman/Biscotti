import Foundation

/// Keeps retired objects alive for a fixed time, then releases them.
///
/// For audio objects that Core Audio can still call into after we are done
/// with them: a callback already queued for an object must not find it freed.
final class DeferredRelease: @unchecked Sendable {
    /// Runs `release` once `delay` has passed. Tests replace it.
    typealias Scheduler = @Sendable (_ delay: Duration, _ release: @escaping @Sendable () -> Void) -> Void

    private let delay: Duration
    private let schedule: Scheduler
    private let lock = NSLock()
    private var held: [Int: AnyObject] = [:]
    private var nextKey = 0

    init(delay: Duration, schedule: @escaping Scheduler = DeferredRelease.dispatchAfter) {
        self.delay = delay
        self.schedule = schedule
    }

    /// Holds `object` for `delay`; the last reference is then dropped.
    func retire(_ object: AnyObject) {
        let key = lock.withLock {
            nextKey += 1
            held[nextKey] = object
            return nextKey
        }
        schedule(delay) { [self] in
            let released = lock.withLock { held.removeValue(forKey: key) }
            // Dropped here, outside the lock: a deinit may take time.
            _ = released
        }
    }

    /// Objects currently held. For tests.
    var heldCount: Int {
        lock.withLock { held.count }
    }

    private static let releaseQueue = DispatchQueue(label: "net.scosman.biscotti.deferred-release")

    static let dispatchAfter: Scheduler = { delay, release in
        let (seconds, attoseconds) = delay.components
        let nanoseconds = Int(seconds) * 1_000_000_000 + Int(attoseconds / 1_000_000_000)
        releaseQueue.asyncAfter(deadline: .now() + .nanoseconds(nanoseconds), execute: release)
    }
}
