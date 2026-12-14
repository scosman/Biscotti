import Foundation
import ManualTestKit
import Testing

/// Pass and fail cases for each route-supervisor scenario's rules.
@Suite("Route-supervisor scenario verdicts")
struct SupervisorScenarioVerdictsTests {
    private typealias Fixtures = ScenarioFixtures
    private typealias Verdicts = SupervisorScenarioVerdicts

    /// The texts of the failed checks.
    private static func failures(_ verdict: ScenarioVerdict) -> [String] {
        verdict.checks.filter { !$0.passed }.map(\.text)
    }

    // MARK: - Baseline

    @Test("Baseline passes a quiet recording")
    func baselinePasses() {
        let verdict = Verdicts.verdict(for: "ac_sup_baseline", evidence: Fixtures.evidence(), marks: ScenarioMarks())
        #expect(Self.failures(verdict).isEmpty)
        #expect(verdict.passed)
    }

    @Test("Baseline fails on a reconnect, a gap fill, a warning, drift or a missing tone")
    func baselineFails() {
        let evidence = Fixtures.evidence(
            micSeconds: 30.3,
            system: TrackEvidence(adts: Fixtures.adtsTrack(seconds: 30), decoded: Fixtures.tone(seconds: 30, silences: [20 ... 30])),
            lines: Fixtures.lines(
                Fixtures.reconnect("system", time: 5, reason: "stalled 3.1s", mode: "rebuild"),
                [Fixtures.line(5.6, "System gap fill: 3.2s (76800 frames)", category: "SystemGapFill")]
            ),
            timeline: [Fixtures.status(0), Fixtures.status(5, reconnecting: true, [.noSystemAudio]), Fixtures.status(6)]
        )
        let failed = Self.failures(Verdicts.baseline(evidence))
        #expect(failed.count == 5)
        let mentionsDrift = failed.contains { $0.contains("mic − system +0.30 s") }
        let mentionsTone = failed.contains { $0.contains("end: no tone") }
        #expect(mentionsDrift)
        #expect(mentionsTone)
    }

    @Test("Every verdict fails when the log was not read")
    func logNotRead() {
        let evidence = ScenarioEvidence(
            mic: Fixtures.track(seconds: 30),
            system: Fixtures.track(seconds: 30),
            log: SupervisorLog(lines: []),
            timeline: StatusTimeline(samples: [Fixtures.status(0)])
        )
        let verdict = Verdicts.verdict(for: "ac_sup_baseline", evidence: evidence, marks: ScenarioMarks())
        #expect(!verdict.passed)
        #expect(Self.failures(verdict) == ["Audiocapture log read: no `Supervisor started` line among 0 lines"])
    }

    @Test("An unknown scenario fails, and the run's notes are appended")
    func unknownScenario() {
        var marks = ScenarioMarks()
        marks.notes = ["Stopped with Stop at 0:12"]
        let verdict = Verdicts.verdict(for: "ac_nope", evidence: Fixtures.evidence(), marks: marks)
        #expect(!verdict.passed)
        #expect(verdict.notes == ["Stopped with Stop at 0:12"])
    }

    // MARK: - Force Reconnect

    @Test("Force Reconnect passes one recovered structural reconnect per track")
    func forceReconnectPasses() {
        let evidence = Fixtures.evidence(
            lines: Fixtures.lines(
                [Fixtures.poke(10, "ManualTestApp scenario", structural: "mic,system", mode: "rebuild")],
                Fixtures.reconnect("system", time: 10.3, reason: "structural poke", mode: "rebuild"),
                Fixtures.reconnect("mic", time: 11, reason: "structural poke", mode: "rebuild")
            ),
            timeline: [Fixtures.status(0), Fixtures.status(10.3, reconnecting: true), Fixtures.status(11.5)]
        )
        let verdict = Verdicts.forceReconnect(evidence, reconnectAt: 10)
        #expect(Self.failures(verdict).isEmpty)
    }

