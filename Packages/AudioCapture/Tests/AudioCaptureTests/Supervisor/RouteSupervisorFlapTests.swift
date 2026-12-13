import Testing
@testable import AudioCapture

/// Replays of the AirPods-removal flap measured on 2026-10-25
/// (`specs/research/audio/README.md`): the default input changes at +0,
/// +0.88 and +1.95 s (AirPods → built-in → AirPods → built-in). Times in
/// comments are seconds since `start()`.
@Suite("RouteSupervisor flap")
struct RouteSupervisorFlapTests {
    private typealias Harness = SupervisorHarness

    private static let builtInInput = DeviceFacts(id: 11, nominalRate: 48000)
    private static let builtInOutput = DeviceFacts(id: 21, nominalRate: 48000)
    private static let changeTimes: [Duration] = [.zero, .milliseconds(880), .milliseconds(1950)]

    /// Default input (and, with `output`, default output) after each change.
    private static let inputs = [builtInInput, Harness.input, builtInInput]
    private static let outputs = [builtInOutput, Harness.output, builtInOutput]

    /// Plays the flap's changes at their measured times, then lets the mic's
    /// reconnect (held since it started, as voice processing configures for
    /// 0.7–2.4 s) return at `micReturnsAt`, then runs on for 5 s.
    private func replay(changingOutput: Bool, micReturnsAt: Duration?) async -> Harness {
        let harness = await Harness.started()
        harness.mic.setReconnectHangs(micReturnsAt != nil)
        var now = Duration.zero
        for (index, time) in Self.changeTimes.enumerated() {
            await harness.advance(time - now)
            now = time
            harness.switchInput(to: Self.inputs[index])
            await harness.fire(Harness.inputChanged)
            if changingOutput {
                harness.switchOutput(to: Self.outputs[index])
                await harness.fire(Harness.outputChanged)
            }
        }
        if let micReturnsAt {
            await harness.advance(micReturnsAt - now)
            harness.mic.setReconnectHangs(false)
            harness.mic.releaseHangingReconnect()
            await harness.settle()
        }
        await harness.advance(.seconds(5))
        return harness
    }

    @Test("the input flap reconnects the mic once while its reconnect spans the flap")
    func inputFlapReconnectsMicOnce() async {
        let harness = await replay(changingOutput: false, micReturnsAt: .milliseconds(2400))
        #expect(harness.mic.reconnectModes == [.followRoute])
        #expect(harness.system.reconnectCount == 0)
        #expect(harness.mic.buildInfo == EngineBuildInfo(device: Self.builtInInput))
        #expect(harness.statuses.latest == PipelineStatus())
    }

    @Test("when each mic reconnect returns between changes, the mic follows each settled change, as main does")
    func inputFlapWithQuickReconnects() async {
        let harness = await replay(changingOutput: false, micReturnsAt: nil)
        // main reconnects once per default-input change: three here.
        #expect(harness.mic.reconnectModes == [.followRoute, .followRoute, .followRoute])
        #expect(harness.mic.buildInfo == EngineBuildInfo(device: Self.builtInInput))
    }

    @Test("an input and output flap reconnects the mic once and the system engine no more often than main")
    func inputAndOutputFlap() async {
        let harness = await replay(changingOutput: true, micReturnsAt: .milliseconds(2400))
        #expect(harness.mic.reconnectModes == [.followRoute])
        // main reconnects the system engine once per default-output change.
        #expect(harness.system.reconnectCount <= Self.changeTimes.count)
        #expect(harness.system.buildInfo?.device == Self.builtInOutput)
        #expect(harness.statuses.latest == PipelineStatus())
    }

    // MARK: - Default-device changes during a reconnect

    @Test("after a covered poke, the next check still follows a change the reconnect missed")
    func coveredPokeBackstop() async {
        let harness = await Harness.started()
        harness.mic.setReconnectHangs(true)
        harness.switchInput(to: Self.builtInInput)
        await harness.fire(Harness.inputChanged)
        await harness.advance(.milliseconds(300)) // 0.3: mic reconnect starts
        #expect(harness.mic.isReconnectHanging)

        // 0.5: the input changes again during the reconnect, which still builds for the built-in input.
        await harness.advance(.milliseconds(200))
        harness.reader.snapshot.input = DeviceFacts(id: 12, nominalRate: 48000)
        await harness.fire(Harness.inputChanged)
        await harness.advance(.milliseconds(100)) // returns at 0.6, after the poke arrived: covered
        harness.mic.setReconnectHangs(false)
        harness.mic.releaseHangingReconnect()
        await harness.settle()
        #expect(harness.mic.buildInfo == EngineBuildInfo(device: Self.builtInInput))

        await harness.advance(.milliseconds(300)) // 0.9: the debounce check finds the old device
        #expect(harness.mic.reconnectModes == [.followRoute, .followRoute])
    }

    @Test("a default-input change while the mic waits for its first audio follows the route, not a rebuild")
    func inputChangeWhileWaitingForAudio() async {
        let harness = Harness()
        harness.signal[.mic] = .noBuffers
        await harness.start()
        harness.switchInput(to: Self.builtInInput)
        await harness.fire(Harness.inputChanged)
        await harness.advance(.milliseconds(1500)) // 0.3: reconnect returns; no audio follows
        #expect(harness.mic.reconnectModes == [.followRoute])

        harness.switchInput(to: Harness.input)
        await harness.fire(Harness.inputChanged) // 1.5: after the reconnect returned, so not covered
        await harness.advance(.milliseconds(300))
        #expect(harness.mic.reconnectModes == [.followRoute, .followRoute])
    }

    @Test("an engine that releases its hardware while waiting for audio fails that attempt and is rebuilt within one debounce")
    func hardwareReleasedWhileWaitingForAudio() async {
        let harness = Harness()
        harness.signal[.system] = .noBuffers
        await harness.start()
        await harness.fire(Harness.outputChanged)
        await harness.advance(.milliseconds(1500)) // 0.3: reconnect returns; no audio follows
        #expect(harness.system.reconnectModes == [.followRoute])
        #expect(harness.statuses.latest == PipelineStatus(state: .reconnecting, warnings: []))

        harness.system.setBuildInfo(nil) // 1.5: hardware released; the engine pokes
        await harness.fire(Harness.plain)
        await harness.advance(.milliseconds(300))
        #expect(harness.system.reconnectModes == [.followRoute, .rebuild])
        // The release counted as a failed attempt (functional spec §4.4).
        #expect(harness.statuses.latest == PipelineStatus(state: .reconnecting, warnings: .noSystemAudio))

        // Released again after each rebuild (the mic loop after a reconnect):
        // every release is another failure, and the rebuilds keep coming.
        harness.system.setReconnectBuildInfo(nil)
        harness.system.setBuildInfo(nil)
        await harness.fire(Harness.plain)
        await harness.advance(.milliseconds(300))
        await harness.fire(Harness.plain)
        await harness.advance(.milliseconds(300))
        #expect(harness.system.reconnectModes == [.followRoute, .rebuild, .rebuild, .rebuild])
        #expect(harness.statuses.latest == PipelineStatus(state: .reconnecting, warnings: .noSystemAudio))
    }
}
