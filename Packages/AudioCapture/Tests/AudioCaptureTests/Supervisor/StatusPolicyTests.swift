import Testing
@testable import AudioCapture

@Suite("StatusPolicy")
struct StatusPolicyTests {
    private static let second: UInt64 = 1_000_000_000
    private static let now: UInt64 = 100 * second

    private static let flowing = TrackStatusInput(
        recovery: nil,
        health: TrackHealthReading(lastBufferHostNanos: now, zeroRunStartHostNanos: nil),
        stallBaseNanos: now - 30 * second
    )

    private func status(
        mic: TrackStatusInput = Self.flowing,
        system: TrackStatusInput = Self.flowing
    ) -> PipelineStatus {
        StatusPolicy.compute(mic: mic, system: system, nowNanos: Self.now, timing: SupervisorTiming())
    }

    private func recovering(for seconds: UInt64, failed: Bool = false) -> TrackStatusInput {
        var input = Self.flowing
        input.recovery = Recovery(sinceNanos: Self.now - seconds * Self.second, hadFailedAttempt: failed)
        input.health.lastBufferHostNanos = Self.now - seconds * Self.second
        return input
    }

    /// Exact zeros since `seconds` ago, with buffers still flowing.
    private func zeros(for seconds: Double) -> TrackStatusInput {
        var input = Self.flowing
        input.health.zeroRunStartHostNanos = Self.now - UInt64(seconds * 1e9)
        return input
    }

    @Test("both tracks flowing: recording, no warnings")
    func healthy() {
        #expect(status() == PipelineStatus(state: .recording, warnings: []))
    }

    @Test("no buffer for more than 3 s raises no…Audio for that track")
    func stalledRaisesNoAudio() {
        var stalled = Self.flowing
        stalled.health.lastBufferHostNanos = Self.now - 4 * Self.second
        #expect(status(mic: stalled).warnings == .noMicAudio)
        #expect(status(system: stalled).warnings == .noSystemAudio)

        var justUnder = Self.flowing
        justUnder.health.lastBufferHostNanos = Self.now - 3 * Self.second
        #expect(status(mic: justUnder).warnings.isEmpty)
    }

    @Test("an ordinary switch is reconnecting without a warning")
    func ordinarySwitch() {
        let result = status(mic: recovering(for: 4))
        #expect(result == PipelineStatus(state: .reconnecting, warnings: []))
    }

    @Test("reconnecting for more than 5 s raises no…Audio")
    func longReconnect() {
        #expect(status(mic: recovering(for: 6)) == PipelineStatus(state: .reconnecting, warnings: .noMicAudio))
        #expect(status(system: recovering(for: 6)) == PipelineStatus(state: .reconnecting, warnings: .noSystemAudio))
    }

    @Test("a failed attempt raises no…Audio at once, and the state stays reconnecting between attempts")
    func failedAttempt() {
        let result = status(system: recovering(for: 0, failed: true))
        #expect(result == PipelineStatus(state: .reconnecting, warnings: .noSystemAudio))
    }

    @Test("a recovery that began from a stall reports no…Audio from its start")
    func recoveryFromStall() {
        var input = recovering(for: 0)
        input.recovery?.startedWithoutAudio = true
        #expect(status(mic: input) == PipelineStatus(state: .reconnecting, warnings: .noMicAudio))
        #expect(status(system: input) == PipelineStatus(state: .reconnecting, warnings: .noSystemAudio))
    }

    @Test("mic exact zeros for 5 s is silent; 4.9 s is not")
    func micSilence() {
        #expect(status(mic: zeros(for: 5)).warnings == .silentMicAudio)
        #expect(status(mic: zeros(for: 4.9)).warnings.isEmpty)
    }

    @Test("system exact zeros for 10 s is silent; 9.9 s is not")
    func systemSilence() {
        #expect(status(system: zeros(for: 10)).warnings == .silentSystemAudio)
        #expect(status(system: zeros(for: 9.9)).warnings.isEmpty)
    }

    @Test("silence is measured to the last buffer, not to now")
    func silenceUsesLastBuffer() {
        var input = zeros(for: 6)
        input.health.lastBufferHostNanos = Self.now - 2 * Self.second
        #expect(status(mic: input).warnings.isEmpty)
    }

    @Test("quiet, non-zero audio is never silent")
    func quietAudio() {
        let probe = TrackHealthProbe()
        let quiet: [Float] = [0, 1e-6, 0, -2e-6]
        for secondsAgo in stride(from: 20, through: 0, by: -1) {
            quiet.withUnsafeBufferPointer { probe.record(hostNanos: Self.now - UInt64(secondsAgo) * Self.second, samples: $0) }
        }
        var input = Self.flowing
        input.health = probe.reading()
        #expect(status(mic: input, system: input).warnings.isEmpty)
    }

    @Test("silent is not reported while recovering or with no audio")
    func silentSuppressed() {
        var recoveringZeros = zeros(for: 20)
        recoveringZeros.recovery = Recovery(sinceNanos: Self.now)
        #expect(status(mic: recoveringZeros).warnings.isEmpty)

        var stalledZeros = zeros(for: 20)
        stalledZeros.health.lastBufferHostNanos = Self.now - 4 * Self.second
        #expect(status(mic: stalledZeros).warnings == .noMicAudio)
    }

    @Test("both tracks can warn at once")
    func bothTracks() {
        let result = status(mic: recovering(for: 6), system: zeros(for: 10))
        #expect(result == PipelineStatus(state: .reconnecting, warnings: [.noMicAudio, .silentSystemAudio]))
    }
}
