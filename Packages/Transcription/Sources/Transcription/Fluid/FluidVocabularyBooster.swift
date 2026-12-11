import FluidAudio
import Foundation
import os.log

/// Vocabulary boosting for Parakeet Ultra via FluidAudio's CTC rescoring.
///
/// Two-tier gate: HIGH replaces the word outright; LOW writes `(original/term)`
/// so the user sees both. Thresholds tuned on 574 judged swaps across 16 meetings
/// (specs/projects/parakeet_vocab/eval_method.md, results.md).
///
/// Pure functions are public and unit-tested. The model-bound `boost` method
/// takes injected `CtcModels`.
@_spi(STTLab)
public enum FluidVocabularyBooster {
    private static let log = Logger(
        subsystem: "net.scosman.biscotti",
        category: "FluidVocabularyBooster"
    )

    // MARK: - Types

    /// Gate thresholds. Values from specs/projects/parakeet_vocab/results.md §4
    /// (method: eval_method.md). Change only with a new judged evaluation.
    public struct Gate: Sendable, Equatable {
        public var minTermLength = 4
        public var highMaxProbability: Float = 0.9
        public var highMinFit: Float = 0
        public var lowMaxProbability: Float = 0.99
        public var lowMinFit: Float = -1.5
        public var lowMaxOriginalFrequency = 5

        public init() {}

        public static let production = Gate()

        /// STTLab only: every candidate becomes HIGH (for tuning runs).
        @_spi(STTLab)
        public static let off = Gate(
            minTermLength: 0,
            highMaxProbability: .infinity,
            highMinFit: -.infinity,
            lowMaxProbability: 0,
            lowMinFit: 0,
            lowMaxOriginalFrequency: 0
        )

        public init(
            minTermLength: Int = 4,
            highMaxProbability: Float = 0.9,
            highMinFit: Float = 0,
            lowMaxProbability: Float = 0.99,
            lowMinFit: Float = -1.5,
            lowMaxOriginalFrequency: Int = 5
        ) {
            self.minTermLength = minTermLength
            self.highMaxProbability = highMaxProbability
            self.highMinFit = highMinFit
            self.lowMaxProbability = lowMaxProbability
            self.lowMinFit = lowMinFit
            self.lowMaxOriginalFrequency = lowMaxOriginalFrequency
        }
    }

    /// Whether a candidate is a confident replacement or an `(a/b)` marker.
    public enum Tier: String, Sendable, Codable, Equatable {
        case high
        case low
    }

    /// One rescorer result mapped to our word indices.
    public struct Candidate: Sendable, Equatable {
        /// Range of word indices in the original word list.
        public var wordRange: Range<Int>
        /// The vocabulary term (from the filtered list).
        public var term: String
        /// `RescoringResult.replacementScore` (CTC per-token average log-probability).
        public var fit: Float?
        /// `RescoringResult.originalScore`.
        public var originalScore: Float

        public init(wordRange: Range<Int>, term: String, fit: Float?, originalScore: Float) {
            self.wordRange = wordRange
            self.term = term
            self.fit = fit
            self.originalScore = originalScore
        }
    }

    /// A candidate that passed the gate.
    public struct Decision: Sendable, Equatable, Codable {
        public var candidate: Candidate
        public var tier: Tier
        /// Minimum `FluidWord.probability` over the replaced span.
        public var minProbability: Float
        /// Count of high-confidence occurrences of the original text in the meeting.
        public var originalFrequency: Int

        public init(candidate: Candidate, tier: Tier, minProbability: Float, originalFrequency: Int) {
            self.candidate = candidate
            self.tier = tier
            self.minProbability = minProbability
            self.originalFrequency = originalFrequency
        }
    }

    /// Result of the boosting pipeline.
    public struct Output: Sendable {
        /// Words after applying decisions.
        public var words: [FluidWord]
        /// Whether the pipeline ran (spec §3.2).
        public var applied: Bool
        /// Accepted decisions, for STTLab diagnostics.
        public var decisions: [Decision]
        /// Number of rescore windows.
        public var windows: Int
        /// Wall-clock seconds spent in rescoring.
        public var rescoreSeconds: Double
    }
}

// MARK: - Pure functions

