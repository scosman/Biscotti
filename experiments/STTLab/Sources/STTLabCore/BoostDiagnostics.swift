import Foundation

/// Count-only diagnostics from vocabulary boosting, written as `<mid>.boost.json`.
///
/// No transcript text, terms, or names: only word indices, scores, and counts.
/// Privacy: safe to commit.
public struct BoostDiagnostics: Codable, Sendable {
    /// Number of rescore windows.
    public var windows: Int
    /// Number of accepted decisions (HIGH + LOW).
    public var decisions: Int
    /// Number of HIGH-tier decisions.
    public var highCount: Int
    /// Number of LOW-tier decisions.
    public var lowCount: Int
    /// Wall-clock seconds spent in rescoring.
    public var rescoreSeconds: Double
    /// One entry per accepted decision.
    public var events: [BoostEvent]

    public init(
        windows: Int = 0,
        decisions: Int = 0,
        highCount: Int = 0,
        lowCount: Int = 0,
        rescoreSeconds: Double = 0,
        events: [BoostEvent] = []
    ) {
        self.windows = windows
        self.decisions = decisions
        self.highCount = highCount
        self.lowCount = lowCount
        self.rescoreSeconds = rescoreSeconds
        self.events = events
    }
}

/// One accepted boosting decision: word indices and scores, no text.
public struct BoostEvent: Codable, Sendable {
    public var wordStart: Int
    public var wordEnd: Int
    public var tier: String
    public var replacementScore: Float?
    public var originalScore: Float
    public var minProbability: Float
    public var originalFrequency: Int
    /// Index into the raw per-meeting vocabulary list (pre-filter).
    public var termIndex: Int?

    public init(
        wordStart: Int,
        wordEnd: Int,
        tier: String,
        replacementScore: Float?,
        originalScore: Float,
        minProbability: Float,
        originalFrequency: Int,
        termIndex: Int?
    ) {
        self.wordStart = wordStart
        self.wordEnd = wordEnd
        self.tier = tier
        self.replacementScore = replacementScore
        self.originalScore = originalScore
        self.minProbability = minProbability
        self.originalFrequency = originalFrequency
        self.termIndex = termIndex
    }
}
