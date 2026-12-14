import Testing
@testable import AudioCapture

/// Pokes, modes, and snapshot and health decisions. Times in comments are
/// seconds since `start()`; ticks fall on whole seconds, the debounce is 0.3 s.
@Suite("RouteSupervisor")
struct RouteSupervisorTests {
    private typealias Harness = SupervisorHarness

    // MARK: - Pokes and the debounce

    @Test("pokes closer together than the debounce collapse into one reconnect per engine")
    func burstCollapses() async {
        let harness = await Harness.started()
        for poke in [Harness.inputChanged, Harness.outputChanged, Harness.inputChanged, Harness.outputChanged] {
            await harness.fire(poke)
            await harness.advance(.milliseconds(200))
        }
        // 0.8: the last poke (0.6) is still settling.
        #expect(harness.mic.reconnectCount == 0)
        #expect(harness.system.reconnectCount == 0)

        await harness.advance(.milliseconds(100))
        #expect(harness.mic.reconnectModes == [.followRoute])
        #expect(harness.system.reconnectModes == [.followRoute])

        await harness.advance(.seconds(3))
        #expect(harness.mic.reconnectCount == 1)
        #expect(harness.system.reconnectCount == 1)
    }

    @Test("a tick while a debounce is pending does not check")
    func tickWaitsForDebounce() async {
        var timing = SupervisorTiming()
        timing.debounce = .milliseconds(1500)
        let harness = await Harness.started(timing: timing)
        harness.switchInput(to: DeviceFacts(id: 11, nominalRate: 48000))
        await harness.advance(.milliseconds(500))
        await harness.fire(Harness.plain)

        await harness.advance(.milliseconds(1400))
        #expect(harness.mic.reconnectCount == 0) // the 1.0 tick was skipped

        await harness.advance(.milliseconds(100))
        #expect(harness.mic.reconnectModes == [.followRoute])
    }

    @Test("a plain poke with nothing changed reconnects nothing")
    func plainPokeKeeps() async {
        let harness = await Harness.started()
        await harness.fire(Harness.plain)
        await harness.advance(.seconds(2))
        #expect(harness.mic.reconnectCount == 0)
        #expect(harness.system.reconnectCount == 0)
        #expect(harness.reader.readCount >= 2)
        #expect(harness.reader.lastTap == Harness.tapID)
        #expect(harness.statuses.all.isEmpty)
    }

    @Test("a rebuild poke during an attempt gives another attempt after it")
    func rebuildPokeDuringAttempt() async {
        let harness = await Harness.started()
        harness.mic.setReconnectHangs(true)
        await harness.fire(Harness.inputChanged)
        await harness.advance(.milliseconds(300))
        #expect(harness.mic.isReconnectHanging)

        await harness.fire(Harness.forceReconnect)
        harness.mic.setReconnectHangs(false)
        harness.mic.releaseHangingReconnect()
        await harness.settle()
        #expect(harness.mic.reconnectCount == 1)

        await harness.advance(.milliseconds(300))
        #expect(harness.mic.reconnectModes == [.followRoute, .rebuild])
        #expect(harness.system.reconnectModes == [.rebuild])
    }

    // MARK: - Modes

    @Test("a default-input change follows the route on the mic only")
    func inputChangeMode() async {
        let harness = await Harness.started()
        await harness.fire(Harness.inputChanged)
        await harness.advance(.milliseconds(300))
        #expect(harness.mic.reconnectModes == [.followRoute])
        #expect(harness.system.reconnectModes.isEmpty)
    }

    @Test("a default-output change follows the route on the system engine only")
    func outputChangeMode() async {
        let harness = await Harness.started()
        await harness.fire(Harness.outputChanged)
        await harness.advance(.milliseconds(300))
        #expect(harness.system.reconnectModes == [.followRoute])
        #expect(harness.mic.reconnectModes.isEmpty)
    }

    @Test("a coreaudiod restart rebuilds both engines and re-registers the listeners once")
    func serviceRestart() async {
        let harness = await Harness.started()
        await harness.fire(Harness.serviceRestarted)
        #expect(harness.source.reregisterCount == 1)
        await harness.advance(.milliseconds(300))
        #expect(harness.mic.reconnectModes == [.rebuild])
        #expect(harness.system.reconnectModes == [.rebuild])
        await harness.advance(.seconds(3))
        #expect(harness.source.reregisterCount == 1)
    }

