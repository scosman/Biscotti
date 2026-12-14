import Foundation
import ManualTestKit

/// Builders for the recording-analysis tests: ADTS bytes, decoded tones,
/// log lines in the real formats, and whole scenario evidence.
enum ScenarioFixtures {
    static let rate = 24000
    static let rateIndex: UInt8 = 6 // 24000 Hz in the ADTS table

    /// One ADTS frame of `length` bytes (header + zero payload).
    static func adtsFrame(length: Int, rateIndex: UInt8 = rateIndex) -> [UInt8] {
        precondition(length >= 7 && length < 1 << 13)
        var frame = [UInt8](repeating: 0, count: length)
        frame[0] = 0xFF
        frame[1] = 0xF1
        frame[2] = (1 << 6) | (rateIndex << 2) // AAC LC
        frame[3] = (1 << 6) | UInt8((length >> 11) & 0x03) // mono
        frame[4] = UInt8((length >> 3) & 0xFF)
        frame[5] = UInt8((length & 0x07) << 5) | 0x1F
        frame[6] = 0xFC
        return frame
    }

    /// ADTS bytes of `frames` frames of `length` bytes each.
    static func adtsData(frames: Int, length: Int = 20) -> Data {
        Data((0 ..< frames).flatMap { _ in adtsFrame(length: length) })
    }

    /// A parsed track of about `seconds` at 24 kHz.
    static func adtsTrack(seconds: Double) -> ADTSTrack {
        ADTSTrack(parsing: adtsData(frames: Int((seconds * Double(rate) / 1024).rounded())))
    }

    /// A decoded track: a sine at `frequency` (amplitude 0.01), silent in
    /// each of `silences` (seconds from the start).
    static func tone(
        seconds: Double,
        frequency: Double = SupervisorChecks.toneFrequency,
        silences: [ClosedRange<Double>] = []
    ) -> DecodedTrack {
        let sampleRate = Double(rate)
        let samples = (0 ..< Int(seconds * sampleRate)).map { index -> Float in
            let time = Double(index) / sampleRate
            if silences.contains(where: { $0.contains(time) }) { return 0 }
            return Float(sin(2 * .pi * frequency * time)) * 0.01
        }
        return DecodedTrack(sampleRate: sampleRate, samples: samples)
    }

    static func track(seconds: Double, frequency: Double = SupervisorChecks.toneFrequency) -> TrackEvidence {
        TrackEvidence(adts: adtsTrack(seconds: seconds), decoded: tone(seconds: seconds, frequency: frequency))
    }

    /// The parts' lines, in order (instead of a long `+` chain, which is
    /// slow to type-check).
    static func lines(_ parts: [LogLine]...) -> [LogLine] {
        parts.flatMap(\.self)
    }

    /// A Supervisor-category line.
    static func line(_ time: TimeInterval, _ message: String, category: String = "Supervisor") -> LogLine {
        LogLine(time: time, category: category, message: message)
    }

    /// The lines every recording logs at start.
    static let startLines = [
        line(-0.5, "Supervisor started"),
        line(-0.4, "Listener registered: default output device"),
        line(-0.4, "Listener registered: default input device"),
        line(-0.4, "Listener registered: coreaudiod restarted"),
        line(0.6, "Check system: keep"),
        line(0.6, "Check mic: keep")
    ]

    /// A reconnect of `track` at `time`: start, returned, recovered.
    static func reconnect(_ track: String, time: TimeInterval, reason: String, mode: String = "followRoute") -> [LogLine] {
        [
            line(time, "Reconnect \(track) start: mode=\(mode) reason=\(reason) attempt=1"),
            line(time + 0.2, "Reconnect \(track) returned in 0.20s; waiting for audio"),
            line(time + 0.5, "Reconnect \(track) recovered after 0.50s, 1 attempt(s)")
        ]
    }

    static func poke(_ time: TimeInterval, _ reason: String, structural: String, mode: String = "followRoute") -> LogLine {
        line(time, "Poke: \(reason) structural=[\(structural)] mode=\(mode)")
    }

    static func status(_ time: TimeInterval, reconnecting: Bool = false, _ warnings: Set<CaptureWarningName> = []) -> StatusSample {
        StatusSample(time: time, reconnecting: reconnecting, warnings: warnings)
    }

    static func evidence(
        seconds: Double = 30,
        micSeconds: Double? = nil,
        system: TrackEvidence? = nil,
        mic: TrackEvidence? = nil,
        lines: [LogLine] = [],
        timeline: [StatusSample] = [ScenarioFixtures.status(0)]
    ) -> ScenarioEvidence {
        ScenarioEvidence(
            mic: mic ?? track(seconds: micSeconds ?? seconds),
            system: system ?? track(seconds: seconds),
            log: SupervisorLog(lines: Self.lines(startLines, lines)),
            timeline: StatusTimeline(samples: timeline)
        )
    }
}
