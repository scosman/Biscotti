import Foundation
import Synchronization
import Testing
@testable import AudioCapture

/// `DeferredRelease` keeps a retired object alive until its delay has
/// passed, then drops it. `LiveMicCaptureEngine` retires every torn-down
/// AVAudioEngine through it, so a Core Audio callback already queued for
/// that engine does not find it freed.
@Suite("Deferred release")
struct DeferredReleaseTests {
    private final class Retired {}

    /// Collects scheduled releases; a test runs them to pass the delay.
    private final class ManualScheduler: Sendable {
        private let pending = Mutex<[(Duration, @Sendable () -> Void)]>([])

        var scheduler: DeferredRelease.Scheduler {
            { [self] delay, release in pending.withLock { $0.append((delay, release)) } }
        }

        var delays: [Duration] {
            pending.withLock { $0.map(\.0) }
        }

        func runAll() {
            let due = pending.withLock { all in
                defer { all.removeAll() }
                return all
            }
            for (_, release) in due {
                release()
            }
        }
    }

    @Test("a retired object stays alive until its delay has passed, then is released")
    func keepsAliveUntilDelay() {
        let scheduler = ManualScheduler()
        let holder = DeferredRelease(delay: .seconds(10), schedule: scheduler.scheduler)
        weak var weakObject: Retired?
        do {
            let object = Retired()
            weakObject = object
            holder.retire(object)
        }
        #expect(weakObject != nil, "held after the caller's last reference is gone")
        #expect(holder.heldCount == 1)
        #expect(scheduler.delays == [.seconds(10)])

        scheduler.runAll()
        #expect(weakObject == nil)
        #expect(holder.heldCount == 0)
    }

    @Test("each retired object is released by its own delay")
    func releasesEachIndependently() {
        let scheduler = ManualScheduler()
        let holder = DeferredRelease(delay: .seconds(10), schedule: scheduler.scheduler)
        weak var first: Retired?
        do {
            let object = Retired()
            first = object
            holder.retire(object)
        }
        scheduler.runAll()
        weak var second: Retired?
        do {
            let object = Retired()
            second = object
            holder.retire(object)
        }
        #expect(first == nil)
        #expect(second != nil)
        scheduler.runAll()
        #expect(second == nil)
    }

    @Test("the dispatch scheduler releases after the delay")
    func dispatchSchedulerReleases() async throws {
        let holder = DeferredRelease(delay: .milliseconds(50))
        holder.retire(Retired())
        #expect(holder.heldCount == 1)
        let deadline = ContinuousClock.now + .seconds(5)
        while holder.heldCount > 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(holder.heldCount == 0)
    }

    @Test("the mic engine retires torn-down engines for 10 s")
    func micEngineDelay() {
        #expect(LiveMicCaptureEngine.retiredEnginesDelay == .seconds(10))
    }
}
