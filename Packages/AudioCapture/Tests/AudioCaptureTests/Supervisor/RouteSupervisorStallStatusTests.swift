import Testing
@testable import AudioCapture

/// How a stall shows in the status. Times in comments are seconds since
/// `start()`; ticks fall on whole seconds.
@Suite("RouteSupervisor stall status")
struct RouteSupervisorStallStatusTests {
    private typealias Harness = SupervisorHarness

    @Test("a stalled track shows no…Audio from the check that finds the stall until audio returns")
    func stallRaisesNoAudio() async {
        let harness = await Harness.started()
        harness.signal[.mic] = .noBuffers
        await harness.advance(.milliseconds(3900))
        #expect(harness.statuses.all.isEmpty)

        await harness.advance(.milliseconds(100)) // 4.0: stalled, rebuilt
        let down = PipelineStatus(state: .reconnecting, warnings: .noMicAudio)
        #expect(harness.mic.reconnectModes == [.rebuild])
        #expect(harness.statuses.all == [down])

        await harness.advance(.seconds(4)) // 8.0: no audio after the rebuild either
        #expect(harness.statuses.all == [down])

        harness.signal[.mic] = .sound
        await harness.advance(.seconds(2)) // audio from 8.0 recovers the track at the 8.3 retry check
        #expect(harness.statuses.all == [down, PipelineStatus()])
        #expect(harness.mic.reconnectModes == [.rebuild])
    }

    @Test("when both tracks stall, both warnings are raised together and never blink")
    func bothStallNoBlink() async {
        let harness = await Harness.started()
        harness.signal = [.mic: .noBuffers, .system: .noBuffers]
        await harness.advance(.seconds(10))
        let down = PipelineStatus(state: .reconnecting, warnings: [.noMicAudio, .noSystemAudio])
        #expect(harness.statuses.all == [down])
        #expect(harness.mic.reconnectCount == 2)
        #expect(harness.system.reconnectCount == 2)

        harness.signal = [.mic: .sound, .system: .sound]
        await harness.advance(.seconds(2))
        #expect(harness.statuses.all == [down, PipelineStatus()])
    }
}
