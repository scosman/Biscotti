import FluidAudio
import Foundation
import os.log

/// Vocabulary boosting for Parakeet Ultra via FluidAudio's CTC rescoring.
///
/// After Parakeet decoding, if vocabulary is non-empty and the detected language
/// is English, this loads the CTC model, runs `VocabularyBoostingSession.rescore`,
/// and splices replacements into the word list. FluidAudio ignores terms shorter
/// than 3 characters; Biscotti sends them anyway (Whisper still uses them).
///
/// The splice is pure and unit-testable; the session interaction needs models.
@_spi(STTLab)
public enum FluidVocabularyBooster {
    private static let log = Logger(
        subsystem: "net.scosman.biscotti",
        category: "FluidVocabularyBooster"
    )

    /// A replacement produced by vocabulary boosting rescoring.
    /// Maps directly from FluidAudio's `VocabularyBoostingOutput.Replacement`.
    public struct Replacement: Sendable, Equatable {
        /// Range of word indices in the original word list that this replaces.
        public var wordRange: Range<Int>

        /// The replacement text (the vocabulary term).
        public var text: String

        public init(wordRange: Range<Int>, text: String) {
            self.wordRange = wordRange
            self.text = text
        }
    }

    // MARK: - Splice (pure)

    /// Splice vocabulary replacements into the word list.
    ///
    /// Each replacement's `wordRange` indexes the original `words` array.
    /// The replaced range becomes one or more words that inherit the original
    /// range's start and end times, with times spread evenly by character count.
    /// Probability = minimum over the replaced words.
    ///
    /// Replacements must be sorted by `wordRange.lowerBound` and non-overlapping.
    public static func splice(
        words: [FluidWord],
        replacements: [Replacement]
    ) -> [FluidWord] {
        guard !replacements.isEmpty, !words.isEmpty else { return words }

        var result: [FluidWord] = []
        var nextOriginalIndex = 0

        for replacement in replacements {
            let range = replacement.wordRange
            guard range.lowerBound >= nextOriginalIndex,
                  range.upperBound <= words.count
            else { continue }

            // Copy original words before this replacement.
            result.append(contentsOf: words[nextOriginalIndex ..< range.lowerBound])

            // Build replacement words.
            let replacedWords = Array(words[range])
            let rangeStart = replacedWords.first?.start ?? 0
            let rangeEnd = replacedWords.last?.end ?? rangeStart
            let minProbability = replacedWords.map(\.probability).min() ?? 1.0

            let newWords = splitReplacementText(
                replacement.text,
                start: rangeStart,
                end: rangeEnd,
                probability: minProbability
            )
            result.append(contentsOf: newWords)

            nextOriginalIndex = range.upperBound
        }

        // Copy remaining original words.
        if nextOriginalIndex < words.count {
            result.append(contentsOf: words[nextOriginalIndex...])
        }

        return result
    }

    /// Split replacement text into words and distribute time evenly by character count.
    static func splitReplacementText(
        _ text: String,
        start: Double,
        end: Double,
        probability: Float
    ) -> [FluidWord] {
        let parts = text.split(separator: " ", omittingEmptySubsequences: true)
            .map(String.init)
        guard !parts.isEmpty else { return [] }

        let totalChars = parts.reduce(0) { $0 + $1.count }
        guard totalChars > 0 else { return [] }

        let duration = end - start
        var currentStart = start
        var result: [FluidWord] = []

        for part in parts {
            let fraction = Double(part.count) / Double(totalChars)
            let partDuration = duration * fraction
            let partEnd = currentStart + partDuration
            result.append(FluidWord(
                text: part,
                start: currentStart,
                end: partEnd,
                probability: probability
            ))
            currentStart = partEnd
        }

        return result
    }

    // MARK: - Session (requires models)

    // swiftlint:disable function_parameter_count

    /// Run vocabulary boosting on a Parakeet transcript.
    ///
    /// Returns the updated words and whether any replacements were applied.
    /// If no replacements are found, returns the original words unchanged.
    ///
    /// - Parameter thresholds: Rescoring thresholds. Defaults to FluidAudio's
    ///   vocabulary-size defaults. Use `cbw: 0, minSimilarity: 0.7` for stricter
    ///   precision (fewer false replacements). See `results/vocabulary.md`.
    @_spi(STTLab)
    public static func boost(
        words: [FluidWord],
        tokens: [FluidToken],
        samples: [Float],
        vocabulary: [String],
        model: FluidModel,
        thresholds: VocabularyBoostingSession.Thresholds = .default,
        status _: @escaping @Sendable (String) -> Void
    ) async throws -> (words: [FluidWord], applied: Bool) {
        // swiftlint:enable function_parameter_count
        guard let boostDir = FluidModelStore.boostingDirectory(for: model) else {
            log.warning("No boosting directory for \(model.id)")
            return (words, false)
        }

        // Load the CTC model.
        log.info("Loading CTC model for vocabulary boosting")
        let ctcModels = try await CtcModels.load(from: boostDir)

        // Build vocabulary context from terms.
        let terms = vocabulary.map { CustomVocabularyTerm(text: $0) }
        let context = CustomVocabularyContext(terms: terms)
        let session = try await VocabularyBoostingSession(
            vocabulary: context,
            ctcModels: ctcModels,
            thresholds: thresholds
        )

        // Reconstruct the text and token timings for rescoring.
        // VocabularyBoostingSession.rescore needs the full text and the raw
        // tokenTimings (with ▁ markers) from the Parakeet decode.
        let fullText = tokens.map(\.text).joined()
        let tokenTimings = tokens.map { tok in
            TokenTiming(
                token: tok.text,
                tokenId: -1,
                startTime: tok.start,
                endTime: tok.end,
                confidence: tok.confidence ?? 1.0
            )
        }

        log.info("Running vocabulary boosting rescore with \(vocabulary.count) term(s)")
        let output = await session.rescore(
            text: fullText,
            tokenTimings: tokenTimings,
            audioSamples: samples
        )

        // `applied` means the boosting pipeline ran (functional spec §6.2 /
        // fluid_engine.md §11): the app records the sent terms as vocabularyUsed.
        // It does NOT mean the rescorer made >= 1 replacement.
        guard let output, !output.replacements.isEmpty else {
            log.info("Vocabulary boosting: pipeline ran, no replacements found")
            return (words, true)
        }

        let replacements = mapReplacements(output.replacements, wordCount: words.count)
        guard !replacements.isEmpty else {
            log.info("Vocabulary boosting: no valid replacements after mapping")
            return (words, true)
        }

        let spliced = splice(words: words, replacements: replacements)
        log.info("Vocabulary boosting: applied \(replacements.count) replacement(s)")
        return (spliced, true)
    }

    /// Map FluidAudio rescoring replacements to our `Replacement` type, sorted by position.
    private static func mapReplacements(
        _ raw: [VocabularyRescorer.RescoringResult],
        wordCount: Int
    ) -> [Replacement] {
        raw.compactMap { rep -> Replacement? in
            guard rep.shouldReplace,
                  let replacementWord = rep.replacementWord,
                  let range = rep.wordRange
            else { return nil }
            guard range.lowerBound >= 0, range.upperBound <= wordCount else { return nil }
            return Replacement(wordRange: range, text: replacementWord)
        }.sorted { $0.wordRange.lowerBound < $1.wordRange.lowerBound }
    }
}
