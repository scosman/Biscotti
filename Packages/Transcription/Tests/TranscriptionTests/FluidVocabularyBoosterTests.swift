import Foundation
import Testing
@_spi(STTLab) @testable import Transcription

// MARK: - Filter terms

@Suite("FluidVocabularyBooster.filterTerms")
struct FilterTermsTests {
    @Test("Drops terms with fewer than 4 letters and digits")
    func dropsShortTerms() {
        let terms = ["AI", "foo", "bar", "LangGraph", "ML", "BERT", "a--b"]
        let result = FluidVocabularyBooster.filterTerms(terms)
        // "AI" = 2, "foo" = 3, "bar" = 3, "ML" = 2, "BERT" = 4, "a--b" = 2
        #expect(result == ["LangGraph", "BERT"])
    }

    @Test("Deduplicates case-insensitive, keeps first spelling")
    func deduplicatesCaseInsensitive() {
        let terms = ["LangGraph", "langgraph", "LANGGRAPH"]
        let result = FluidVocabularyBooster.filterTerms(terms)
        #expect(result == ["LangGraph"])
    }

    @Test("Keeps original casing of each term")
    func keepsOriginalCasing() {
        let terms = ["PyTorch", "TensorFlow"]
        let result = FluidVocabularyBooster.filterTerms(terms)
        #expect(result == ["PyTorch", "TensorFlow"])
    }

    @Test("Empty input returns empty")
    func emptyInput() {
        #expect(FluidVocabularyBooster.filterTerms([]).isEmpty)
    }

    @Test("Counts only letters and digits for length")
    func countsLettersAndDigitsOnly() {
        // "A-B-C" has 3 letters, should be dropped
        // "A-B-C-D" has 4 letters, should pass
        let terms = ["A-B-C", "A-B-C-D"]
        let result = FluidVocabularyBooster.filterTerms(terms)
        #expect(result == ["A-B-C-D"])
    }
}

// MARK: - Make windows

@Suite("FluidVocabularyBooster.makeWindows")
struct MakeWindowsTests {
    private func word(at time: Double, duration: Double = 1.0) -> FluidWord {
        FluidWord(text: "w", start: time, end: time + duration, probability: 0.5)
    }

    @Test("Empty words returns no windows")
    func emptyWords() {
        let result = FluidVocabularyBooster.makeWindows(words: [])
        #expect(result.isEmpty)
    }

    @Test("Single word returns one window")
    func singleWord() {
        let words = [word(at: 0)]
        let result = FluidVocabularyBooster.makeWindows(words: words)
        #expect(result == [0 ..< 1])
    }

    @Test("Words within 30s fit in one window")
    func allFitInOneWindow() {
        let words = (0 ..< 10).map { word(at: Double($0) * 2.0, duration: 1.0) }
        let result = FluidVocabularyBooster.makeWindows(words: words)
        #expect(result == [0 ..< 10])
    }

    @Test("Splits at largest gap in last third")
    func splitsAtLargestGap() {
        // 32 words at 1s each = 32s. The window must split.
        // Words 0-29 span 30s. Word 30 starts at 30.0.
        // The last third of [0..30] is [20..30].
        // Insert a large gap between words 25 and 26.
        var words: [FluidWord] = []
        for idx in 0 ..< 32 {
            let start = Double(idx) * 1.0 + (idx > 25 ? 2.0 : 0.0) // gap after 25
            words.append(FluidWord(text: "w", start: start, end: start + 0.5, probability: 0.5))
        }
        let result = FluidVocabularyBooster.makeWindows(words: words)
        // First window should end at or near 26 (the gap is at 25→26).
        #expect(result.count >= 2)
        #expect(result[0].upperBound <= 27)
    }
}

// MARK: - Original frequency

@Suite("FluidVocabularyBooster.originalFrequency")
struct OriginalFrequencyTests {
    private func word(_ text: String, prob: Float = 0.95) -> FluidWord {
        FluidWord(text: text, start: 0, end: 1, probability: prob)
    }

    @Test("Counts high-confidence matches with normalized text")
    func countsHighConfidenceMatches() {
        let words = [
            word("hello"), word("HELLO"), word("Hello,"),
            word("world"), word("hello", prob: 0.5)
        ]
        let freq = FluidVocabularyBooster.originalFrequency(words: words)
        // "hello" normalized = "hello". Words 0, 1, 2 ("Hello," -> "hello") have prob >= 0.9.
        // Word 4 has prob 0.5, doesn't count.
        #expect(freq(0 ..< 1) == 3) // "hello"
    }

