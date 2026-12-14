import Testing
@testable import AudioCapture

private struct ReconnectFailed: Error {}

/// Failures, retries, status, listeners and stop. Times in comments are
/// seconds since `start()`; ticks fall on whole seconds, the debounce is 0.3 s.
@Suite("RouteSupervisor recovery")
struct RouteSupervisorRecoveryTests {
    private typealias Harness = SupervisorHarness

    // MARK: - Failures and retries

    @Test("ten failures then success: retries after 0.3, 0.3, then every 2 s; the mic keeps being checked")
    func retriesUntilSuccess() async {
        let harness = await Harness.started()
        harness.system.setTransientReconnectError(ReconnectFailed(), failureCount: 10)
        await harness.fire(Harness.outputChanged)
        await harness.advance(.seconds(5))
        #expect(harness.statuses.latest == PipelineStatus(state: .reconnecting, warnings: .noSystemAudio))

        harness.switchInput(to: DeviceFacts(id: 11, nominalRate: 48000))
        await harness.advance(.seconds(15))

        #expect(harness.system.reconnectCount == 11)
        #expect(harness.systemReconnectTimes.gapsInSeconds == [0.3, 0.3] + Array(repeating: 2.0, count: 8))
        #expect(harness.system.reconnectModes == [.followRoute] + Array(repeating: ReconnectMode.rebuild, count: 10))
        #expect(harness.mic.reconnectModes == [.followRoute])
        #expect(harness.statuses.latest == PipelineStatus())
    }

    @Test("a poke while waiting to retry attempts after the debounce, not at the scheduled retry")
    func pokeCutsRetryWait() async {
        let harness = await Harness.started()
        harness.system.setReconnectError(ReconnectFailed())
        await harness.fire(Harness.outputChanged)
        await harness.advance(.milliseconds(1200))
        #expect(harness.system.reconnectCount == 3) // 0.3, 0.6, 0.9; next due at 2.9

        await harness.fire(Harness.plain)
        await harness.advance(.milliseconds(300))
        #expect(harness.system.reconnectCount == 4)
        #expect(harness.systemReconnectTimes.gapsInSeconds.last == 0.6)
    }

    @Test("a retry that falls due during the other track's attempt runs as soon as that attempt returns")
    func overdueRetryWakesAtOnce() async {
        let harness = await Harness.started()
        harness.system.setReconnectError(ReconnectFailed())
        harness.mic.setReconnectHangs(true)
        await harness.fire(Harness.forceReconnect)
        await harness.advance(.milliseconds(300)) // 0.3: system fails (retry due 0.6); the mic's attempt hangs
        #expect(harness.system.reconnectCount == 1)
        #expect(harness.mic.isReconnectHanging)

        await harness.advance(.milliseconds(500)) // 0.8: the mic's attempt is still running
        harness.mic.setReconnectHangs(false)
        harness.mic.releaseHangingReconnect()
        await harness.settle()
        await harness.advance(.milliseconds(100)) // before the 1.0 tick

        #expect(harness.system.reconnectCount == 2)
        #expect(harness.systemReconnectTimes.gapsInSeconds == [0.5])
    }