public extension FluidVocabularyBooster {
    /// Filter vocabulary terms for the booster (spec §3.1).
    ///
    /// Drops terms with fewer than 4 letters and digits. Removes case-insensitive
    /// duplicates (keeps the first spelling). Preserves each term's original text.
    static func filterTerms(_ vocabulary: [String]) -> [String] {
        var seen = Set<String>()
        return vocabulary.filter { term in
            let letterDigitCount = term.count(where: { $0.isLetter || $0.isNumber })
            guard letterDigitCount >= 4 else { return false }
            let key = term.lowercased()
            guard !seen.contains(key) else { return false }
            seen.insert(key)
            return true
        }
    }

    /// Split word indices into windows of at most `maxSeconds`, cutting at the
    /// largest inter-word gap in the last third of each candidate window.
    static func makeWindows(words: [FluidWord], maxSeconds: Double = 30) -> [Range<Int>] {
        guard !words.isEmpty else { return [] }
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

    /// Build a closure that counts high-confidence occurrences of a span's
    /// normalized text in the full word list (eval_method.md §6).
    ///
    /// "Normalized" = lowercase letters and digits only.
    /// "High confidence" = every word in the original occurrence has probability >= 0.9.
    static func originalFrequency(words: [FluidWord]) -> (Range<Int>) -> Int {
        // Pre-compute normalized single-word texts and their confidence.
        let normalized = words.map { word in
            String(word.text.lowercased().filter { $0.isLetter || $0.isNumber })
        }

        return { range in
            guard range.lowerBound >= 0, range.upperBound <= words.count else { return 0 }
            let spanNorm = normalized[range].joined()
            guard !spanNorm.isEmpty else { return 0 }
            var count = 0
            // Slide a window of the same length over the word list.
            let len = range.count
            for idx in 0 ... (words.count - len) {
                let windowNorm = normalized[idx ..< (idx + len)].joined()
                guard windowNorm == spanNorm else { continue }
                // All words in this window must have probability >= 0.9.
                let allHighConf = words[idx ..< (idx + len)].allSatisfy { $0.probability >= 0.9 }
                if allHighConf { count += 1 }
            }
            return count
        }
    }

    /// Classify a candidate through the two-tier gate.
    ///
    /// Returns a `Decision` if the candidate passes HIGH or LOW, nil if dropped.
    static func classify(
        _ candidate: Candidate,
        words: [FluidWord],
        frequency: Int,
        gate: Gate
    ) -> Decision? {
        let range = candidate.wordRange
        guard range.lowerBound >= 0, range.upperBound <= words.count else { return nil }

        let termLength = candidate.term.count(where: { $0.isLetter || $0.isNumber })
        guard termLength >= gate.minTermLength else { return nil }

        let minProb = words[range].map(\.probability).min() ?? 1.0

        // Gate.off: every candidate becomes HIGH (STTLab tuning only).
        if gate == .off {
            return Decision(
                candidate: candidate,
                tier: .high,
                minProbability: minProb,
                originalFrequency: frequency
            )
        }

        // HIGH: term length >= 4, word probability < threshold, term fit > threshold
        if minProb < gate.highMaxProbability,
           let fit = candidate.fit,
           fit > gate.highMinFit
        {
            return Decision(
                candidate: candidate,
                tier: .high,
                minProbability: minProb,
                originalFrequency: frequency
            )
        }

        // LOW: not HIGH; probability < threshold, fit > threshold, frequency <= threshold
        if minProb < gate.lowMaxProbability,
           let fit = candidate.fit,
           fit > gate.lowMinFit,
           frequency <= gate.lowMaxOriginalFrequency
        {
            return Decision(
                candidate: candidate,
                tier: .low,
                minProbability: minProb,
                originalFrequency: frequency
            )
        }

        return nil
    }

    /// Remove overlapping decisions (sorted by start index, first wins).
    static func resolveOverlaps(_ decisions: [Decision]) -> [Decision] {
        let sorted = decisions.sorted { $0.candidate.wordRange.lowerBound < $1.candidate.wordRange.lowerBound }
        var result: [Decision] = []
        var nextAllowed = 0
        for decision in sorted {
            guard decision.candidate.wordRange.lowerBound >= nextAllowed else { continue }
            result.append(decision)
            nextAllowed = decision.candidate.wordRange.upperBound
        }
        return result
    }

    /// Apply decisions to the word list (spec §5 text rules).
    ///
    /// HIGH: replace the span with the term's words, preserving leading/trailing punctuation.
    /// LOW: replace the span with one `(original/term)` marker word.
    static func apply(_ decisions: [Decision], to words: [FluidWord]) -> [FluidWord] {
        guard !decisions.isEmpty, !words.isEmpty else { return words }
        let sorted = decisions.sorted { $0.candidate.wordRange.lowerBound < $1.candidate.wordRange.lowerBound }
        var result: [FluidWord] = []
        var nextOriginalIndex = 0

        for decision in sorted {
            let range = decision.candidate.wordRange
            guard range.lowerBound >= nextOriginalIndex,
                  range.upperBound <= words.count
            else { continue }

            // Copy original words before this decision.
            result.append(contentsOf: words[nextOriginalIndex ..< range.lowerBound])

            let replacedWords = Array(words[range])
            let spanStart = replacedWords.first?.start ?? 0
            let spanEnd = replacedWords.last?.end ?? spanStart
            let minProb = replacedWords.map(\.probability).min() ?? 1.0

            // Split leading punctuation from first word, trailing from last.
            let (leading, _) = splitLeadingPunctuation(replacedWords.first?.text ?? "")
            let (_, trailing) = splitTrailingPunctuation(replacedWords.last?.text ?? "")

            switch decision.tier {
            case .high:
                let newWords = splitReplacementText(
                    leading + decision.candidate.term + trailing,
                    start: spanStart,
                    end: spanEnd,
                    probability: minProb
                )
                result.append(contentsOf: newWords)

            case .low:
                // Build the core: span text without leading/trailing punctuation.
                let coreWords = replacedWords.map(\.text).joined(separator: " ")
                let core = stripLeadingPunctuation(stripTrailingPunctuation(coreWords))
                let marker = leading + "(" + core + "/" + decision.candidate.term + ")" + trailing
                result.append(FluidWord(
                    text: marker,
                    start: spanStart,
                    end: spanEnd,
                    probability: minProb
                ))
            }

            nextOriginalIndex = range.upperBound
        }

        // Copy remaining original words.
        if nextOriginalIndex < words.count {
            result.append(contentsOf: words[nextOriginalIndex...])
        }

        return result
    }
}

// MARK: - Model-bound

extension FluidVocabularyBooster {
    /// Run the full boosting pipeline on decoded words.
    ///
    /// Returns the updated words and diagnostics. If session creation fails,
    /// returns the original words with `applied = false` (never fails a
    /// transcription job). Once the session is created, `applied = true` even
    /// with zero replacements (spec §3.2). Architecture §2 step 1: create the
    /// session once, then loop windows with `rescore`.
    @_spi(STTLab)
    public static func boost(
        words: [FluidWord],
        samples: [Float],
        terms: [String],
        ctcModels: CtcModels,
        gate: Gate = .production
    ) async -> Output {
        let started = CFAbsoluteTimeGetCurrent()

        // Architecture §2 step 1: build session once for the whole job.
        guard let session = await createSession(terms: terms, ctcModels: ctcModels) else {
            let elapsed = CFAbsoluteTimeGetCurrent() - started
            return Output(
                words: words, applied: false, decisions: [],
                windows: 0, rescoreSeconds: elapsed
            )
        }

        var allDecisions: [Decision] = []
        let freqFn = originalFrequency(words: words)
        let windows = makeWindows(words: words)

        for window in windows {
            // FluidAudio's rescore absorbs per-window CTC inference failures
            // internally (returns nil, logged). Nil is indistinguishable from
            // "no matches", so we treat it as an empty result.
            let candidates = await rescoreWindow(
                words: words, window: window, samples: samples,
                terms: terms, session: session
            )
            for candidate in candidates {
                let freq = freqFn(candidate.wordRange)
                if let decision = classify(candidate, words: words, frequency: freq, gate: gate) {
                    allDecisions.append(decision)
                }
            }
        }

        let elapsed = CFAbsoluteTimeGetCurrent() - started
        let resolved = resolveOverlaps(allDecisions)
        let result = apply(resolved, to: words)

        log.info(
            "Vocabulary boosting: \(resolved.count) decision(s) (\(resolved.count(where: { $0.tier == .high })) HIGH, \(resolved.count(where: { $0.tier == .low })) LOW) in \(windows.count) window(s), \(String(format: "%.1f", elapsed))s"
        )

        // Spec §3.2: applied = true when the pipeline ran, even with 0 replacements.
        return Output(
            words: result,
            applied: true,
            decisions: resolved,
            windows: windows.count,
            rescoreSeconds: elapsed
        )
    }