    @Test("Low-confidence words not counted")
    func lowConfidenceNotCounted() {
        let words = [word("test", prob: 0.3), word("test", prob: 0.3)]
        let freq = FluidVocabularyBooster.originalFrequency(words: words)
        #expect(freq(0 ..< 1) == 0)
    }

    @Test("Multi-word span matches concatenated normalized text")
    func multiWordSpan() {
        let words = [word("lang"), word("graph"), word("lang"), word("graph")]
        let freq = FluidVocabularyBooster.originalFrequency(words: words)
        // "langgraph" appears at indices 0..2 and 2..4
        #expect(freq(0 ..< 2) == 2)
    }
}

// MARK: - Classify

@Suite("FluidVocabularyBooster.classify")
struct ClassifyTests {
    private let gate = FluidVocabularyBooster.Gate.production

    private func word(_ text: String, prob: Float) -> FluidWord {
        FluidWord(text: text, start: 0, end: 1, probability: prob)
    }

    @Test("HIGH tier: probability < 0.9, fit > 0, term length >= 4")
    func classifyHigh() {
        let words = [word("test", prob: 0.5)]
        let candidate = FluidVocabularyBooster.Candidate(
            wordRange: 0 ..< 1, term: "Test", fit: 0.5, originalScore: -1.0
        )
        let result = FluidVocabularyBooster.classify(candidate, words: words, frequency: 0, gate: gate)
        #expect(result?.tier == .high)
    }

    @Test("LOW tier: probability 0.9..0.99, fit > -1.5, frequency <= 5")
    func classifyLow() {
        let words = [word("test", prob: 0.95)]
        let candidate = FluidVocabularyBooster.Candidate(
            wordRange: 0 ..< 1, term: "Test", fit: -1.0, originalScore: -2.0
        )
        let result = FluidVocabularyBooster.classify(candidate, words: words, frequency: 3, gate: gate)
        #expect(result?.tier == .low)
    }

    @Test("Dropped: probability >= 0.99")
    func dropHighConfidence() {
        let words = [word("test", prob: 0.995)]
        let candidate = FluidVocabularyBooster.Candidate(
            wordRange: 0 ..< 1, term: "Test", fit: 0.5, originalScore: -1.0
        )
        let result = FluidVocabularyBooster.classify(candidate, words: words, frequency: 0, gate: gate)
        #expect(result == nil)
    }

    @Test("Dropped: missing fit (nil)")
    func dropMissingFit() {
        let words = [word("test", prob: 0.5)]
        let candidate = FluidVocabularyBooster.Candidate(
            wordRange: 0 ..< 1, term: "Test", fit: nil, originalScore: -1.0
        )
        let result = FluidVocabularyBooster.classify(candidate, words: words, frequency: 0, gate: gate)
        #expect(result == nil)
    }

    @Test("Dropped: term shorter than 4 letters/digits")
    func dropShortTerm() {
        let words = [word("hi", prob: 0.5)]
        let candidate = FluidVocabularyBooster.Candidate(
            wordRange: 0 ..< 1, term: "Hi!", fit: 0.5, originalScore: -1.0
        )
        let result = FluidVocabularyBooster.classify(candidate, words: words, frequency: 0, gate: gate)
        #expect(result == nil)
    }

    @Test("LOW dropped when frequency > 5")
    func dropLowHighFrequency() {
        let words = [word("test", prob: 0.95)]
        let candidate = FluidVocabularyBooster.Candidate(
            wordRange: 0 ..< 1, term: "Test", fit: -1.0, originalScore: -2.0
        )
        let result = FluidVocabularyBooster.classify(candidate, words: words, frequency: 6, gate: gate)
        #expect(result == nil)
    }

    @Test("HIGH threshold edge: probability exactly 0.9 is not HIGH")
    func highThresholdEdge() {
        let words = [word("test", prob: 0.9)]
        let candidate = FluidVocabularyBooster.Candidate(
            wordRange: 0 ..< 1, term: "Test", fit: 0.5, originalScore: -1.0
        )
        let result = FluidVocabularyBooster.classify(candidate, words: words, frequency: 0, gate: gate)
        // prob == 0.9 (not < 0.9), so not HIGH, but could be LOW
        #expect(result?.tier == .low)
    }

    @Test("HIGH threshold edge: fit exactly 0 is not HIGH (must be > 0)")
    func highFitEdge() {
        let words = [word("test", prob: 0.5)]
        let candidate = FluidVocabularyBooster.Candidate(
            wordRange: 0 ..< 1, term: "Test", fit: 0, originalScore: -1.0
        )
        let result = FluidVocabularyBooster.classify(candidate, words: words, frequency: 0, gate: gate)
        // fit == 0 (not > 0), so not HIGH, but could be LOW
        #expect(result?.tier == .low)
    }
}