    @Test("Force Reconnect rebuilds both engines, the system engine first")
    func forceReconnectOrder() async {
        let harness = await Harness.started()
        harness.system.setReconnectHangs(true)
        await harness.fire(Harness.forceReconnect)
        await harness.advance(.milliseconds(300))
        #expect(harness.system.isReconnectHanging)
        #expect(harness.mic.reconnectCount == 0)

        harness.system.setReconnectHangs(false)
        harness.system.releaseHangingReconnect()
        await harness.settle()
        #expect(harness.system.reconnectModes == [.rebuild])
        #expect(harness.mic.reconnectModes == [.rebuild])
    }

    // MARK: - Snapshot and health

    @Test("a switched default input found by the tick follows the route once")
    func deviceSwitchedWithoutPoke() async {
        let harness = await Harness.started()
        harness.switchInput(to: DeviceFacts(id: 11, nominalRate: 48000))
        await harness.advance(.seconds(1))
        #expect(harness.mic.reconnectModes == [.followRoute])
        await harness.advance(.seconds(3))
        #expect(harness.mic.reconnectCount == 1)
        #expect(harness.system.reconnectCount == 0)
    }

    @Test("an output nominal-rate change rebuilds the system engine once")
    func outputRateChange() async {
        let harness = await Harness.started()
        harness.switchOutput(to: DeviceFacts(id: 20, nominalRate: 24000))
        await harness.advance(.seconds(1))
        #expect(harness.system.reconnectModes == [.rebuild])
        await harness.advance(.seconds(3))
        #expect(harness.system.reconnectCount == 1)
        #expect(harness.mic.reconnectCount == 0)
    }

    @Test("a same-device tap format change found by the tick rebuilds the system engine once")
    func tapFormatChangeRebuildsSystem() async {
        let harness = await Harness.started()
        let changed = TapShape(sampleRate: 44100, channels: 2)
        harness.reader.snapshot.tapFormat = changed
        harness.system.setReconnectBuildInfo(EngineBuildInfo(device: Harness.output, tap: Harness.tapID, tapFormat: changed))
        await harness.advance(.seconds(1))
        #expect(harness.system.reconnectModes == [.rebuild])
        await harness.advance(.seconds(3))
        #expect(harness.system.reconnectCount == 1)
        #expect(harness.mic.reconnectCount == 0)
    }

    @Test("an engine with no hardware is rebuilt")
    func noHardwareRebuilds() async {
        let harness = await Harness.started()
        harness.system.setBuildInfo(nil)
        await harness.advance(.seconds(1))
        #expect(harness.system.reconnectModes == [.rebuild])
        await harness.advance(.seconds(3))
        #expect(harness.system.reconnectCount == 1)
    }

    @Test("no buffer for more than 3 s rebuilds")
    func stallRebuilds() async {
        let harness = await Harness.started()
        harness.signal[.mic] = .noBuffers
        await harness.advance(.milliseconds(3900))
        #expect(harness.mic.reconnectCount == 0) // 3.0 is not past the limit
        await harness.advance(.milliseconds(100))
        #expect(harness.mic.reconnectModes == [.rebuild])
        #expect(harness.system.reconnectCount == 0)
    }

    @Test("exact zeros with buffers flowing never reconnect and show silentMicAudio after 5 s")
    func silenceIsNotAStall() async {
        let harness = Harness()
        harness.signal[.mic] = .zeros
        await harness.start()
        await harness.advance(.milliseconds(5900))
        #expect(harness.statuses.all.isEmpty)

        await harness.advance(.milliseconds(100))
        #expect(harness.statuses.latest == PipelineStatus(state: .recording, warnings: .silentMicAudio))

        await harness.advance(.seconds(20))
        #expect(harness.mic.reconnectCount == 0)
        #expect(harness.statuses.latest.warnings == .silentMicAudio)

        harness.signal[.mic] = .sound
        await harness.advance(.seconds(1))
        #expect(harness.statuses.latest == PipelineStatus())
    }
}
