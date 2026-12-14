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

    /// An AirPods connect: the system reconnects first and its audio returns
    /// at once; the mic reconnect then blocks the loop for longer than
    /// `noAudioWhileReconnecting` (7.7 s on hardware). The system track is
    /// recovered before the status is published, so `noSystemAudio` never
    /// shows.
    @Test("a long mic reconnect shows no noSystemAudio when the system audio came back")
    func longMicAttemptNoFalseSystemWarning() async {
        let harness = await Harness.started()
        harness.mic.setReconnectHangs(true)
        await harness.fire(Harness.outputChanged)
        await harness.fire(Harness.inputChanged)
        await harness.advance(.milliseconds(300)) // 0.3: system reconnected, mic attempt held
        #expect(harness.system.reconnectCount == 1)
        #expect(harness.mic.isReconnectHanging)

        await harness.advance(.seconds(8)) // system audio flows throughout
        harness.mic.setReconnectHangs(false)
        harness.mic.releaseHangingReconnect()
        await harness.settle()
        await harness.advance(.seconds(2)) // mic audio after its reconnect recovers it

        #expect(!harness.statuses.all.contains { $0.warnings.contains(.noSystemAudio) })
        #expect(harness.statuses.latest == PipelineStatus())
    }

    /// The same, with no system audio after its reconnect: the warning must
    /// still show when the mic attempt returns.
    @Test("a long mic reconnect still shows noSystemAudio when the system audio did not come back")
    func longMicAttemptRealSystemWarning() async {
        let harness = await Harness.started()
        harness.mic.setReconnectHangs(true)
        await harness.fire(Harness.outputChanged)
        await harness.fire(Harness.inputChanged)
        await harness.advance(.milliseconds(300))
        #expect(harness.system.reconnectCount == 1)
        #expect(harness.mic.isReconnectHanging)

        harness.signal[.system] = .noBuffers
        await harness.advance(.seconds(8))
        harness.mic.setReconnectHangs(false)
        harness.mic.releaseHangingReconnect()
        await harness.settle()

        #expect(harness.statuses.latest.warnings.contains(.noSystemAudio))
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