// MARK: - Resolve overlaps

@Suite("FluidVocabularyBooster.resolveOverlaps")
struct ResolveOverlapsTests {
    private func decision(range: Range<Int>, tier: FluidVocabularyBooster.Tier = .high) -> FluidVocabularyBooster.Decision {
        FluidVocabularyBooster.Decision(
            candidate: FluidVocabularyBooster.Candidate(
                wordRange: range, term: "T", fit: 0.5, originalScore: -1.0
            ),
            tier: tier,
            minProbability: 0.5,
            originalFrequency: 0
        )
    }

    @Test("Non-overlapping decisions are all kept")
    func nonOverlapping() {
        let decisions = [decision(range: 0 ..< 2), decision(range: 3 ..< 5)]
        let result = FluidVocabularyBooster.resolveOverlaps(decisions)
        #expect(result.count == 2)
    }

    @Test("First wins on overlap")
    func firstWins() {
        let decisions = [decision(range: 0 ..< 3), decision(range: 2 ..< 5)]
        let result = FluidVocabularyBooster.resolveOverlaps(decisions)
        #expect(result.count == 1)
        #expect(result[0].candidate.wordRange == 0 ..< 3)
    }

    @Test("Adjacent (non-overlapping) are kept")
    func adjacent() {
        let decisions = [decision(range: 0 ..< 2), decision(range: 2 ..< 4)]
        let result = FluidVocabularyBooster.resolveOverlaps(decisions)
        #expect(result.count == 2)
    }
}

// MARK: - Apply decisions

@Suite("FluidVocabularyBooster.apply")
struct ApplyTests {
    private func word(_ text: String, start: Double = 0, end: Double = 1, prob: Float = 0.5) -> FluidWord {
        FluidWord(text: text, start: start, end: end, probability: prob)
    }

    private func highDecision(range: Range<Int>, term: String) -> FluidVocabularyBooster.Decision {
        FluidVocabularyBooster.Decision(
            candidate: FluidVocabularyBooster.Candidate(
                wordRange: range, term: term, fit: 0.5, originalScore: -1.0
            ),
            tier: .high,
            minProbability: 0.5,
            originalFrequency: 0
        )
    }

    private func lowDecision(range: Range<Int>, term: String) -> FluidVocabularyBooster.Decision {
        FluidVocabularyBooster.Decision(
            candidate: FluidVocabularyBooster.Candidate(
                wordRange: range, term: term, fit: -0.5, originalScore: -1.0
            ),
            tier: .low,
            minProbability: 0.5,
            originalFrequency: 2
        )
    }

    @Test("HIGH with trailing punctuation preserves it")
    func highTrailingPunctuation() {
        let words = [word("fresco.", start: 1, end: 2, prob: 0.4)]
        let decisions = [highDecision(range: 0 ..< 1, term: "Fresko")]
        let result = FluidVocabularyBooster.apply(decisions, to: words)
        #expect(result.count == 1)
        #expect(result[0].text == "Fresko.")
    }

    @Test("HIGH with leading punctuation preserves it")
    func highLeadingPunctuation() {
        let words = [word("\"fresco", start: 1, end: 2, prob: 0.4)]
        let decisions = [highDecision(range: 0 ..< 1, term: "Fresko")]
        let result = FluidVocabularyBooster.apply(decisions, to: words)
        #expect(result.count == 1)
        #expect(result[0].text == "\"Fresko")
    }

    @Test("HIGH multi-word term distributes time by character count")
    func highMultiWordTerm() {
        let words = [word("lanegraph,", start: 0, end: 3, prob: 0.4)]
        let decisions = [highDecision(range: 0 ..< 1, term: "Lane Graph")]
        let result = FluidVocabularyBooster.apply(decisions, to: words)
        // "Lane" (4 chars) + " " + "Graph," (6 chars) = 10 chars total
        // But splitReplacementText splits on space: "Lane" and "Graph,"
        #expect(result.count == 2)
        #expect(result[0].text == "Lane")
        #expect(result[1].text == "Graph,")
    }

    @Test("LOW marker text is (original/term) format")
    func lowMarkerText() {
        let words = [word("fresco.", start: 1, end: 2, prob: 0.4)]
        let decisions = [lowDecision(range: 0 ..< 1, term: "Fresko")]
        let result = FluidVocabularyBooster.apply(decisions, to: words)
        #expect(result.count == 1)
        #expect(result[0].text == "(fresco/Fresko).")
    }