    @Test("Force Reconnect fails on a retry, on no reconnecting status, or when stopped first")
    func forceReconnectFails() {
        let evidence = Fixtures.evidence(
            lines: Fixtures.lines(
                Fixtures.reconnect("system", time: 10.3, reason: "structural poke", mode: "rebuild"),
                Fixtures.reconnect("mic", time: 11, reason: "structural poke", mode: "rebuild"),
                Fixtures.reconnect("mic", time: 15, reason: "retry 2", mode: "rebuild")
            )
        )
        let failed = Self.failures(Verdicts.forceReconnect(evidence, reconnectAt: 10))
        #expect(failed == [
            "One mic reconnect (structural poke): 2 (structural poke, retry 2)",
            "Status showed reconnecting"
        ])
        #expect(!Verdicts.forceReconnect(evidence, reconnectAt: nil).passed)
    }

    // MARK: - Silent system audio

    @Test("Silent Mac audio passes a warning about 10 s after the tone stops, cleared on resume")
    func silentSystemPasses() {
        let evidence = Fixtures.evidence(timeline: [
            Fixtures.status(0),
            Fixtures.status(20.4, [.silentSystemAudio]),
            Fixtures.status(31)
        ])
        let verdict = Verdicts.silentSystem(evidence, toneOffAt: 10, toneOnAt: 30)
        #expect(Self.failures(verdict).isEmpty)
    }

    @Test("Silent Mac audio fails a warning that never shows, shows early or never clears")
    func silentSystemFails() {
        let never = Fixtures.evidence()
        #expect(Self.failures(Verdicts.silentSystem(never, toneOffAt: 10, toneOnAt: 30))
            == ["silentSystemAudio shown after the tone stopped: it never showed"])

        let early = Fixtures.evidence(timeline: [Fixtures.status(0, [.silentSystemAudio]), Fixtures.status(31)])
        let earlyFailures = Self.failures(Verdicts.silentSystem(early, toneOffAt: 10, toneOnAt: 30))
        #expect(earlyFailures.first == "No silentSystemAudio while the tone played")

        let stuck = Fixtures.evidence(timeline: [Fixtures.status(0), Fixtures.status(20, [.silentSystemAudio])])
        #expect(Self.failures(Verdicts.silentSystem(stuck, toneOffAt: 10, toneOnAt: 30))
            == ["silentSystemAudio cleared when the tone resumed: it did not clear"])
        #expect(!Verdicts.silentSystem(never, toneOffAt: 10, toneOnAt: nil).passed)
    }

    // MARK: - Output rate

    private static let rateChanges = [
        Verdicts.RateChange(time: 10, from: 48000, target: 44100),
        Verdicts.RateChange(time: 22, from: 44100, target: 48000)
    ]

    @Test("Output rate passes a recovered format-change reconnect after each change and a steady tone")
    func outputRatePasses() {
        let evidence = Fixtures.evidence(
            seconds: 34,
            lines: Fixtures.lines(
                Fixtures.reconnect("system", time: 10.8, reason: "device rate changed", mode: "rebuild"),
                Fixtures.reconnect("system", time: 22.9, reason: "tap format changed", mode: "rebuild")
            ),
            timeline: [Fixtures.status(0), Fixtures.status(10.8, reconnecting: true), Fixtures.status(11.3)]
        )
        let verdict = Verdicts.outputRate(evidence, changes: Self.rateChanges)
        #expect(Self.failures(verdict).isEmpty)
    }

    @Test("Output rate windows follow the track's earlier start")
    func outputRateTrackOffset() {
        // Track t = 0 is 2 s before the recording's clock, so each change is
        // 2 s later in the tracks: the "before" window is 7–10 s, not 5–8 s,
        // which is silent here.
        let evidence = Fixtures.evidence(
            seconds: 36,
            system: TrackEvidence(
                adts: Fixtures.adtsTrack(seconds: 36),
                decoded: Fixtures.tone(seconds: 36, silences: [4 ... 8.5])
            ),
            lines: Fixtures.lines(
                [Fixtures.line(-2, "First mic buffer delivered -- anchor=50.0s", category: "LiveMicCapture")],
                Fixtures.reconnect("system", time: 10.8, reason: "device rate changed", mode: "rebuild"),
                Fixtures.reconnect("system", time: 22.9, reason: "tap format changed", mode: "rebuild")
            ),
            timeline: [Fixtures.status(0), Fixtures.status(10.8, reconnecting: true), Fixtures.status(11.3)]
        )
        let verdict = Verdicts.outputRate(evidence, changes: Self.rateChanges)
        #expect(Self.failures(verdict).isEmpty)
    }

    @Test("Output rate fails a change the output had already made, and notes mic output-rate requests")
    func outputRateAlreadyAtTarget() {
        let evidence = Fixtures.evidence(
            seconds: 34,
            lines: Fixtures.lines(
                Fixtures.reconnect("system", time: 10.8, reason: "device rate changed", mode: "rebuild"),
                [Fixtures.line(15, "Mic output rate request: device=91, from=44100.0, target=48000.0, status=0", category: "LiveMicCapture")]
            )
        )
        let changes = [
            Verdicts.RateChange(time: 10, from: 48000, target: 44100),
            Verdicts.RateChange(time: 22, from: 48000, target: 48000)
        ]
        let verdict = Verdicts.outputRate(evidence, changes: changes)
        #expect(Self.failures(verdict) == ["Rate change to 48000 Hz: the output was already at that rate (a mic rebuild had moved it)"])
        #expect(verdict.notes == ["Mic output rate request lines: 1"])
    }

    @Test("Output rate fails a change with no reconnect and a tone at the wrong pitch")
    func outputRateFails() {
        let evidence = Fixtures.evidence(
            seconds: 34,
            system: Fixtures.track(seconds: 34, frequency: 479),
            lines: Fixtures.reconnect("system", time: 10.8, reason: "device rate changed", mode: "rebuild")
        )
        let failed = Self.failures(Verdicts.outputRate(evidence, changes: Self.rateChanges))
        #expect(failed.count == 2)
        let names44k = failed.contains { $0.contains("44100 → 48000") }
        let namesPitch = failed.contains { $0.hasPrefix("Test tone at 440 Hz: at 48000 Hz 479 Hz") }
        #expect(names44k)
        #expect(namesPitch)
        #expect(!Verdicts.outputRate(evidence, changes: Array(Self.rateChanges.prefix(1))).passed)
    }
}

