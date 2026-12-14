import Foundation
import ManualTestKit
import Testing

@Suite("Decoded track: audio presence and tone pitch")
struct DecodedTrackTests {
    @Test("Measures a steady tone's frequency within 0.5 %", arguments: [440.0, 401.0, 479.0, 1000.0])
    func toneFrequency(frequency: Double) throws {
        let track = ScenarioFixtures.tone(seconds: 3, frequency: frequency)
        let measured = try #require(track.toneFrequency(in: 0.5 ... 2.5))
        #expect(abs(measured - frequency) / frequency < 0.005)
    }

    /// A reconnect's gap fill or a restarted tone leaves silence inside a
    /// window; an average over the window would read about 4 % low.
    @Test("A gap inside the window does not pull the frequency down")
    func gapInWindow() throws {
        let track = ScenarioFixtures.tone(seconds: 8, silences: [3 ... 3.3, 5 ... 6.5])
        let measured = try #require(track.toneFrequency(in: 0.5 ... 7.5))
        #expect(abs(measured - 440) / 440 < 0.005)
    }

    @Test("Codec-level noise around zero does not add crossings")
    func noiseIgnored() throws {
        let clean = ScenarioFixtures.tone(seconds: 2)
        // ±0.0002 jitter (2 % of the tone's peak) alternating sample by sample.
        let noisy = DecodedTrack(
            sampleRate: clean.sampleRate,
            samples: clean.samples.enumerated().map { index, sample in sample + (index.isMultiple(of: 2) ? 0.0002 : -0.0002) }
        )
        let measured = try #require(noisy.toneFrequency(in: 0 ... 2))
        #expect(abs(measured - 440) < 2)
    }

    @Test("Silence and a too-short window have no tone")
    func noTone() {
        let silent = ScenarioFixtures.tone(seconds: 2, silences: [0 ... 2])
        #expect(silent.toneFrequency(in: 0 ... 2) == nil)
        let tone = ScenarioFixtures.tone(seconds: 2)
        #expect(tone.toneFrequency(in: 1 ... 1.002) == nil)
    }

    @Test("Peak covers only the window, and silence peaks at zero")
    func peak() {
        let track = ScenarioFixtures.tone(seconds: 4, silences: [2 ... 4])
        #expect(abs(track.peak(in: 0 ... 2) - 0.01) < 0.0001)
        #expect(track.peak(in: 2.1 ... 4) == 0)
    }

    @Test("Windows are clamped to the track")
    func clamped() {
        let track = ScenarioFixtures.tone(seconds: 1)
        #expect(track.samples(in: -1 ... 0.5).count == 12000)
        #expect(track.samples(in: 0.5 ... 9).count == 12000)
        #expect(track.samples(in: 2 ... 3).isEmpty)
        #expect(DecodedTrack(sampleRate: 0, samples: []).samples(in: 0 ... 1).isEmpty)
    }

    @Test("Tail is the last seconds, or the whole track when shorter")
    func tail() {
        let track = ScenarioFixtures.tone(seconds: 10)
        #expect(track.duration == 10)
        #expect(track.tail(3) == 7 ... 10)
        #expect(track.tail(30) == 0 ... 10)
    }
}
