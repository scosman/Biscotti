import Foundation
import Testing
@testable import AudioCapture

/// `AudioRecorder` with both real capture engines under its route supervisor
/// (`SupervisedRecorderRig`): supervisor-driven reconnects decoded from the
/// real AAC files. Times in comments are seconds since `start()`; ticks fall
/// on whole seconds, the debounce is 0.3 s. File times count from the mic's
/// first buffer, 0.1 s before `start()` returns.
@Suite("Supervised recording, end to end", .serialized)
struct SupervisedRecordingTests {
    private typealias Rig = SupervisedRecorderRig

    @Test("reconnects driven by the supervisor, failed attempts included, keep the decoded tracks within 0.1 s")
    func reconnectsKeepTracksAligned() async throws {
        let rig = try Rig()
        defer { rig.dispose() }
        try await rig.start()
        try await rig.advance(.seconds(2))

        // 2.0: the default output switches; the first tap built on it fails.
        let headphones = DeviceFacts(id: 21, nominalRate: 48000)
        rig.reader.snapshot.output = headphones
        rig.tapHardware.outputFacts = headphones
        rig.tapHardware.failNextCreates = 1
        rig.cut(.system)
        await rig.fire(SupervisorHarness.outputChanged)
        try await rig.advance(.seconds(2)) // fails at 2.3, rebuilt at 2.6
        #expect(rig.tapHardware.createCount == 3)
        #expect(rig.system.buildInfo?.device == headphones)

        // 4.0: the default input switches; the first mic rebuild fails.
        let headset = DeviceFacts(id: 11, nominalRate: 48000)
        rig.reader.snapshot.input = headset
        rig.graph.setInput(headset)
        rig.graph.failNextBuilds(1)
        rig.cut(.mic)
        await rig.fire(SupervisorHarness.inputChanged)
        try await rig.advance(.seconds(2)) // fails at 4.3, rebuilt at 4.6
        #expect(rig.graph.builds == 3)
        #expect(rig.mic.buildInfo?.device == headset)

        // 6.0: system audio stops with no notification. Its last buffer was
        // at 5.9, so the 9.0 tick finds it stalled and rebuilds it.
        rig.cut(.system)
        try await rig.advance(.seconds(4))
        #expect(rig.tapHardware.createCount == 4)

        // 10.0: a loud burst on both tracks marks one moment of the timeline.
        let burst = rig.timelineSeconds
        rig.level = { $0 >= burst && $0 < burst + 0.5 ? 0.5 : Rig.quietLevel }
        try await rig.advance(.seconds(2))
        let state = try #require(await rig.currentState())
        #expect(state.state == .recording)
        #expect(state.warnings.isEmpty)
        #expect(rig.graph.builds == 3, "only the input switch rebuilt the mic")

        let timeline = rig.timelineSeconds
        let (mic, system) = try await rig.stop()
        let micSeconds = Rig.seconds(mic)
        let systemSeconds = Rig.seconds(system)
        #expect(abs(micSeconds - timeline) < 0.15, "mic \(micSeconds) s for a \(timeline) s timeline")
        #expect(abs(systemSeconds - timeline) < 0.15, "system \(systemSeconds) s for a \(timeline) s timeline")
        #expect(abs(micSeconds - systemSeconds) < 0.1, "mic \(micSeconds) s, system \(systemSeconds) s")

        let micBurst = try #require(Rig.onset(mic), "no burst in the mic file")
        let systemBurst = try #require(Rig.onset(system), "no burst in the system file")
        #expect(abs(micBurst - systemBurst) < 0.1, "burst at \(micBurst) s in the mic file, \(systemBurst) s in the system file")
        #expect(abs(micBurst - burst) < 0.15, "mic burst at \(micBurst) s, played at \(burst) s")
        #expect(abs(systemBurst - burst) < 0.15, "system burst at \(systemBurst) s, played at \(burst) s")
    }

