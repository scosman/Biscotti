/// Splits a flat ``FluidWord`` list into segments for paragraph breaks.
///
/// Pure, no FluidAudio dependency. Segmenting controls readability (paragraph
/// breaks after speaker attribution), not word or speaker accuracy.
/// Algorithm specified in `fluid_engine.md` §6.
public enum FluidSegmenter {
    /// Tunable segmenting parameters.
    public struct Parameters: Sendable, Codable, Equatable {
        /// Split at any gap at least this long.
        public var pauseSplitSeconds: Double
        /// Split after sentence-final punctuation once the segment reaches this duration.
        public var sentenceSplitMinSeconds: Double
        /// Hard cap on segment duration.
        public var maxSegmentSeconds: Double

        public init(pauseSplitSeconds: Double, sentenceSplitMinSeconds: Double, maxSegmentSeconds: Double) {
            self.pauseSplitSeconds = pauseSplitSeconds
            self.sentenceSplitMinSeconds = sentenceSplitMinSeconds
            self.maxSegmentSeconds = maxSegmentSeconds
        }

        /// Tuned values (Phase 5, Cohere Nano). See `specs/projects/fluid_v2/results/segmenting.md`.
        public static let tuned = Parameters(
            pauseSplitSeconds: 3.0,
            sentenceSplitMinSeconds: 8.0,
            maxSegmentSeconds: 30.0
        )
    }

    /// Sentence-final punctuation characters (ignoring trailing quotes/brackets).
    private static let sentenceEnders: Set<Character> = [
        ".", "?", "!", "\u{2026}", // …
        "\u{3002}", // 。
        "\u{FF1F}", // ？
        "\u{FF01}" // ！
    ]

    /// Characters stripped from the end before checking for sentence-final punctuation.
    private static let trailingIgnored: Set<Character> = [
        "\"", "'", "\u{201C}", "\u{201D}", // " "
        "\u{2018}", "\u{2019}", // ' '
        ")", "]", "}", "\u{300D}", "\u{300F}" // 」 』
    ]

    /// Segment a flat word list into groups.
    public static func segments(_ words: [FluidWord], _ params: Parameters) -> [[FluidWord]] {
        guard !words.isEmpty else { return [] }

        var result: [[FluidWord]] = []
        var current: [FluidWord] = []

        for word in words {
            // Rule 1: pause split
            if let last = current.last {
                let gap = word.start - last.end
                if gap >= params.pauseSplitSeconds {
                    result.append(current)
                    current = []
                }
            }

            // Rule 3: max cap -- check before appending
            if !current.isEmpty {
                let segStart = current[0].start
                let wouldSpan = word.end - segStart
                if wouldSpan > params.maxSegmentSeconds {
                    // Split at the best boundary inside the current segment.
                    let splitIndex = bestBoundary(in: current, params: params)
                    if let idx = splitIndex, idx < current.count - 1 {
                        result.append(Array(current[...idx]))
                        current = Array(current[(idx + 1)...])
                    } else {
                        // No good split point: flush all before this word.
                        result.append(current)
                        current = []
                    }
                }
            }

            current.append(word)

            // Rule 2: sentence split after reaching minimum duration
            let segDuration = word.end - current[0].start
            if segDuration >= params.sentenceSplitMinSeconds, endsWithSentencePunctuation(word.text) {
                result.append(current)
                current = []
            }
        }

        // Flush remaining words.
        if !current.isEmpty {
            result.append(current)
        }

        return result
    }

    // MARK: - Private helpers

    /// Whether text ends with sentence-final punctuation (ignoring trailing
    /// quotes and brackets).
    private static func endsWithSentencePunctuation(_ text: String) -> Bool {
        var trimmed = text
        while let last = trimmed.last, trailingIgnored.contains(last) {
            trimmed.removeLast()
        }
        guard let last = trimmed.last else { return false }
        return sentenceEnders.contains(last)
    }

    /// Find the best split point inside a segment for the max-cap rule.
    /// Returns the index of the last word in the first part, or nil.
    ///
    /// Priority: last sentence end, then largest inter-word gap, then nil
    /// (caller splits just before the current word).
    private static func bestBoundary(
        in words: [FluidWord], params _: Parameters
    ) -> Int? {
        guard words.count >= 2 else { return nil }

        // Last sentence end
        for wordIndex in stride(from: words.count - 1, through: 0, by: -1)
            where endsWithSentencePunctuation(words[wordIndex].text)
        {
            return wordIndex
        }

        // Largest inter-word gap
        var bestGap = -1.0
        var bestIdx: Int?
        for wordIndex in 0 ..< (words.count - 1) {
            let gap = words[wordIndex + 1].start - words[wordIndex].end
            if gap > bestGap {
                bestGap = gap
                bestIdx = wordIndex
            }
        }

        return bestIdx
    }
}
