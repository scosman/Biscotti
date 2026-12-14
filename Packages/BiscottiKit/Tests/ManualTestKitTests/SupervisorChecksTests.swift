import Foundation
import ManualTestKit
import Testing

@Suite("Route-supervisor building-block checks")
struct SupervisorChecksTests {
    private typealias Fixtures = ScenarioFixtures

    @Test("Aligned fails on an empty track (0.00 s against 0.00 s is not aligned)")
    func alignedEmpty() {
        let empty = TrackEvidence(adts: ADTSTrack(parsing: Data()), decoded: nil)
        let check = SupervisorChecks.aligned(Fixtures.evidence(system: empty, mic: empty))
        #expect(!check.passed)
        #expect(check.text == "Tracks aligned: a track is empty")
        let oneEmpty = SupervisorChecks.aligned(Fixtures.evidence(system: empty))
        #expect(oneEmpty.text == "Tracks aligned: a track is empty")
    }

    @Test("A clean status needs at least one status")
    func quietStatusNeedsStatus() {
        let check = SupervisorChecks.quietStatus(StatusTimeline())
        #expect(!check.passed)
        #expect(check.text == "Status stayed clean: no status was received")
        #expect(SupervisorChecks.quietStatus(StatusTimeline(samples: [Fixtures.status(0)])).passed)
    }

    @Test("Audio after an event needs enough track after it, with sound in it")
    func audioAfter() {
        let evidence = Fixtures.evidence(
            system: TrackEvidence(adts: Fixtures.adtsTrack(seconds: 30), decoded: Fixtures.tone(seconds: 30, silences: [20 ... 30]))
        )
        let mic = SupervisorChecks.audioAfter(evidence, .mic, from: 21, event: "the wake")
        #expect(mic.passed)
        #expect(mic.text == "Mic has audio in the 9 s after the wake (peak -40 dBFS)")
        let system = SupervisorChecks.audioAfter(evidence, .system, from: 21, event: "the wake")
        #expect(!system.passed)
        let late = SupervisorChecks.audioAfter(evidence, .mic, from: 29, event: "the wake")
        #expect(late.text == "Mic has audio after the wake: only 1.0 s recorded after it")
        #expect(!late.passed)
    }
}