    @Test("an attempt that returns without audio for 3 s counts as failed; audio then recovers the track")
    func noAudioAfterReconnect() async {
        let harness = Harness()
        harness.signal[.system] = .noBuffers
        await harness.start()
        await harness.fire(Harness.outputChanged)
        await harness.advance(.milliseconds(3900))
        #expect(harness.system.reconnectCount == 1)
        #expect(harness.statuses.latest == PipelineStatus(state: .reconnecting, warnings: []))

        await harness.advance(.milliseconds(100)) // 4.0: 3.7 s without audio
        #expect(harness.statuses.latest == PipelineStatus(state: .reconnecting, warnings: .noSystemAudio))

        await harness.advance(.milliseconds(300)) // retry at 4.3
        #expect(harness.system.reconnectModes == [.followRoute, .rebuild])
        #expect(harness.statuses.latest == PipelineStatus(state: .reconnecting, warnings: .noSystemAudio))

        harness.signal[.system] = .sound
        await harness.advance(.seconds(1))
        #expect(harness.statuses.latest == PipelineStatus())
        #expect(harness.system.reconnectCount == 2)
        #expect(harness.statuses.all == [
            PipelineStatus(state: .reconnecting),
            PipelineStatus(state: .reconnecting, warnings: .noSystemAudio),
            PipelineStatus()
        ])
    }

    @Test("audio that resumes while waiting to retry after a no-audio failure recovers the track without the retry")
    func audioResumesDuringRetryWait() async {
        let harness = Harness()
        harness.signal[.system] = .noBuffers
        await harness.start()
        await harness.fire(Harness.outputChanged)
        await harness.advance(.seconds(4)) // 0.3: reconnect returns; 4.0: no audio, retry due at 4.3
        #expect(harness.system.reconnectCount == 1)
        #expect(harness.statuses.latest == PipelineStatus(state: .reconnecting, warnings: .noSystemAudio))

        harness.signal[.system] = .sound // from 4.0
        await harness.advance(.milliseconds(500)) // 4.3: the retry check finds the audio
        #expect(harness.system.reconnectCount == 1)
        #expect(harness.statuses.latest == PipelineStatus())

        await harness.advance(.seconds(3))
        #expect(harness.system.reconnectCount == 1)
    }

    // MARK: - Status

    @Test("an ordinary switch is reconnecting, then recording, with no warning, each published once")
    func ordinarySwitchStatus() async {
        let harness = await Harness.started()
        await harness.fire(Harness.inputChanged)
        await harness.advance(.seconds(2))
        #expect(harness.statuses.all == [PipelineStatus(state: .reconnecting), PipelineStatus()])
    }

    // MARK: - Listeners

    @Test("listeners start once, and are re-registered at a check while any is missing")
    func listenerRegistration() async {
        let harness = await Harness.started()
        #expect(harness.source.startCount == 1)
        harness.source.hasMissingListeners = true
        await harness.advance(.seconds(1))
        #expect(harness.source.reregisterCount == 1)
        harness.source.hasMissingListeners = false
        await harness.advance(.seconds(2))
        #expect(harness.source.reregisterCount == 1)
    }

    // MARK: - Stop

    @Test("stop during the debounce: no attempt afterwards")
    func stopDuringDebounce() async {
        let harness = await Harness.started()
        await harness.fire(Harness.inputChanged)
        await harness.advance(.milliseconds(100))
        await harness.supervisor.stop()
        await harness.advance(.seconds(2))
        #expect(harness.mic.reconnectCount == 0)
        #expect(harness.source.stopCount == 1)
        #expect(harness.statuses.all.isEmpty)
        #expect(harness.clock.pendingTimerCount == 0)
    }

    @Test("stop during a retry wait: no attempt afterwards, status reset")
    func stopDuringRetryWait() async {
        let harness = await Harness.started()
        harness.system.setReconnectError(ReconnectFailed())
        await harness.fire(Harness.outputChanged)
        await harness.advance(.milliseconds(400))
        #expect(harness.system.reconnectCount == 1)
        #expect(harness.statuses.latest == PipelineStatus(state: .reconnecting, warnings: .noSystemAudio))

        await harness.supervisor.stop()
        await harness.advance(.seconds(5))
        #expect(harness.system.reconnectCount == 1)
        #expect(harness.statuses.latest == PipelineStatus())
        #expect(harness.source.stopCount == 1)
        #expect(harness.clock.pendingTimerCount == 0)
    }

    @Test("stop during a hanging attempt cancels it and returns")
    func stopDuringAttempt() async {
        let harness = await Harness.started()
        harness.mic.setReconnectHangs(true)
        await harness.fire(Harness.inputChanged)
        await harness.advance(.milliseconds(300))
        #expect(harness.mic.isReconnectHanging)

        await harness.supervisor.stop()
        #expect(!harness.mic.isReconnectHanging)
        await harness.advance(.seconds(5))
        #expect(harness.mic.reconnectCount == 1)
        #expect(harness.statuses.latest == PipelineStatus())
        #expect(harness.source.stopCount == 1)
    }

    @Test("stop while waiting for audio after an attempt: no retry afterwards")
    func stopDuringGrace() async {
        let harness = Harness()
        harness.signal[.system] = .noBuffers
        await harness.start()
        await harness.fire(Harness.outputChanged)
        await harness.advance(.seconds(1))
        await harness.supervisor.stop()
        await harness.advance(.seconds(5))
        #expect(harness.system.reconnectCount == 1)
        #expect(harness.statuses.latest == PipelineStatus())
        #expect(harness.source.stopCount == 1)
    }

    @Test("stop is idempotent")
    func stopTwice() async {
        let harness = await Harness.started()
        await harness.supervisor.stop()
        await harness.supervisor.stop()
        #expect(harness.source.stopCount == 1)
    }

    @Test("pokes before start and after stop are ignored")
    func pokesOutsideRecordingIgnored() async {
        let harness = Harness()
        harness.supervisor.poke(Harness.inputChanged)
        #expect(harness.supervisor.pendingEventCount == 0)
        await harness.start()
        await harness.advance(.seconds(2))
        #expect(harness.mic.reconnectCount == 0)

        await harness.supervisor.stop()
        harness.supervisor.poke(Harness.inputChanged)
        #expect(harness.supervisor.pendingEventCount == 0)
        await harness.advance(.seconds(2))
        #expect(harness.mic.reconnectCount == 0)
    }

    @Test("a supervisor stopped before it starts never registers listeners")
    func stopBeforeStart() async {
        let harness = Harness()
        await harness.supervisor.stop()
        await harness.supervisor.start()
        #expect(harness.source.startCount == 0)
        #expect(harness.source.stopCount == 0)
    }
}
