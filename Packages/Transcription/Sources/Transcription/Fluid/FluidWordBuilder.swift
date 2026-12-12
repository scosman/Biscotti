/// Assembles raw ``FluidToken``s into ``FluidWord``s.
///
/// Pure, no FluidAudio dependency. The boundary rule matches FluidAudio's
/// `buildWordTimings(from:)`: a token starting with `▁` or whitespace starts
/// a new word, and a **bare boundary** token (only `▁` or whitespace, no
/// content after stripping) starts a new word at the next non-empty piece.
/// (Parakeet writes numbers as a bare `" "` then digit pieces.)
///
/// ## Documented differences from FluidAudio's `buildWordTimings`
///
/// These are intentional and tested by `FluidWordBuilderConformanceTests`:
///
/// 1. `<unk>` is skipped. FluidAudio skips only `<blank>`, `<pad>`, and empty.
/// 2. A new-word token whose stripped text is pure punctuation (e.g. `" -"`,
///    `" '"`) is appended to the previous word. No punctuation-only words.
/// 3. Word end = end of the last speech piece, not trailing punctuation
///    (fluid_v2 functional spec §4.2).
/// 4. Probability = mean of speech-piece confidences, clamped to [0.01, 1.0];
///    1.0 when no confidences are reported.
/// 5. Start and end times are enforced monotonic.
public enum FluidWordBuilder {
    // MARK: - Special tokens to skip

    private static let skipTokens: Set<String> = ["<blank>", "<pad>", "<unk>", ""]

    // MARK: - Public API

    /// Build words from a flat token stream.
    ///
    /// Each word's `end` is set to the last speech piece's end (not trailing
    /// punctuation). `probability` is the mean of speech-piece confidences,
    /// clamped to [0.01, 1.0], defaulting to 1.0 when no confidences are reported.
    /// Times are enforced monotonic.
    public static func words(from tokens: [FluidToken]) -> [FluidWord] {
        var result: [FluidWord] = []
        var builder: WordBuilder?
        // A bare boundary token (Parakeet emits " " before digits) marks the
        // next piece as a new word; without this, "about 5" became "about5".
        var pendingBoundary = false

        for token in tokens {
            guard !skipTokens.contains(token.text) else { continue }

            let startsNew = pendingBoundary || token.text.hasPrefix("▁") || token.text.hasPrefix(" ")
            let stripped = stripLeadingBoundary(token.text)
            guard !stripped.isEmpty else {
                if startsNew { pendingBoundary = true }
                continue
            }
            pendingBoundary = false

            let isSpeech = containsLetterOrDigit(stripped)

            if startsNew || builder == nil {
                // This token starts a new word.
                if isSpeech {
                    // Flush the current word.
                    if let pending = builder {
                        result.append(pending.flush(previousStart: result.last?.start))
                    }
                    builder = WordBuilder(text: stripped, start: token.start, token: token, isSpeech: true)
                } else {
                    // Pure-punctuation new-word token: append to previous word's text.
                    builder?.appendText(stripped)
                    // If no word is open, drop it (no punctuation-only words).
                }
            } else {
                // Continuation piece (no boundary marker): append to current word.
                builder?.append(text: stripped, token: token, isSpeech: isSpeech)
            }
        }

        // Flush the last word.
        if let pending = builder {
            result.append(pending.flush(previousStart: result.last?.start))
        }

        return result
    }

    // MARK: - Private helpers

    /// Strip one leading `▁` or whitespace character.
    private static func stripLeadingBoundary(_ text: String) -> String {
        if text.hasPrefix("▁") {
            return String(text.dropFirst())
        }
        if let first = text.first, first.isWhitespace {
            return String(text.dropFirst())
        }
        return text
    }

    /// A string contains at least one Unicode letter or digit.
    private static func containsLetterOrDigit(_ text: String) -> Bool {
        text.contains(where: { $0.isLetter || $0.isNumber })
    }
}

// MARK: - Word accumulator

private struct WordBuilder {
    var text: String
    var start: Double
    var speechEnd: Double
    var speechConfidences: [Float]

    init(text: String, start: Double, token: FluidToken, isSpeech: Bool) {
        self.text = text
        self.start = start
        speechEnd = isSpeech ? token.end : token.start
        speechConfidences = isSpeech ? (token.confidence.map { [$0] } ?? []) : []
    }

    mutating func append(text piece: String, token: FluidToken, isSpeech: Bool) {
        text += piece
        if isSpeech {
            speechEnd = token.end
            if let conf = token.confidence { speechConfidences.append(conf) }
        }
    }

    /// Append text only (pure punctuation appended to current word, no timing update).
    mutating func appendText(_ piece: String) {
        text += piece
    }

    func flush(previousStart: Double?) -> FluidWord {
        // Monotonic: start >= previous word's start
        var adjustedStart = start
        if let prev = previousStart {
            adjustedStart = max(adjustedStart, prev)
        }
        // end >= start
        let adjustedEnd = max(speechEnd, adjustedStart)

        let probability: Float
        if speechConfidences.isEmpty {
            probability = 1.0
        } else {
            let mean = speechConfidences.reduce(0, +) / Float(speechConfidences.count)
            probability = min(max(mean, 0.01), 1.0)
        }

        return FluidWord(
            text: text,
            start: adjustedStart,
            end: adjustedEnd,
            probability: probability
        )
    }
}
