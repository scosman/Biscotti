import CoreAudio
import Testing
@testable import AudioCapture

@Suite("AudioActivityMonitor")
struct AudioActivityMonitorTests {
    // MARK: - Helpers

    private func makeProcess(
        id: AudioObjectID,
        bundleID: String? = "com.test.app",
        pid: pid_t = 1,
        isRunningInput: Bool = false,
        isRunningOutput: Bool = false
    ) -> AudioProcess {
        AudioProcess(
            id: id, bundleID: bundleID, pid: pid,
            isRunningInput: isRunningInput, isRunningOutput: isRunningOutput
        )
    }

    /// A monitor whose waits between registrations go to `sleeper`.
    private func makeMonitor(
        _ source: FakeProcessActivitySource,
        sleeper: RecordingSleeper
    ) -> AudioActivityMonitor {
        AudioActivityMonitor(source: source, sleepBeforeRetry: { try await sleeper.sleep(for: $0) })
    }

    /// Collects the next value from an AsyncStream, recording a test issue if
    /// it takes longer than `timeout`.
    ///
    /// Note: this checks the deadline *after* `iterator.next()` returns, so it
    /// relies on the Fake resolving values promptly. A true pre-emptive timeout
    /// would require capturing the `inout` iterator in a `@Sendable` task-group
    /// closure, which Swift concurrency disallows. If the source never yields,
    /// the test will hang rather than fail — this matches the pattern used by
    /// other test suites in this package (e.g. RouteChangeTests).
    private func nextValue<T>(
        from iterator: inout AsyncStream<T>.Iterator,
        timeout: Duration = .seconds(2)
    ) async throws -> T? {
        let deadline = ContinuousClock.now + timeout
        let value = await iterator.next()
        if ContinuousClock.now > deadline {
            Issue.record("nextValue timed out after \(timeout)")
            return nil
        }
        return value
    }

    // MARK: - Tests

    @Test("subscribing emits the current process list immediately")
    func initialSnapshot() async throws {
        let fake = FakeProcessActivitySource()
        let processes = [makeProcess(id: 1), makeProcess(id: 2)]
        fake.setProcesses(processes)

        let monitor = AudioActivityMonitor(source: fake)
        let stream = await monitor.activityStream()
        var iterator = stream.makeAsyncIterator()

        let snapshot = try await nextValue(from: &iterator)
        #expect(snapshot == processes)
    }

    @Test("adding/removing processes emits updated snapshot")
    func processListChange() async throws {
        let fake = FakeProcessActivitySource()
        let initial = [makeProcess(id: 1)]
        fake.setProcesses(initial)

        let monitor = AudioActivityMonitor(source: fake)
        let stream = await monitor.activityStream()
        var iterator = stream.makeAsyncIterator()
        try await fake.waitUntilReady()

        // Consume initial snapshot.
        _ = try await nextValue(from: &iterator)

        // Change process list and notify.
        let updated = [makeProcess(id: 1), makeProcess(id: 2)]
        fake.setProcesses(updated)
        fake.sendChange()

        let snapshot = try await nextValue(from: &iterator)
        #expect(snapshot == updated)
    }

    @Test("changing IO state of a process emits updated snapshot")
    func runningStateChange() async throws {
        let fake = FakeProcessActivitySource()
        let initial = [makeProcess(id: 1, isRunningInput: false, isRunningOutput: false)]
        fake.setProcesses(initial)

        let monitor = AudioActivityMonitor(source: fake)
        let stream = await monitor.activityStream()
        var iterator = stream.makeAsyncIterator()
        try await fake.waitUntilReady()

        // Consume initial snapshot.
        _ = try await nextValue(from: &iterator)

        // Same process, different running state.
        let updated = [makeProcess(id: 1, isRunningInput: true, isRunningOutput: true)]
        fake.setProcesses(updated)
        fake.sendChange()

        let snapshot = try await nextValue(from: &iterator)
        #expect(snapshot == updated)
        #expect(snapshot?.first?.isRunningInput == true)
        #expect(snapshot?.first?.isRunningOutput == true)
    }

    @Test("change notification with identical snapshot does not yield")
    func noEmissionWhenUnchanged() async throws {
        let fake = FakeProcessActivitySource()
        let processes = [makeProcess(id: 1)]
        fake.setProcesses(processes)

        let monitor = AudioActivityMonitor(source: fake)
        let stream = await monitor.activityStream()
        var iterator = stream.makeAsyncIterator()
        try await fake.waitUntilReady()

        // Consume initial snapshot.
        _ = try await nextValue(from: &iterator)

        // Send change but don't alter the process list.
        fake.sendChange()

        // Next change should be a real change, not the no-op above.
        let different = [makeProcess(id: 1), makeProcess(id: 3)]
        fake.setProcesses(different)
        fake.sendChange()

        let snapshot = try await nextValue(from: &iterator)
        #expect(snapshot == different)
    }