    /// Create a vocabulary boosting session, returning nil on failure.
    private static func createSession(
        terms: [String], ctcModels: CtcModels
    ) async -> VocabularyBoostingSession? {
        let context = CustomVocabularyContext(
            terms: terms.map { CustomVocabularyTerm(text: $0) }
        )
        do {
            return try await VocabularyBoostingSession(
                vocabulary: context, ctcModels: ctcModels, thresholds: .default
            )
        } catch {
            log.warning("VocabularyBoostingSession init failed: \(error.localizedDescription)")
            return nil
        }
    }

    /// Rescore one window of words using an existing session.
    /// Returns candidates (not yet gated). Empty when no terms match or when
    /// FluidAudio absorbs a per-window inference failure (indistinguishable).
    private static func rescoreWindow(
        words: [FluidWord],
        window: Range<Int>,
        samples: [Float],
        terms: [String],
        session: VocabularyBoostingSession
    ) async -> [Candidate] {
        let totalDuration = Double(samples.count) / 16000.0
        let startTime = max(0, words[window.lowerBound].start - 0.5)
        let endTime = min(totalDuration, words[window.upperBound - 1].end + 0.5)
        let startSample = max(0, Int(startTime * 16000.0))
        let endSample = min(samples.count, max(startSample + 1, Int(endTime * 16000.0)))

        // One synthetic token per word (architecture §2 step 2).
        let slice = words[window]
        let timings = slice.map {
            TokenTiming(
                token: " " + $0.text, tokenId: -1,
                startTime: max(0, $0.start - startTime),
                endTime: max(0, $0.end - startTime),
                confidence: $0.probability
            )
        }

        let output = await session.rescore(
            text: slice.map(\.text).joined(separator: " "),
            tokenTimings: timings,
            audioSamples: Array(samples[startSample ..< endSample])
        )

        guard let output else { return [] }

        // Map results to candidates with absolute word indices.
        return output.replacements.compactMap { rep -> Candidate? in
            guard rep.shouldReplace,
                  let localRange = rep.wordRange,
                  let replacementWord = rep.replacementWord
            else { return nil }
            let absRange = (localRange.lowerBound + window.lowerBound)
                ..< (localRange.upperBound + window.lowerBound)
            guard absRange.lowerBound >= 0, absRange.upperBound <= words.count else { return nil }
            guard let term = terms.first(where: { $0.caseInsensitiveCompare(replacementWord) == .orderedSame })
            else { return nil }
            return Candidate(
                wordRange: absRange,
                term: term,
                fit: rep.replacementScore,
                originalScore: rep.originalScore
            )
        }
    }
}

// MARK: - Text helpers

extension FluidVocabularyBooster {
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

