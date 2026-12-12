/// A raw token piece from FluidAudio, before word assembly.
///
/// Pure value type with no FluidAudio dependency. Tokens are assembled
/// into ``FluidWord``s by ``FluidWordBuilder``.
public struct FluidToken: Sendable, Codable, Equatable {
    /// Raw text piece, including the `▁` boundary marker.
    public var text: String

    /// Absolute start time in seconds.
    public var start: Double

    /// Absolute end time in seconds.
    public var end: Double

    /// Model confidence for this token, nil when the family reports none.
    public var confidence: Float?

    public init(text: String, start: Double, end: Double, confidence: Float? = nil) {
        self.text = text
        self.start = start
        self.end = end
        self.confidence = confidence
    }
}

/// A word assembled from one or more ``FluidToken``s.
///
/// Text has **no** leading space (the bridge adds one for SpeakerKit).
/// `end` uses the punctuation-end rule: the last speech piece's end,
/// not trailing punctuation's end.
public struct FluidWord: Sendable, Codable, Equatable {
    public var text: String
    public var start: Double
    public var end: Double
    public var probability: Float

    public init(text: String, start: Double, end: Double, probability: Float) {
        self.text = text
        self.start = start
        self.end = end
        self.probability = probability
    }
}

/// The output of ``FluidSTT``: raw tokens, assembled words, language label,
/// and timing metadata.
@_spi(STTLab)
public struct FluidTranscript: Sendable, Codable {
    /// Raw tokens from FluidAudio (kept for STTLab analysis).
    public var tokens: [FluidToken]

    /// Words after ``FluidWordBuilder``.
    public var words: [FluidWord]

    /// BCP-47 language code (e.g. "en") or "unknown".
    public var language: String

    /// Confidence of the language detection, nil when not available.
    public var languageConfidence: Double?

    /// Time spent loading the model, in seconds.
    public var loadSeconds: Double

    /// Time spent decoding, in seconds.
    public var decodeSeconds: Double

    /// Whether vocabulary boosting was applied to this transcript.
    /// `true` = boosting ran and spliced replacements; `false` = boosting was
    /// skipped (non-English, empty vocabulary, or no model support); `nil` = unknown
    /// (pre-Phase 8 transcripts or non-Parakeet engines).
    public var vocabularyApplied: Bool?

    /// Accepted boosting decisions (STTLab diagnostics only). Empty by default;
    /// not sent over XPC.
    @_spi(STTLab)
    public var boostDecisions: [FluidVocabularyBooster.Decision] = []

    /// Number of rescore windows used by vocabulary boosting (STTLab diagnostics).
    @_spi(STTLab)
    public var boostWindows: Int = 0

    /// Wall-clock seconds spent in vocabulary rescoring (STTLab diagnostics).
    @_spi(STTLab)
    public var boostRescoreSeconds: Double = 0

    public init(
        tokens: [FluidToken],
        words: [FluidWord],
        language: String,
        languageConfidence: Double?,
        loadSeconds: Double,
        decodeSeconds: Double,
        vocabularyApplied: Bool? = nil,
        boostDecisions: [FluidVocabularyBooster.Decision] = [],
        boostWindows: Int = 0,
        boostRescoreSeconds: Double = 0
    ) {
        self.tokens = tokens
        self.words = words
        self.language = language
        self.languageConfidence = languageConfidence
        self.loadSeconds = loadSeconds
        self.decodeSeconds = decodeSeconds
        self.vocabularyApplied = vocabularyApplied
        self.boostDecisions = boostDecisions
        self.boostWindows = boostWindows
        self.boostRescoreSeconds = boostRescoreSeconds
    }
}
