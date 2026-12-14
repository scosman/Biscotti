import Foundation

/// One recorded track, as measured after the scenario stopped.
public struct TrackEvidence: Sendable, Equatable {
    /// The ADTS frame measurement; nil when the file could not be read.
    public let adts: ADTSTrack?
    /// The decoded audio; nil when it could not be decoded.
    public let decoded: DecodedTrack?

    public init(adts: ADTSTrack?, decoded: DecodedTrack?) {
        self.adts = adts
        self.decoded = decoded
    }
}

/// Everything a scenario check looks at: both tracks, the audiocapture log
/// and the status line's history, all timed from the recording's start.
public struct ScenarioEvidence: Sendable, Equatable {
    public let mic: TrackEvidence
    public let system: TrackEvidence
    public let log: SupervisorLog
    public let timeline: StatusTimeline

    public init(mic: TrackEvidence, system: TrackEvidence, log: SupervisorLog, timeline: StatusTimeline) {
        self.mic = mic
        self.system = system
        self.log = log
        self.timeline = timeline
    }

    func track(_ track: CaptureTrack) -> TrackEvidence {
        track == .mic ? mic : system
    }
}

/// One pass/fail line of a scenario's verdict.
public struct ScenarioCheck: Sendable, Equatable {
    public let passed: Bool
    public let text: String

    public init(passed: Bool, _ text: String) {
        self.passed = passed
        self.text = text
    }

    public static func pass(_ text: String) -> ScenarioCheck {
        ScenarioCheck(passed: true, text)
    }

    public static func fail(_ text: String) -> ScenarioCheck {
        ScenarioCheck(passed: false, text)
    }
}

/// A scenario's checks and informational notes, turned into its outcome.
public struct ScenarioVerdict: Sendable, Equatable {
    public var checks: [ScenarioCheck]
    public var notes: [String]

    public init(checks: [ScenarioCheck], notes: [String] = []) {
        self.checks = checks
        self.notes = notes
    }

    public var passed: Bool {
        !checks.isEmpty && checks.allSatisfy(\.passed)
    }

    /// The outcome: a headline, one line per check, then the notes; the
    /// status history and log lines go to the copyable excerpt.
    public func outcome(evidence: ScenarioEvidence?) -> ScenarioOutcome {
        let failed = checks.count(where: { !$0.passed })
        var lines = [passed ? "PASS" : "FAIL: \(failed) of \(checks.count) checks failed"]
        lines += checks.map { ($0.passed ? "✓ " : "✗ ") + $0.text }
        if !notes.isEmpty {
            lines.append("Notes:")
            lines += notes.map { "· " + $0 }
        }
        var excerpt: String?
        if let evidence {
            excerpt = "Status line over time:\n" + evidence.timeline.description
                + "\n\nAudiocapture log:\n" + evidence.log.excerpt()
        }
        return ScenarioOutcome(passed: passed, detail: lines.joined(separator: "\n"), logExcerpt: excerpt)
    }
}
