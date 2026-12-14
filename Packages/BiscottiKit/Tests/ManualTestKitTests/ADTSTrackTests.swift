import Foundation
import ManualTestKit
import Testing

@Suite("ADTS track measurement (port of Tools/aac_track_report.py)")
struct ADTSTrackTests {
    @Test("Duration is frames × 1024 / sample rate")
    func duration() {
        let track = ADTSTrack(parsing: ScenarioFixtures.adtsData(frames: 47))
        #expect(track.error == nil)
        #expect(track.sampleRate == 24000)
        #expect(track.frameSizes.count == 47)
        #expect(abs(track.duration - 47.0 * 1024 / 24000) < 1e-9)
    }

    @Test("Reads the sample rate from the header's frequency index")
    func sampleRateFromHeader() {
        let data = Data(ScenarioFixtures.adtsFrame(length: 30, rateIndex: 3) + ScenarioFixtures.adtsFrame(length: 30, rateIndex: 3))
        let track = ADTSTrack(parsing: data)
        #expect(track.sampleRate == 48000)
        #expect(abs(track.duration - 2048.0 / 48000) < 1e-9)
    }

    @Test("Empty data parses with no error and no length")
    func empty() {
        let track = ADTSTrack(parsing: Data())
        #expect(track.error == nil)
        #expect(track.sampleRate == nil)
        #expect(track.duration == 0)
    }

    @Test("Garbage after good frames stops parsing with a sync error, keeping the frames")
    func lostSync() {
        let data = ScenarioFixtures.adtsData(frames: 3) + Data(repeating: 0x00, count: 10)
        let track = ADTSTrack(parsing: data)
        #expect(track.frameSizes.count == 3)
        #expect(track.error == "lost ADTS sync at byte 60 of 70")
    }

    @Test("A frame longer than the remaining bytes is reported as truncated")
    func truncated() {
        let data = Data(ScenarioFixtures.adtsFrame(length: 20).prefix(12))
        let track = ADTSTrack(parsing: data)
        #expect(track.frameSizes.isEmpty)
        #expect(track.error == "truncated frame at byte 0: declares 20 bytes but only 12 remain")
    }

    @Test("Fewer than a header's bytes at the end are trailing bytes")
    func trailingBytes() {
        let data = ScenarioFixtures.adtsData(frames: 2) + Data([0xFF, 0xF1, 0x00])
        let track = ADTSTrack(parsing: data)
        #expect(track.frameSizes.count == 2)
        #expect(track.error == "3 trailing bytes")
    }

    @Test("An invalid frequency index or a too-short frame length is an error")
    func badHeaders() {
        let badRate = ADTSTrack(parsing: Data(ScenarioFixtures.adtsFrame(length: 20, rateIndex: 13)))
        #expect(badRate.error == "invalid sample-rate index 13 at byte 0")

        var short = ScenarioFixtures.adtsFrame(length: 20)
        short[3] &= 0xFC
        short[4] = 0
        short[5] = 0x1F
        let badLength = ADTSTrack(parsing: Data(short))
        #expect(badLength.error == "bad frame length 0 at byte 0")
    }
}
