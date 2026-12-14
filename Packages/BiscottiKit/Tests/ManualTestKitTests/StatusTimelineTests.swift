import Foundation
import ManualTestKit
import Testing

@Suite("Status timeline")
struct StatusTimelineTests {
    private typealias Fixtures = ScenarioFixtures

    @Test("Keeps one sample per change")
    func dedupes() {
        var timeline = StatusTimeline()
        timeline.append(Fixtures.status(0))
        timeline.append(Fixtures.status(0.25))
        timeline.append(Fixtures.status(1, reconnecting: true))
        timeline.append(Fixtures.status(1.25, reconnecting: true))
        timeline.append(Fixtures.status(2, [.silentMicAudio]))
        let times = timeline.samples.map(\.time)
        #expect(times == [0, 1, 2])
        #expect(timeline.everReconnecting)
        #expect(timeline.last == Fixtures.status(2, [.silentMicAudio]))
    }

    @Test("Warnings in a range include one already showing at its start")
    func warningsInRange() {
        let timeline = StatusTimeline(samples: [
            Fixtures.status(0),
            Fixtures.status(5, [.silentSystemAudio]),
            Fixtures.status(10),
            Fixtures.status(12, [.noMicAudio])
        ])
        #expect(timeline.warnings(until: 5).isEmpty)
        #expect(timeline.warnings(from: 7, until: 8) == [.silentSystemAudio])
        #expect(timeline.warnings(from: 10, until: 12).isEmpty)
        #expect(timeline.warnings() == [.silentSystemAudio, .noMicAudio])
    }

    @Test("First shown and first cleared, from a time on")
    func shownAndCleared() {
        let timeline = StatusTimeline(samples: [
            Fixtures.status(0),
            Fixtures.status(5, [.silentMicAudio]),
            Fixtures.status(9),
            Fixtures.status(20, [.silentMicAudio])
        ])
        #expect(timeline.firstShown(.silentMicAudio) == 5)
        #expect(timeline.firstShown(.silentMicAudio, after: 6) == 6)
        #expect(timeline.firstShown(.silentMicAudio, after: 10) == 20)
        #expect(timeline.firstShown(.noMicAudio) == nil)
        #expect(timeline.firstCleared(.silentMicAudio, after: 5) == 9)
        #expect(timeline.firstCleared(.silentMicAudio, after: 21) == nil)
    }

    @Test("Summary and description name the state and warnings")
    func text() {
        #expect(Fixtures.status(0).summary == "recording, no warnings")
        #expect(Fixtures.status(0, reconnecting: true, [.silentSystemAudio, .noMicAudio]).summary
            == "reconnecting, noMicAudio, silentSystemAudio")
        let timeline = StatusTimeline(samples: [Fixtures.status(0), Fixtures.status(12.34, reconnecting: true)])
        #expect(timeline.description == "   +0.0s recording, no warnings\n  +12.3s reconnecting, no warnings")
    }
}