    @Test("30 s of exact zeros: no reconnect, no gap fill, and no warning but silent_*")
    func exactZerosNeverFill() async throws {
        let rig = try Rig()
        defer { rig.dispose() }
        rig.level = { _ in 0 }
        try await rig.start()

        for second in 1 ... 30 {
            try await rig.advance(.seconds(1))
            let state = try #require(await rig.currentState())
            #expect(state.state == .recording, "at \(second) s")
            #expect(state.warnings.isSubset(of: [.silentMicAudio, .silentSystemAudio]), "at \(second) s: \(state.warnings.names)")
            switch second {
            case 4: #expect(state.warnings.isEmpty, "mic zeros for less than 5 s")
            case 6: #expect(state.warnings == .silentMicAudio, "mic zeros for 5 s, system for less than 10 s")
            case 12, 30: #expect(state.warnings == [.silentMicAudio, .silentSystemAudio], "at \(second) s")
            default: break
            }
        }
        #expect(rig.graph.builds == 1)
        #expect(rig.tapHardware.createCount == 1)

        let timeline = rig.timelineSeconds
        let (mic, system) = try await rig.stop()
        let micSeconds = Rig.seconds(mic)
        let systemSeconds = Rig.seconds(system)
        #expect(abs(micSeconds - timeline) < 0.15, "mic \(micSeconds) s for a \(timeline) s timeline: a false gap fill lengthens it")
        #expect(abs(systemSeconds - timeline) < 0.15, "system \(systemSeconds) s for a \(timeline) s timeline: a false gap fill lengthens it")
        #expect(abs(micSeconds - systemSeconds) < 0.1)
        #expect((mic.map { abs($0) }.max() ?? 0) < 0.001)
        #expect((system.map { abs($0) }.max() ?? 0) < 0.001)
    }

    @Test("a failed mic recovery keeps its file: the supervisor retries until a build works, and audio after it lands in the same file")
    func micFailureKeepsFile() async throws {
        let rig = try Rig()
        defer { rig.dispose() }
        try await rig.start()
        try await rig.advance(.seconds(2))

        // 2.0: the mic engine's own configuration-change recovery fails and
        // releases the hardware; its next three builds fail too. The engine
        // pokes the supervisor (and the next tick would find it anyway).
        rig.graph.failNextBuilds(3)
        rig.cut(.mic)
        await rig.mic.simulateRecoveryFailure(CaptureError.micEngineFailed("restart failed"))
        #expect(rig.mic.buildInfo == nil)
        try await rig.advance(.milliseconds(1500))
        let down = try #require(await rig.currentState())
        #expect(down.state == .reconnecting)
        #expect(down.warnings == .noMicAudio)

        // Retries 0.3 s, 0.3 s, then 2 s apart: the fourth attempt (the
        // fifth build) works by 5.0 after the poke, or by 5.6 after a tick.
        try await rig.advance(.milliseconds(3500))
        #expect(rig.graph.builds == 5)
        #expect(rig.mic.buildInfo != nil)
        try await rig.advance(.seconds(2))
        let recovered = try #require(await rig.currentState())
        #expect(recovered.state == .recording)
        #expect(recovered.warnings.isEmpty)
        #expect(rig.tapHardware.createCount == 1, "the system track was never reconnected")

        let timeline = rig.timelineSeconds
        let (mic, system) = try await rig.stop()
        let micSeconds = Rig.seconds(mic)
        #expect(abs(micSeconds - timeline) < 0.15, "mic \(micSeconds) s for a \(timeline) s timeline")
        #expect(abs(micSeconds - Rig.seconds(system)) < 0.1)
        #expect(Rig.worstToneRatio(mic, from: 0.5, to: 2.0) > 0.9, "the audio before the failure")
        #expect(Rig.peak(mic, from: 2.5, to: 4.5) < 0.01, "the outage is filled with silence")
        #expect(Rig.worstToneRatio(mic, from: timeline - 1.5, to: timeline - 0.3) > 0.9, "the audio after recovery is in the same file")
    }