    @Test("LOW spans the whole original range timing")
    func lowSpanTiming() {
        let words = [
            word("gonna", start: 1, end: 2, prob: 0.4),
            word("get", start: 2, end: 3, prob: 0.6)
        ]
        let decisions = [lowDecision(range: 0 ..< 2, term: "Gonaget")]
        let result = FluidVocabularyBooster.apply(decisions, to: words)
        #expect(result.count == 1)
        #expect(result[0].text == "(gonna get/Gonaget)")
        #expect(result[0].start == 1.0)
        #expect(result[0].end == 3.0)
    }

    @Test("Probability minimum over the replaced span")
    func probabilityMinimum() {
        let words = [
            word("a", start: 0, end: 1, prob: 0.8),
            word("b", start: 1, end: 2, prob: 0.3)
        ]
        let decisions = [highDecision(range: 0 ..< 2, term: "AB")]
        let result = FluidVocabularyBooster.apply(decisions, to: words)
        #expect(result[0].probability == 0.3)
    }

    @Test("Several decisions applied correctly")
    func severalDecisions() {
        let words = [
            word("a", start: 0, end: 1),
            word("nvidia", start: 1, end: 2, prob: 0.4),
            word("b", start: 2, end: 3),
            word("pytorch,", start: 3, end: 4, prob: 0.95)
        ]
        let decisions = [
            highDecision(range: 1 ..< 2, term: "NVIDIA"),
            lowDecision(range: 3 ..< 4, term: "PyTorch")
        ]
        let result = FluidVocabularyBooster.apply(decisions, to: words)
        #expect(result.count == 4)
        #expect(result[0].text == "a")
        #expect(result[1].text == "NVIDIA")
        #expect(result[2].text == "b")
        #expect(result[3].text == "(pytorch/PyTorch),")
    }

    @Test("Out-of-range decision is skipped")
    func outOfRangeGuard() {
        let words = [word("hello")]
        let decisions = [highDecision(range: 0 ..< 5, term: "NVIDIA")]
        let result = FluidVocabularyBooster.apply(decisions, to: words)
        #expect(result == words)
    }

    @Test("Empty decisions returns original words")
    func emptyDecisions() {
        let words = [word("hello")]
        let result = FluidVocabularyBooster.apply([], to: words)
        #expect(result == words)
    }

    @Test("LOW with leading and trailing punctuation")
    func lowLeadingAndTrailingPunctuation() {
        let words = [word("\"fresco,\"", start: 1, end: 2, prob: 0.4)]
        let decisions = [lowDecision(range: 0 ..< 1, term: "Fresko")]
        let result = FluidVocabularyBooster.apply(decisions, to: words)
        #expect(result.count == 1)
        #expect(result[0].text == "\"(fresco/Fresko),\"")
    }
}

// MARK: - SpeechEngine vocabulary capability

@Suite("SpeechEngine vocabulary capability")
struct SpeechEngineVocabularyTests {
    @Test("Whisper supports custom vocabulary")
    func whisperSupports() {
        #expect(SpeechEngine.whisper.supportsCustomVocabulary == true)
    }

    @Test("Parakeet supports custom vocabulary (two-tier gate)")
    func parakeetSupports() {
        #expect(SpeechEngine.parakeet.supportsCustomVocabulary == true)
    }

    @Test("Apple does not support custom vocabulary")
    func appleNoSupport() {
        #expect(SpeechEngine.apple.supportsCustomVocabulary == false)
    }

    @Test("Cohere does not support custom vocabulary")
    func cohereNoSupport() {
        #expect(SpeechEngine.cohere.supportsCustomVocabulary == false)
    }
}

// MARK: - TranscriptResult vocabularyApplied field

@Suite("TranscriptResult vocabularyApplied field")
struct TranscriptResultVocabularyTests {
    @Test("vocabularyApplied defaults to nil")
    func defaultsToNil() {
        let result = TranscriptResult(
            transcriptionMethodId: "test",
            language: "en",
            speakerCount: 1,
            segments: [],
            processingDuration: 1.0
        )
        #expect(result.vocabularyApplied == nil)
    }

    @Test("vocabularyApplied round-trips through Codable")
    func roundTrips() throws {
        let result = TranscriptResult(
            transcriptionMethodId: "test",
            language: "en",
            speakerCount: 1,
            segments: [],
            processingDuration: 1.0,
            vocabularyApplied: true
        )
        let data = try JSONEncoder().encode(result)
        let decoded = try JSONDecoder().decode(TranscriptResult.self, from: data)
        #expect(decoded.vocabularyApplied == true)
    }

