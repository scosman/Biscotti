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

// MARK: - Experimental pipeline (STTLab, parakeet_vocab_explore)

@_spi(STTLab)
public extension FluidVocabularyBooster {
    /// How token timings are handed to the rescorer.
    enum TokenMode: String, Sendable {
        /// Raw decoder tokens (the Phase 8 path). FluidAudio groups them into
        /// words with its own rules, which do not match `FluidWordBuilder`, so
        /// `wordRange` indexes a different word list than the one we splice.
        case raw
        /// One synthetic token per `FluidWord`: the rescorer's word list is
        /// ours by construction, so `wordRange` indexes our words.
        case word
    }

    /// Options for the experimental boost pipeline.
    struct ExperimentOptions: Sendable {
        public var tokenMode: TokenMode
        /// Rescore in windows of at most this many seconds (cut at the
        /// largest word gap). Nil rescores the whole audio in one call.
        public var windowSeconds: Double?
        public var ctcVariant: CtcModelVariant
        public var thresholds: VocabularyBoostingSession.Thresholds

        public init(
            tokenMode: TokenMode,
            windowSeconds: Double?,
            ctcVariant: CtcModelVariant,
            thresholds: VocabularyBoostingSession.Thresholds
        ) {
            self.tokenMode = tokenMode
            self.windowSeconds = windowSeconds
            self.ctcVariant = ctcVariant
            self.thresholds = thresholds
        }
    }

    /// Count-only diagnostics (no transcript text).
    struct ExperimentDiagnostics: Sendable, Codable {
        public var windows = 0
        public var replacements = 0
        /// Replacements whose `originalWord` does not match the words we splice over.
        public var spanMismatches = 0
        public var multiWordSpans = 0
        public var rescoreSeconds = 0.0
        /// One entry per accepted replacement: indices and scores only.
        public var events: [ExperimentEvent] = []
    }

    /// One accepted replacement: word indices and rescorer scores, no text.
    struct ExperimentEvent: Sendable, Codable {
        public var wordStart: Int
        public var wordEnd: Int
        public var originalScore: Float
        public var replacementScore: Float?
        public var minProbability: Float
        public var termIndex: Int?
    }

    /// Run boosting with experiment options. Loads (and downloads if needed)
    /// the CTC model into FluidAudio's default cache.
    static func boostExperiment(
        words: [FluidWord],
        tokens: [FluidToken],
        samples: [Float],
        vocabulary: [String],
        options: ExperimentOptions
    ) async throws -> (words: [FluidWord], diagnostics: ExperimentDiagnostics) {
        var diag = ExperimentDiagnostics()
        guard !words.isEmpty, !vocabulary.isEmpty else { return (words, diag) }

        let ctcModels = try await CtcModels.downloadAndLoad(variant: options.ctcVariant)
        // "Text|alias1|alias2" adds aliases (experiment syntax).
        let context = CustomVocabularyContext(terms: vocabulary.map { entry in
            let parts = entry.split(separator: "|").map(String.init)
            return CustomVocabularyTerm(
                text: parts[0], aliases: parts.count > 1 ? Array(parts.dropFirst()) : nil
            )
        })
        let session = try await VocabularyBoostingSession(
            vocabulary: context, ctcModels: ctcModels, thresholds: options.thresholds
        )

        let started = Date()
        // (word offset, rescorer results) per rescore call.
        var batches: [(offset: Int, results: [VocabularyRescorer.RescoringResult])] = []

        switch options.tokenMode {
        case .raw:
            // Phase 8 path: whole audio, raw tokens, raw text.
            let output = await session.rescore(
                text: tokens.map(\.text).joined(),
                tokenTimings: tokens.map {
                    TokenTiming(
                        token: $0.text, tokenId: -1, startTime: $0.start,
                        endTime: $0.end, confidence: $0.confidence ?? 1.0
                    )
                },
                audioSamples: samples
            )
            batches.append((0, output?.replacements ?? []))

        case .word:
            for window in makeWindows(words: words, maxSeconds: options.windowSeconds) {
                let results = await rescoreWordWindow(
                    session: session, words: words, window: window, samples: samples
                )
                batches.append((window.lowerBound, results))
            }
        }
        diag.windows = batches.count

        var all: [Replacement] = []
        for batch in batches {
            for rep in batch.results where rep.shouldReplace {
                guard let local = rep.wordRange, let text = rep.replacementWord else { continue }
                let range = (local.lowerBound + batch.offset) ..< (local.upperBound + batch.offset)
                guard range.lowerBound >= 0, range.upperBound <= words.count else { continue }
                record(rep, range: range, words: words, vocabulary: vocabulary, diag: &diag)
                all.append(Replacement(wordRange: range, text: text))
            }
        }

        diag.rescoreSeconds = Date().timeIntervalSince(started)
        all.sort { $0.wordRange.lowerBound < $1.wordRange.lowerBound }
        return (splice(words: words, replacements: all), diag)
    }

