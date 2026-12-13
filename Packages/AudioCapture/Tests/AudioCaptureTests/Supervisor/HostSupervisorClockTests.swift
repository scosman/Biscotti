import Testing
@testable import AudioCapture

@Suite("HostSupervisorClock")
struct HostSupervisorClockTests {
    @Test("now advances on the host clock")
    func nowAdvances() async throws {
        let clock = HostSupervisorClock()
        let first = clock.nowNanos()
        try await Task.sleep(for: .milliseconds(20))
        let second = clock.nowNanos()
        #expect(second >= first + 15_000_000)
    }

    @Test("a scheduled action runs once, after its delay")
    func scheduledActionRuns() async throws {
        let clock = HostSupervisorClock()
        let fired = TimeLog()
        let start = clock.nowNanos()
        _ = clock.schedule(after: .milliseconds(30)) { fired.append(clock.nowNanos()) }
        try await waitUntil { !fired.all.isEmpty }
        try await Task.sleep(for: .milliseconds(50))
        #expect(fired.all.count == 1)
        #expect((fired.all.first ?? 0) >= start + 25_000_000)
    }

    @Test("a cancelled timer never runs")
    func cancelledTimerNeverRuns() async throws {
        let clock = HostSupervisorClock()
        let fired = TimeLog()
        let timer = clock.schedule(after: .milliseconds(50)) { fired.append(clock.nowNanos()) }
        timer.cancel()
        try await Task.sleep(for: .milliseconds(200))
        #expect(fired.all.isEmpty)
    }
}