/// The human-assisted scenarios' rules (a separate suite to stay within
/// `type_body_length`).
@Suite("Route-supervisor human-assisted scenario verdicts")
struct SupervisorHumanScenarioVerdictsTests {
    private typealias Fixtures = ScenarioFixtures
    private typealias Verdicts = SupervisorScenarioVerdicts

    private static func failures(_ verdict: ScenarioVerdict) -> [String] {
        verdict.checks.filter { !$0.passed }.map(\.text)
    }

    // MARK: - AirPods

    @Test("AirPods passes no more device-change reconnects than device changes; other reasons are noted")
    func airPodsPasses() {
        let evidence = Fixtures.evidence(
            seconds: 70,
            lines: Fixtures.lines(
                [Fixtures.poke(10, "default input changed", structural: "mic")],
                Fixtures.reconnect("mic", time: 10.3, reason: "structural poke"),
                [Fixtures.poke(11, "default input changed", structural: "mic")],
                Fixtures.reconnect("system", time: 12, reason: "device rate changed", mode: "rebuild"),
                [Fixtures.line(13, "Mic gap fill: 3.66s (87840 frames)", category: "LiveMicCapture")],
                [Fixtures.poke(25, "default input changed", structural: "mic")],
                Fixtures.reconnect("mic", time: 25.3, reason: "default device switched")
            )
        )
        let verdict = Verdicts.airPods(evidence)
        #expect(Self.failures(verdict).isEmpty)
        let notesOther = verdict.notes.contains("Other system reconnects (not counted): 1 (device rate changed)")
        #expect(notesOther)
    }