    /// Rescore one window of words with one synthetic token per word and
    /// segment-local timings over the window's audio (plus 0.5 s padding).
    private static func rescoreWordWindow(
        session: VocabularyBoostingSession,
        words: [FluidWord],
        window: Range<Int>,
        samples: [Float]
    ) async -> [VocabularyRescorer.RescoringResult] {
        let sampleRate = 16000.0
        let pad = 0.5
        let total = Double(samples.count) / sampleRate
        let startTime = max(0, words[window.lowerBound].start - pad)
        let endTime = min(total, words[window.upperBound - 1].end + pad)
        let startSample = max(0, Int(startTime * sampleRate))
        let endSample = min(samples.count, max(startSample + 1, Int(endTime * sampleRate)))
        let slice = words[window]
        let timings = slice.map {
            TokenTiming(
                token: " " + $0.text, tokenId: -1,
                startTime: max(0, $0.start - startTime), endTime: max(0, $0.end - startTime),
                confidence: $0.probability
            )
        }
        let output = await session.rescore(
            text: slice.map(\.text).joined(separator: " "),
            tokenTimings: timings,
            audioSamples: Array(samples[startSample ..< endSample])
        )
        return output?.replacements ?? []
    }

    private static func record(
        _ rep: VocabularyRescorer.RescoringResult,
        range: Range<Int>,
        words: [FluidWord],
        vocabulary: [String],
        diag: inout ExperimentDiagnostics
    ) {
        diag.events.append(.init(
            wordStart: range.lowerBound,
            wordEnd: range.upperBound,
            originalScore: rep.originalScore,
            replacementScore: rep.replacementScore,
            minProbability: words[range].map(\.probability).min() ?? 1,
            termIndex: vocabulary.firstIndex {
                $0.split(separator: "|").first.map(String.init)?.lowercased()
                    == rep.replacementWord?.lowercased()
            }
        ))
        diag.replacements += 1
        if range.count > 1 { diag.multiWordSpans += 1 }
        let ours = normalizeForCompare(words[range].map(\.text).joined(separator: " "))
        if ours != normalizeForCompare(rep.originalWord) { diag.spanMismatches += 1 }
    }

    private static func normalizeForCompare(_ text: String) -> String {
        String(text.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    /// Split word indices into windows of at most `maxSeconds`, cutting at the
    /// largest inter-word gap in the last third of each window.
    static func makeWindows(words: [FluidWord], maxSeconds: Double?) -> [Range<Int>] {
        guard let maxSeconds, !words.isEmpty else { return words.isEmpty ? [] : [0 ..< words.count] }
        var windows: [Range<Int>] = []
        var start = 0
        while start < words.count {
            var end = start + 1
            while end < words.count, words[end].end - words[start].start <= maxSeconds {
                end += 1
            }
            if end < words.count {
                // Cut at the largest gap among boundaries in the last third.
                let lower = start + max(1, (end - start) * 2 / 3)
                var best = end
                var bestGap = -Double.infinity
                for cut in lower ... end where cut > start && cut < words.count {
                    let gap = words[cut].start - words[cut - 1].end
                    if gap > bestGap { bestGap = gap; best = cut }
                }
                end = best
            }
            windows.append(start ..< end)
            start = end
        }
        return windows
    }
}