    /// #88: a format change on the same device has no notification; the
    /// tick's snapshot comparison catches it.
    @Test("a same-device tap format change rebuilds the system engine once, and its track keeps speed and alignment")
    func tapFormatChangeKeepsSpeed() async throws {
        let rig = try Rig()
        defer { rig.dispose() }
        try await rig.start()
        try await rig.advance(.seconds(2))

        // 2.0: the tap changes to 44.1 kHz; its buffers stop until it is rebuilt.
        let changed = TapShape(sampleRate: 44100, channels: 1)
        rig.tapHardware.rate = 44100
        rig.reader.snapshot.tapFormat = changed
        rig.cut(.system)
        try await rig.advance(.milliseconds(1500)) // rebuilt at the 3.0 tick, before the watchdog could find a stall at 5.0
        #expect(rig.tapHardware.createCount == 2)
        #expect(rig.system.buildInfo?.tapFormat == changed)

        try await rig.advance(.seconds(3))
        #expect(rig.tapHardware.createCount == 2, "rebuilt once")
        #expect(rig.graph.builds == 1, "the mic is untouched")

        let timeline = rig.timelineSeconds
        let (mic, system) = try await rig.stop()
        let systemSeconds = Rig.seconds(system)
        #expect(abs(systemSeconds - timeline) < 0.15, "system \(systemSeconds) s for a \(timeline) s timeline")
        #expect(abs(Rig.seconds(mic) - systemSeconds) < 0.1)
        #expect(Rig.worstToneRatio(system, from: 0.5, to: 1.9) > 0.9, "before the change")
        #expect(Rig.worstToneRatio(system, from: 3.5, to: timeline - 0.3) > 0.9, "after the rebuild: a tone read at the wrong rate is off pitch")
    }

    /// 7b48e143: a mic reconnect cancelled by Stop does not rebuild.
    @Test("stop during the mic reconnect's voice-processing wait returns at once and never rebuilds")
    func stopDuringMicVoiceProcessingWait() async throws {
        let rig = try Rig(voiceProcessingSettleTimeout: .seconds(5))
        defer { rig.dispose() }
        try await rig.start()
        try await rig.advance(.seconds(1))

        await rig.fire(SupervisorHarness.inputChanged)
        // Fire the debounce without waiting for the check: the mic reconnect
        // waits up to 5 s for a voice-processing restart that never comes.
        await rig.clock.advance(by: .milliseconds(300)) {}
        try await Task.sleep(for: .milliseconds(300))
        #expect(await rig.recorder.pendingSupervisorEvents > 0, "the check is still in the mic reconnect")

        let stopping = ContinuousClock.now
        await rig.recorder.stop()
        #expect(ContinuousClock.now - stopping < .seconds(2), "stop waited out the voice-processing wait")
        #expect(rig.graph.builds == 1, "rebuilt during or after stop")

        let (mic, _) = try await rig.stop()
        #expect(abs(Rig.seconds(mic) - 1.1) < 0.15)
        #expect(Rig.worstToneRatio(mic, from: 0.2, to: 0.9) > 0.9)
    }

    @Test("stop during the system reconnect's settle delay builds no tap afterwards and keeps the audio before")
    func stopDuringSystemSettle() async throws {
        let rig = try Rig()
        defer { rig.dispose() }
        try await rig.start()
        try await rig.advance(.seconds(1))

        await rig.fire(SupervisorHarness.outputChanged)
        await rig.clock.advance(by: .milliseconds(300)) {}
        // The reconnect releases the tap, then waits 200 ms for the HAL.
        let system = rig.system
        try await waitUntil { system.buildInfo == nil }
        await rig.recorder.stop()
        #expect(rig.tapHardware.createCount == 1, "a tap was built during or after stop")

        let (_, systemSamples) = try await rig.stop()
        #expect(abs(Rig.seconds(systemSamples) - 1.1) < 0.15)
        #expect(Rig.worstToneRatio(systemSamples, from: 0.3, to: 0.9) > 0.9)
    }
}