    /// Returns `(leadingPunctuation, rest)`.
    static func splitLeadingPunctuation(_ text: String) -> (String, String) {
        let idx = text.firstIndex(where: { $0.isLetter || $0.isNumber }) ?? text.endIndex
        return (String(text[text.startIndex ..< idx]), String(text[idx...]))
    }

    /// Returns `(rest, trailingPunctuation)`.
    static func splitTrailingPunctuation(_ text: String) -> (String, String) {
        let reversed = text.reversed()
        let idx = reversed.firstIndex(where: { $0.isLetter || $0.isNumber })
        guard let idx else { return ("", text) }
        let trailCount = reversed.distance(from: reversed.startIndex, to: idx)
        let splitPoint = text.index(text.endIndex, offsetBy: -trailCount)
        return (String(text[text.startIndex ..< splitPoint]), String(text[splitPoint...]))
    }

    /// Strip leading punctuation from a string (for the LOW-tier core text).
    static func stripLeadingPunctuation(_ text: String) -> String {
        splitLeadingPunctuation(text).1
    }

    /// Strip trailing punctuation from a string (for the LOW-tier core text).
    static func stripTrailingPunctuation(_ text: String) -> String {
        splitTrailingPunctuation(text).0
    }
}

// MARK: - Codable conformance for Candidate (needed by Decision)

extension FluidVocabularyBooster.Candidate: Codable {}