    @Test("AirPods fails extra reconnects, a long mic gap, no input change, or a stop mid-reconnect")
    func airPodsFails() {
        let evidence = Fixtures.evidence(
            seconds: 70,
            lines: Fixtures.lines(
                [Fixtures.poke(10, "default output changed", structural: "system")],
                Fixtures.reconnect("system", time: 10.3, reason: "structural poke"),
                Fixtures.reconnect("system", time: 12, reason: "structural poke while waiting for audio"),
                [Fixtures.line(13, "Mic gap fill: 4.1s (98400 frames)", category: "LiveMicCapture")],
                [Fixtures.line(60, "Reconnect mic start: mode=rebuild reason=stalled 3.0s attempt=1")]
            ),
            timeline: [Fixtures.status(0), Fixtures.status(60, reconnecting: true, [.noMicAudio])]
        )
        let failed = Self.failures(Verdicts.airPods(evidence))
        #expect(failed == [
            "AirPods switched the mic: 0 default-input change(s)",
            "System reconnects for a device change (2) ≤ its device changes (1)",
            "Mic gaps at most 4.0 s: 4.10 s",
            "Every reconnect recovered: still recovering at stop: mic",
            "Status at stop: reconnecting, noMicAudio"
        ])
    }

    // MARK: - coreaudiod restart

    @Test("coreaudiod restart passes both tracks recovering after it and a later output switch")
    func coreaudiodPasses() {
        let evidence = Fixtures.evidence(lines: Fixtures.lines(
            [Fixtures.poke(12, "coreaudiod restarted", structural: "mic,system", mode: "rebuild")],
            Fixtures.reconnect("system", time: 12.3, reason: "structural poke", mode: "rebuild"),
            Fixtures.reconnect("mic", time: 13, reason: "structural poke", mode: "rebuild"),
            [Fixtures.poke(22, "default output changed", structural: "system")],
            Fixtures.reconnect("system", time: 22.3, reason: "structural poke")
        ))
        let verdict = Verdicts.coreaudiodRestart(evidence)
        #expect(Self.failures(verdict).isEmpty)
    }

    @Test("coreaudiod restart fails with no restart, no output switch, a failed listener or a silent end")
    func coreaudiodFails() {
        #expect(Self.failures(Verdicts.coreaudiodRestart(Fixtures.evidence()))
            == ["coreaudiod restart seen: no `Poke: coreaudiod restarted` line (was the command run?)"])

        let evidence = Fixtures.evidence(
            mic: TrackEvidence(adts: Fixtures.adtsTrack(seconds: 30), decoded: Fixtures.tone(seconds: 30, silences: [12 ... 30])),
            lines: Fixtures.lines(
                [Fixtures.poke(12, "coreaudiod restarted", structural: "mic,system", mode: "rebuild")],
                Fixtures.reconnect("system", time: 12.3, reason: "structural poke", mode: "rebuild"),
                [Fixtures.line(12.4, "Listener failed: default output device; retrying at each check")]
            )
        )
        let failed = Self.failures(Verdicts.coreaudiodRestart(evidence))
        #expect(failed == [
            "Mic reconnected and recovered after the restart",
            "Listeners registered: failed without recovery: default output device",
            "Output switch noticed after the restart (listeners back)",
            "Mic has audio in its last 5 s (digital silence)"
        ])
    }

    // MARK: - Sleep / wake

    @Test("Sleep and wake passes audio on both tracks after wake, aligned")
    func sleepWakePasses() {
        let verdict = Verdicts.sleepWake(Fixtures.evidence(), sleptSeconds: 16, awakeSecondsAtWake: 10)
        #expect(Self.failures(verdict).isEmpty)
        #expect(verdict.notes == ["Reconnects: mic none; system none"])
    }

    @Test("Sleep and wake fails with no sleep, a track silent after wake, or a Stop right after wake")
    func sleepWakeFails() {
        #expect(!Verdicts.sleepWake(Fixtures.evidence(), sleptSeconds: 0, awakeSecondsAtWake: nil).passed)
        // Sound before the sleep does not count: only after the wake at 10 s.
        let evidence = Fixtures.evidence(
            system: TrackEvidence(adts: Fixtures.adtsTrack(seconds: 30), decoded: Fixtures.tone(seconds: 30, silences: [10 ... 30]))
        )
        #expect(Self.failures(Verdicts.sleepWake(evidence, sleptSeconds: 16, awakeSecondsAtWake: 10))
            == ["System has audio in the 19 s after the wake (digital silence)"])
        let tooSoon = Self.failures(Verdicts.sleepWake(Fixtures.evidence(), sleptSeconds: 16, awakeSecondsAtWake: 28))
        #expect(tooSoon == [
            "Mic has audio after the wake: only 1.0 s recorded after it",
            "System has audio after the wake: only 1.0 s recorded after it"
        ])
    }

    @Test("The wake is placed in track time, which starts before the recording's clock")
    func sleepWakeTrackOffset() {
        // Track t = 0 is 2 s before the recording's clock: the wake at 10 s of
        // awake time is at 12 s in the tracks, and the check starts at 13 s,
        // so the system tone that stops at 12.5 s is all from before the wake.
        let evidence = Fixtures.evidence(
            system: TrackEvidence(adts: Fixtures.adtsTrack(seconds: 30), decoded: Fixtures.tone(seconds: 30, silences: [12.5 ... 30])),
            lines: [Fixtures.line(-2, "First mic buffer delivered -- anchor=50.0s", category: "LiveMicCapture")]
        )
        let verdict = Verdicts.sleepWake(evidence, sleptSeconds: 16, awakeSecondsAtWake: 10)
        #expect(Self.failures(verdict) == ["System has audio in the 17 s after the wake (digital silence)"])
    }

    // MARK: - Mic mute

    @Test("Mic mute passes silentMicAudio shown then cleared, in any timing")
    func micMutePasses() {
        let evidence = Fixtures.evidence(timeline: [
            Fixtures.status(0),
            Fixtures.status(19, [.silentMicAudio]),
            Fixtures.status(31)
        ])
        #expect(Verdicts.micMute(evidence).passed)
    }

    @Test("Mic mute fails when the warning never shows or is still showing at stop")
    func micMuteFails() {
        #expect(!Verdicts.micMute(Fixtures.evidence()).passed)
        let stuck = Fixtures.evidence(timeline: [Fixtures.status(0), Fixtures.status(19, [.silentMicAudio])])
        #expect(Self.failures(Verdicts.micMute(stuck)) == ["silentMicAudio cleared after unmuting: it did not clear"])
    }
}