    @Test("vocabularyApplied absent in JSON decodes as nil")
    func absentDecodesAsNil() throws {
        // Encode without vocabularyApplied, then decode
        let result = TranscriptResult(
            transcriptionMethodId: "test",
            language: "en",
            speakerCount: 1,
            segments: [],
            processingDuration: 1.0
        )
        let data = try JSONEncoder().encode(result)
        // Remove the vocabularyApplied key from JSON to simulate old data
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json.removeValue(forKey: "vocabularyApplied")
        let modifiedData = try JSONSerialization.data(withJSONObject: json)
        let decoded = try JSONDecoder().decode(TranscriptResult.self, from: modifiedData)
        #expect(decoded.vocabularyApplied == nil)
    }
}

// MARK: - Gate.off (STTLab)

@Suite("FluidVocabularyBooster.Gate.off")
struct GateOffTests {
    @Test("Gate.off classifies everything as HIGH")
    func gateOffAllHigh() {
        let words = [FluidWord(text: "test", start: 0, end: 1, probability: 0.999)]
        let candidate = FluidVocabularyBooster.Candidate(
            wordRange: 0 ..< 1, term: "T", fit: -10, originalScore: -1.0
        )
        let result = FluidVocabularyBooster.classify(
            candidate, words: words, frequency: 100, gate: .off
        )
        #expect(result?.tier == .high)
    }

    @Test("Gate.off classifies nil-fit candidate as HIGH")
    func gateOffNilFitIsHigh() {
        let words = [FluidWord(text: "test", start: 0, end: 1, probability: 0.999)]
        let candidate = FluidVocabularyBooster.Candidate(
            wordRange: 0 ..< 1, term: "Test", fit: nil, originalScore: -1.0
        )
        let result = FluidVocabularyBooster.classify(
            candidate, words: words, frequency: 100, gate: .off
        )
        #expect(result?.tier == .high)
    }
}

// MARK: - FluidModel boosting fields

@Suite("FluidModel boosting catalog")
struct FluidModelBoostingTests {
    @Test("Parakeet Ultra has boosting fields set")
    func parakeetUltraHasBoosting() {
        let model = FluidModelCatalog.parakeetUltra
        #expect(model.supportsVocabularyBoosting == true)
        #expect(model.boostingRepo == "FluidInference/parakeet-ctc-110m-coreml")
        #expect(model.boostingFolder == "parakeet-ctc-110m-coreml")
        #expect(model.boostingRevision != nil)
        #expect(model.boostingEstimatedBytes == 100_000_000)
    }

    @Test("Cohere has no boosting")
    func cohereNoBoosting() {
        let model = FluidModelCatalog.cohereNano
        #expect(model.supportsVocabularyBoosting == false)
        #expect(model.boostingEstimatedBytes == 0)
    }

    @Test("with(melChunkContext:) carries boosting fields")
    func melChunkContextCarriesBoosting() {
        let model = FluidModelCatalog.parakeetUltra
        let variant = model.with(melChunkContext: false)
        #expect(variant.boostingRepo == model.boostingRepo)
        #expect(variant.boostingFolder == model.boostingFolder)
        #expect(variant.boostingRevision == model.boostingRevision)
        #expect(variant.boostingEstimatedBytes == model.boostingEstimatedBytes)
    }

    @Test("with(melChunkContext:) carries cohereTranscriptMode")
    func melChunkContextCarriesTranscriptMode() {
        let model = FluidModelCatalog.cohereNano.with(cohereTranscriptMode: "clean")
        let variant = model.with(melChunkContext: true)
        #expect(variant.cohereTranscriptMode == "clean")
    }

    @Test("with(cohereTranscriptMode:) sets the mode and preserves other fields")
    func cohereTranscriptModeOverride() {
        let model = FluidModelCatalog.cohereNano
        let variant = model.with(cohereTranscriptMode: "clean")
        #expect(variant.cohereTranscriptMode == "clean")
        #expect(variant.id == model.id)
        #expect(variant.family == model.family)
        #expect(variant.repo == model.repo)
        #expect(variant.revision == model.revision)
        #expect(variant.languages == model.languages)
    }

    @Test("with(cohereTranscriptMode:) nil clears the override")
    func cohereTranscriptModeNilClears() {
        let model = FluidModelCatalog.cohereNano.with(cohereTranscriptMode: "clean")
        let cleared = model.with(cohereTranscriptMode: nil)
        #expect(cleared.cohereTranscriptMode == nil)
    }
}
