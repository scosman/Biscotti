import AudioCapture
import Foundation
import MeetingCatalog
import Testing
@testable import MeetingDetection

// MARK: - ShortSleepClock

/// A clock whose sleeps of at most `immediateLimit` return at once and
/// whose longer sleeps park until cancelled. With the detector this runs
/// the 1 s active mic checks but never lets the 5 s mic-stop debounce
/// fire, so a test sees what the active checks alone do.
struct ShortSleepClock: Clock {
    typealias Duration = Swift.Duration

    struct Instant: InstantProtocol {
        var offset: Swift.Duration
        static var zero: Instant {
            Instant(offset: .zero)
        }

        func advanced(by duration: Swift.Duration) -> Instant {
            Instant(offset: offset + duration)
        }

        func duration(to other: Instant) -> Swift.Duration {
            other.offset - offset
        }

        static func < (lhs: Instant, rhs: Instant) -> Bool {
            lhs.offset < rhs.offset
        }
    }

    var immediateLimit: Swift.Duration = .seconds(1)

    /// Stands still, so a deadline's offset is the requested duration.
    var now: Instant {
        .zero
    }

    var minimumResolution: Swift.Duration {
        .zero
    }

    func sleep(until deadline: Instant, tolerance _: Swift.Duration?) async throws {
        try Task.checkCancellation()
        if deadline.offset <= immediateLimit {
            await Task.yield()
            return
        }
        while true {
            try await Task.sleep(for: .seconds(3600))
        }
    }
}

// MARK: - Active mic check tests

@Suite("MeetingDetection — Active Mic Checks")
@MainActor
struct ActiveMicCheckTests {
    private let catalog = FakeMeetingCatalog(
        // WebKit.GPU must be a known meeting app, as in the bundled
        // catalog; otherwise it is an ignored com.apple.* system service.
        meetingBundleIDs: ["com.apple.Safari", "com.apple.WebKit.GPU"],
        parentMapping: ["com.apple.WebKit.GPU": "com.apple.Safari"],
        displayNames: ["com.apple.Safari": "Safari"]
    )

    private let safariOnMic = [makeProcess(
        bundleID: "com.apple.WebKit.GPU",
        isRunningInput: true,
        isRunningOutput: true
    )]

    /// Safari's IO still runs (output), but its input is off.
    private let safariOffMic = [makeProcess(
        bundleID: "com.apple.WebKit.GPU",
        isRunningInput: false,
        isRunningOutput: true
    )]

    private func makeShortSleepDetector(source: FakeActivitySource) -> MeetingDetector {
        MeetingDetector(catalog: catalog, source: source, clock: AnyClock(ShortSleepClock()))
    }

    @Test("an active check finds a mic user that returns without a notification")
    func activeCheckFindsSilentReturn() async {
        let source = FakeActivitySource()
        let detector = makeShortSleepDetector(source: source)
        let collector = EventCollector()
        collector.start(from: detector)
        let diagnostics = DiagnosticCollector()
        diagnostics.start(from: detector)
        detector.start()

        source.emit(safariOnMic)
        await collector.settle()

        // The mic drops (notified), then input comes back with no
        // notification. Set before the detector can run, so the first
        // active check already sees it.
        source.emit(safariOffMic)
        source.setCurrentWithoutNotification(safariOnMic)
        var iteration = 0
        while !diagnostics.diagnostics.contains(where: Self.isDebounceCancelled), iteration < 500 {
            try? await Task.sleep(for: .milliseconds(10))
            iteration += 1
        }

        detector.stop()
        await collector.settle()
        collector.cancel()
        diagnostics.cancel()

        // The dropout is absorbed: no stop, no resume.
        #expect(!collector.events.contains(.allMicUsersStopped))
        #expect(!collector.events.contains(.micUsersResumed))
        #expect(diagnostics.diagnostics.contains(where: Self.isDebounceCancelled))
    }

    /// Waits until `.allMicUsersStopped` arrived (`.started` can arrive
    /// first, so a count-based wait is not enough).
    private static func waitForStop(_ collector: EventCollector) async {
        var iteration = 0
        while !collector.events.contains(.allMicUsersStopped), iteration < 500 {
            try? await Task.sleep(for: .milliseconds(10))
            iteration += 1
        }
    }

