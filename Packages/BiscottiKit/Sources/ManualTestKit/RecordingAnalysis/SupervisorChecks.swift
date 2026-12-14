import Foundation

/// The building-block checks the route-supervisor scenarios combine.
public enum SupervisorChecks {
    /// The test tone the app plays through the default output, so the
    /// system track has known content.
    public static let toneFrequency: Double = 440
    /// How far the tone's measured pitch may stray (3 %; a 44.1 kHz stream
    /// read as 48 kHz is off by 8.8 %).
    public static let toneTolerance = 0.03
    /// The most mic − system may differ by (seconds).
    public static let alignmentTolerance: TimeInterval = 0.1
    /// A peak above this (−80 dBFS) is audio; gap fill writes exact zeros.
    public static let audioFloor: Float = 0.0001

    /// The log holds this recording's `Supervisor started` line, so its
    /// other checks are reading a real log (an empty log would pass "no
    /// reconnects").
    public static func logRead(_ log: SupervisorLog) -> ScenarioCheck {
        let started = log.lines.contains { $0.category == "Supervisor" && $0.message == "Supervisor started" }
        return started
            ? .pass("Audiocapture log read (\(log.lines.count) lines)")
            : .fail("Audiocapture log read: no `Supervisor started` line among \(log.lines.count) lines")
    }

    /// Both tracks parsed, and mic − system is within `tolerance`.
    public static func aligned(_ evidence: ScenarioEvidence, tolerance: TimeInterval = alignmentTolerance) -> ScenarioCheck {
        guard let mic = evidence.mic.adts, let system = evidence.system.adts else {
            return .fail("Tracks aligned: a track file is missing or unreadable")
        }
        if let error = mic.error ?? system.error {
            return .fail("Tracks aligned: a track is damaged (\(error))")
        }
        guard !mic.frameSizes.isEmpty, !system.frameSizes.isEmpty else {
            return .fail("Tracks aligned: a track is empty")
        }
        let drift = mic.duration - system.duration
        let text = String(
            format: "Tracks aligned: mic %.2f s, system %.2f s (mic − system %+.2f s, limit ±%.2f s)",
            mic.duration, system.duration, drift, tolerance
        )
        return ScenarioCheck(passed: abs(drift) <= tolerance, text)
    }

    /// The track lengths and drift, as a note for scenarios that do not
    /// check alignment.
    public static func lengthsNote(_ evidence: ScenarioEvidence) -> String {
        guard let mic = evidence.mic.adts?.duration, let system = evidence.system.adts?.duration else {
            return "Track lengths: a track file is missing or unreadable"
        }
        return String(format: "Track lengths: mic %.2f s, system %.2f s (mic − system %+.2f s)", mic, system, mic - system)
    }

    /// No reconnect attempts on either track.
    public static func noReconnects(_ log: SupervisorLog) -> ScenarioCheck {
        let mic = log.reconnectReasons(.mic)
        let system = log.reconnectReasons(.system)
        guard mic.isEmpty, system.isEmpty else {
            return .fail("No reconnects: mic \(describe(mic)), system \(describe(system))")
        }
        return .pass("No reconnects")
    }

    /// No gap fills on either track.
    public static func noGapFills(_ log: SupervisorLog) -> ScenarioCheck {
        let fills = log.gapFills(.mic).map { ("mic", $0) } + log.gapFills(.system).map { ("system", $0) }
        guard fills.isEmpty else {
            let list = fills.map { "\($0.0) " + String(format: "%.2f s", $0.1) }.joined(separator: ", ")
            return .fail("No gap fills: \(list)")
        }
        return .pass("No gap fills")
    }

    /// Every reconnect at or after `after` ended with `recovered`.
    public static func allRecovered(_ log: SupervisorLog, after: TimeInterval = -.infinity) -> ScenarioCheck {
        let open = log.unrecoveredTracks(after: after).map(\.rawValue)
        guard open.isEmpty else {
            return .fail("Every reconnect recovered: still recovering at stop: \(open.joined(separator: ", "))")
        }
        return .pass("Every reconnect recovered")
    }

    /// No listener left failed.
    public static func listenersHealthy(_ log: SupervisorLog) -> ScenarioCheck {
        let failed = log.unresolvedListenerFailures
        guard failed.isEmpty else {
            return .fail("Listeners registered: failed without recovery: \(failed.joined(separator: ", "))")
        }
        return .pass("Listeners registered (no unrecovered failure)")
    }