    @Test("two streams both receive the same events")
    func multipleConsumers() async throws {
        let fake = FakeProcessActivitySource()
        let initial = [makeProcess(id: 1)]
        fake.setProcesses(initial)

        let monitor = AudioActivityMonitor(source: fake)
        let stream1 = await monitor.activityStream()
        let stream2 = await monitor.activityStream()
        var iter1 = stream1.makeAsyncIterator()
        var iter2 = stream2.makeAsyncIterator()
        try await fake.waitUntilReady()

        // Both get initial snapshot.
        let snap1 = try await nextValue(from: &iter1)
        let snap2 = try await nextValue(from: &iter2)
        #expect(snap1 == initial)
        #expect(snap2 == initial)

        // Both get update.
        let updated = [makeProcess(id: 1), makeProcess(id: 2)]
        fake.setProcesses(updated)
        fake.sendChange()

        let upd1 = try await nextValue(from: &iter1)
        let upd2 = try await nextValue(from: &iter2)
        #expect(upd1 == updated)
        #expect(upd2 == updated)
    }

    @Test("notifications that stop are registered again and keep the stream going")
    func notificationsReRegister() async throws {
        // Core Audio's notifications can stop for good (a coreaudiod
        // restart, or a registration that failed). The stream must not end,
        // or calls go undetected until relaunch.
        let fake = FakeProcessActivitySource()
        fake.setProcesses([makeProcess(id: 1)])
        let monitor = makeMonitor(fake, sleeper: RecordingSleeper())
        let stream = await monitor.activityStream()
        var iterator = stream.makeAsyncIterator()
        try await fake.waitUntilReady()
        _ = try await nextValue(from: &iterator)

        fake.finish()
        try await waitUntil { fake.registrationCount == 2 }
        let calling = [makeProcess(id: 1, isRunningInput: true)]
        fake.setProcesses(calling)
        fake.sendChange()

        let snapshot = try await nextValue(from: &iterator)
        #expect(snapshot == calling)
    }

    @Test("retries back off while registrations fail and start over once one delivers")
    func retryBackoff() async throws {
        let fake = FakeProcessActivitySource()
        let sleeper = RecordingSleeper()
        let monitor = makeMonitor(fake, sleeper: sleeper)
        let stream = await monitor.activityStream()
        let consumer = Task { for await _ in stream {} }
        defer { consumer.cancel() }
        try await fake.waitUntilReady()

        // The first registration stops without delivering anything, then six
        // more fail; the eighth stays up.
        fake.failNextRegistrations(6)
        fake.finish()
        try await waitUntil { fake.registrationCount == 8 }
        let backedOff: [Duration] = [
            .seconds(30), .seconds(60), .seconds(120), .seconds(240), .seconds(480), .seconds(600), .seconds(600)
        ]
        #expect(sleeper.requested == backedOff)

        // The eighth delivers a change and then stops (e.g. coreaudiod
        // restarted): it worked, so the wait starts over.
        fake.sendChange()
        fake.finish()
        try await waitUntil { fake.registrationCount == 9 }
        #expect(sleeper.requested.last == .seconds(15))
    }

    @Test("the last consumer leaving during a wait between registrations stops the retries")
    func lastConsumerLeavingStopsRetries() async throws {
        let fake = FakeProcessActivitySource()
        let sleeper = RecordingSleeper(blocks: true)
        let monitor = makeMonitor(fake, sleeper: sleeper)
        let stream = await monitor.activityStream()
        let consumer = Task { for await _ in stream {} }
        try await fake.waitUntilReady()

        fake.finish()
        try await waitUntil { sleeper.requested.count == 1 }
        consumer.cancel()
        try await waitUntil { sleeper.cancelledCount == 1 }

        // Give a wrongly-continuing loop time to register again.
        try await Task.sleep(for: .milliseconds(50))
        #expect(fake.registrationCount == 1)
    }

    @Test("releasing the monitor ends the source's stream and the consumer's stream")
    func releasingMonitorEndsStreams() async throws {
        let fake = FakeProcessActivitySource()
        var monitor: AudioActivityMonitor? = AudioActivityMonitor(source: fake)
        let stream = await monitor?.activityStream()
        var iterator = try #require(stream).makeAsyncIterator()
        _ = try await nextValue(from: &iterator)
        try await fake.waitUntilReady()

        monitor = nil
        try await waitUntil { fake.terminationCount == 1 }
        let next = await iterator.next()
        #expect(next == nil)
        #expect(fake.registrationCount == 1)
    }
}