    private static func isDebounceCancelled(_ diagnostic: DetectionDiagnostic) -> Bool {
        if case .micStopDebounceCancelled = diagnostic { return true }
        return false
    }

    @Test("active checks stop after micStopDebounce + micStopConfirmWindow")
    func activeChecksAreBounded() async {
        let source = FakeActivitySource()
        let detector = makeShortSleepDetector(source: source)
        detector.start()

        source.emit(safariOnMic)
        try? await Task.sleep(for: .milliseconds(50))
        source.emit(safariOffMic)

        let expected = Int((detector.micStopDebounce + detector.micStopConfirmWindow) / detector.micActiveCheckInterval)
        var iteration = 0
        while source.currentSnapshotReads < expected, iteration < 500 {
            try? await Task.sleep(for: .milliseconds(10))
            iteration += 1
        }
        try? await Task.sleep(for: .milliseconds(100))

        // The debounce never fires with this clock, so every read is an
        // active check, and they stop at the bound.
        #expect(source.currentSnapshotReads == expected)
        detector.stop()
    }

    @Test("no active checks while mic users are present")
    func noActiveChecksWhileMicInUse() async {
        let source = FakeActivitySource()
        let detector = makeShortSleepDetector(source: source)
        detector.start()

        source.emit(safariOnMic)
        source.emit(safariOnMic)
        try? await Task.sleep(for: .milliseconds(100))

        #expect(source.currentSnapshotReads == 0)
        detector.stop()
    }

    @Test("the debounce reads the state again before it emits allMicUsersStopped")
    func debounceConfirmsBeforeEmitting() async {
        let source = FakeActivitySource()
        // GateClock: nothing runs until open(), then all sleeps are
        // immediate, so the final check sees the silent return.
        let clock = GateClock()
        let detector = makeGateDetector(clock: clock, catalog: catalog, source: source)
        let collector = EventCollector()
        collector.start(from: detector)
        detector.start()

        source.emit(safariOnMic)
        await collector.settle()
        source.emit(safariOffMic)
        await collector.settle()
        source.setCurrentWithoutNotification(safariOnMic)
        clock.open()
        await collector.settle()
        await collector.settle()

        detector.stop()
        await collector.settle()
        collector.cancel()

        #expect(!collector.events.contains(.allMicUsersStopped))
    }

    @Test("confirmMicUsersStopped finds a silent return and emits micUsersResumed")
    func confirmFindsSilentReturn() async {
        let source = FakeActivitySource()
        let detector = makeImmediateDetector(catalog: catalog, source: source)
        let collector = EventCollector()
        collector.start(from: detector)
        detector.start()

        source.emit(safariOnMic)
        await collector.settle()
        source.emit(safariOffMic)
        await Self.waitForStop(collector)
        #expect(collector.events.contains(.allMicUsersStopped))

        source.setCurrentWithoutNotification(safariOnMic)
        let stopped = await detector.confirmMicUsersStopped()
        await collector.settle()

        detector.stop()
        await collector.settle()
        collector.cancel()

        #expect(stopped == false)
        #expect(collector.events.count(where: { $0 == .micUsersResumed }) == 1)
    }

    @Test("confirmMicUsersStopped returns true while the mic stays unused")
    func confirmWhenStillStopped() async {
        let source = FakeActivitySource()
        let detector = makeImmediateDetector(catalog: catalog, source: source)
        let collector = EventCollector()
        collector.start(from: detector)
        detector.start()

        source.emit(safariOnMic)
        await collector.settle()
        source.emit(safariOffMic)
        await Self.waitForStop(collector)

        let stopped = await detector.confirmMicUsersStopped()
        await collector.settle()

        detector.stop()
        await collector.settle()
        collector.cancel()

        #expect(stopped == true)
        #expect(!collector.events.contains(.micUsersResumed))
    }

    @Test("confirmMicUsersStopped returns true when the detector is not running")
    func confirmWhenNotRunning() async {
        let source = FakeActivitySource()
        source.setCurrentWithoutNotification(safariOnMic)
        let detector = makeImmediateDetector(catalog: catalog, source: source)

        #expect(await detector.confirmMicUsersStopped() == true)
        #expect(source.currentSnapshotReads == 0)
    }
}