    /// The status line never showed `reconnecting` or a warning outside `allowed`.
    public static func quietStatus(_ timeline: StatusTimeline, allowed: Set<CaptureWarningName> = []) -> ScenarioCheck {
        guard !timeline.samples.isEmpty else {
            return .fail("Status stayed clean: no status was received")
        }
        let shown = timeline.warnings().subtracting(allowed).map(\.rawValue).sorted()
        var problems = shown
        if timeline.everReconnecting { problems.insert("reconnecting", at: 0) }
        guard problems.isEmpty else {
            return .fail("Status stayed clean: showed \(problems.joined(separator: ", "))")
        }
        return .pass("Status stayed clean (recording, no warnings)")
    }

    /// When recording stopped, the status was `recording` with no missing-audio warning.
    public static func endedHealthy(_ timeline: StatusTimeline) -> ScenarioCheck {
        guard let last = timeline.last else {
            return .fail("Status at stop: no status was received")
        }
        let missing: Set<CaptureWarningName> = [.noMicAudio, .noSystemAudio]
        let healthy = !last.reconnecting && last.warnings.isDisjoint(with: missing)
        return ScenarioCheck(passed: healthy, "Status at stop: \(last.summary)")
    }

    /// The system track holds the test tone, at the right pitch, in each window.
    public static func tone(
        _ system: TrackEvidence,
        windows: [(name: String, window: ClosedRange<TimeInterval>)]
    ) -> ScenarioCheck {
        guard let decoded = system.decoded else {
            return .fail("Test tone at \(Int(toneFrequency)) Hz: the system track could not be decoded")
        }
        var parts: [String] = []
        var passed = true
        for (name, window) in windows {
            guard window.upperBound - window.lowerBound >= 1, window.upperBound <= decoded.duration else {
                parts.append("\(name): not recorded")
                passed = false
                continue
            }
            guard let frequency = decoded.toneFrequency(in: window) else {
                parts.append("\(name): no tone")
                passed = false
                continue
            }
            let error = abs(frequency - toneFrequency) / toneFrequency
            if error > toneTolerance { passed = false }
            parts.append("\(name) " + String(format: "%.0f Hz", frequency))
        }
        return ScenarioCheck(passed: passed, "Test tone at \(Int(toneFrequency)) Hz: " + parts.joined(separator: ", "))
    }

    /// The last `seconds` of `track` hold audio (not silence or gap fill).
    public static func audioAtEnd(_ evidence: ScenarioEvidence, _ track: CaptureTrack, seconds: TimeInterval = 5) -> ScenarioCheck {
        guard let decoded = evidence.track(track).decoded else {
            return .fail("\(track.rawValue.capitalized) has audio at the end: the track could not be decoded")
        }
        let peak = decoded.peak(in: decoded.tail(seconds))
        return ScenarioCheck(
            passed: peak > audioFloor,
            "\(track.rawValue.capitalized) has audio in its last \(Int(seconds)) s (\(level(peak)))"
        )
    }

    /// `track` has audio from `from` (track time) to its end, and at least
    /// `minimum` seconds of it.
    public static func audioAfter(
        _ evidence: ScenarioEvidence,
        _ track: CaptureTrack,
        from: TimeInterval,
        event: String,
        minimum: TimeInterval = 2
    ) -> ScenarioCheck {
        let name = track.rawValue.capitalized
        guard let decoded = evidence.track(track).decoded else {
            return .fail("\(name) has audio after \(event): the track could not be decoded")
        }
        let length = decoded.duration - from
        guard length >= minimum else {
            return .fail(String(format: "\(name) has audio after \(event): only %.1f s recorded after it", max(0, length)))
        }
        let peak = decoded.peak(in: from ... decoded.duration)
        return ScenarioCheck(
            passed: peak > audioFloor,
            "\(name) has audio in the \(Int(length)) s after \(event) (\(level(peak)))"
        )
    }

    /// `peak -32 dBFS` or `digital silence`.
    static func level(_ peak: Float) -> String {
        peak > 0 ? String(format: "peak %.0f dBFS", 20 * log10(Double(peak))) : "digital silence"
    }

    /// `none` or `2 (structural poke, retry 2)`.
    static func describe(_ reasons: [String]) -> String {
        reasons.isEmpty ? "none" : "\(reasons.count) (\(reasons.joined(separator: ", ")))"
    }
}
