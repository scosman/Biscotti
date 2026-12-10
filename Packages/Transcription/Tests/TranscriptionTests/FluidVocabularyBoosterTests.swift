import Foundation
import Testing
@_spi(STTLab) @testable import Transcription

@Suite("FluidVocabularyBooster splice tests")
struct FluidVocabularyBoosterTests {
    // MARK: - Helpers

    private func word(_ text: String, start: Double, end: Double, prob: Float = 0.9) -> FluidWord {
        FluidWord(text: text, start: start, end: end, probability: prob)
    }

    // MARK: - splice

    @Test("Empty replacements returns original words unchanged")
    func emptyReplacements() {
        let words = [word("hello", start: 0, end: 1), word("world", start: 1, end: 2)]
        let result = FluidVocabularyBooster.splice(words: words, replacements: [])
        #expect(result == words)
    }

    @Test("Empty words returns empty")
    func emptyWords() {
        let replacement = FluidVocabularyBooster.Replacement(
            wordRange: 0 ..< 1, text: "NVIDIA"
        )
        let result = FluidVocabularyBooster.splice(words: [], replacements: [replacement])
        #expect(result.isEmpty)
    }

    @Test("Single word replacement preserves timing")
    func singleReplacement() {
        let words = [
            word("hello", start: 0, end: 1),
            word("nvidia", start: 1, end: 2, prob: 0.8),
            word("rocks", start: 2, end: 3)
        ]
        let replacement = FluidVocabularyBooster.Replacement(
            wordRange: 1 ..< 2, text: "NVIDIA"
        )
        let result = FluidVocabularyBooster.splice(words: words, replacements: [replacement])
        #expect(result.count == 3)
        #expect(result[0].text == "hello")
        #expect(result[1].text == "NVIDIA")
        #expect(result[1].start == 1.0)
        #expect(result[1].end == 2.0)
        #expect(result[1].probability == 0.8)
        #expect(result[2].text == "rocks")
    }

    @Test("Multi-word replacement merges range timing")
    func multiWordReplacement() {
        let words = [
            word("in", start: 1.0, end: 1.5, prob: 0.7),
            word("video", start: 1.5, end: 2.0, prob: 0.9)
        ]
        let replacement = FluidVocabularyBooster.Replacement(
            wordRange: 0 ..< 2, text: "NVIDIA"
        )
        let result = FluidVocabularyBooster.splice(words: words, replacements: [replacement])
        #expect(result.count == 1)
        #expect(result[0].text == "NVIDIA")
        #expect(result[0].start == 1.0)
        #expect(result[0].end == 2.0)
        // Probability = minimum of replaced words
        #expect(result[0].probability == 0.7)
    }

    @Test("Replacement text with multiple words distributes time by character count")
    func multiWordReplacementText() {
        let words = [
            word("tensor", start: 0, end: 3, prob: 0.8)
        ]
        let replacement = FluidVocabularyBooster.Replacement(
            wordRange: 0 ..< 1, text: "Tensor RT"
        )
        let result = FluidVocabularyBooster.splice(words: words, replacements: [replacement])
        #expect(result.count == 2)
        #expect(result[0].text == "Tensor")
        #expect(result[1].text == "RT")
        // "Tensor" = 6 chars, "RT" = 2 chars, total = 8
        // "Tensor": 6/8 * 3.0 = 2.25
        let expectedSplit = 6.0 / 8.0 * 3.0
        #expect(result[0].start == 0.0)
        #expect(abs(result[0].end - expectedSplit) < 0.001)
        #expect(abs(result[1].start - expectedSplit) < 0.001)
        #expect(result[1].end == 3.0)
    }

    @Test("Multiple non-overlapping replacements applied in order")
    func multipleReplacements() {
        let words = [
            word("a", start: 0, end: 1),
            word("nvidia", start: 1, end: 2, prob: 0.6),
            word("b", start: 2, end: 3),
            word("pytorch", start: 3, end: 4, prob: 0.5),
            word("c", start: 4, end: 5)
        ]
        let replacements = [
            FluidVocabularyBooster.Replacement(wordRange: 1 ..< 2, text: "NVIDIA"),
            FluidVocabularyBooster.Replacement(wordRange: 3 ..< 4, text: "PyTorch")
        ]
        let result = FluidVocabularyBooster.splice(words: words, replacements: replacements)
        #expect(result.count == 5)
        #expect(result[0].text == "a")
        #expect(result[1].text == "NVIDIA")
        #expect(result[2].text == "b")
        #expect(result[3].text == "PyTorch")
        #expect(result[4].text == "c")
    }

    @Test("Replacement at start of word list")
    func replacementAtStart() {
        let words = [
            word("nvidia", start: 0, end: 1, prob: 0.7),
            word("hello", start: 1, end: 2)
        ]
        let replacement = FluidVocabularyBooster.Replacement(
            wordRange: 0 ..< 1, text: "NVIDIA"
        )
        let result = FluidVocabularyBooster.splice(words: words, replacements: [replacement])
        #expect(result.count == 2)
        #expect(result[0].text == "NVIDIA")
        #expect(result[1].text == "hello")
    }

    @Test("Replacement at end of word list")
    func replacementAtEnd() {
        let words = [
            word("hello", start: 0, end: 1),
            word("nvidia", start: 1, end: 2, prob: 0.7)
        ]
        let replacement = FluidVocabularyBooster.Replacement(
            wordRange: 1 ..< 2, text: "NVIDIA"
        )
        let result = FluidVocabularyBooster.splice(words: words, replacements: [replacement])
        #expect(result.count == 2)
        #expect(result[0].text == "hello")
        #expect(result[1].text == "NVIDIA")
    }

    @Test("Out-of-range replacement is skipped")
    func outOfRangeSkipped() {
        let words = [word("hello", start: 0, end: 1)]
        let replacement = FluidVocabularyBooster.Replacement(
            wordRange: 0 ..< 5, text: "NVIDIA"
        )
        let result = FluidVocabularyBooster.splice(words: words, replacements: [replacement])
        #expect(result == words)
    }

    // MARK: - splitReplacementText

    @Test("Single word gets full time range")
    func splitSingleWord() {
        let result = FluidVocabularyBooster.splitReplacementText(
            "NVIDIA", start: 1.0, end: 2.0, probability: 0.8
        )
        #expect(result.count == 1)
        #expect(result[0].text == "NVIDIA")
        #expect(result[0].start == 1.0)
        #expect(result[0].end == 2.0)
        #expect(result[0].probability == 0.8)
    }

    @Test("Empty text returns empty array")
    func splitEmptyText() {
        let result = FluidVocabularyBooster.splitReplacementText(
            "", start: 0, end: 1, probability: 0.9
        )
        #expect(result.isEmpty)
    }
}

@Suite("SpeechEngine vocabulary capability")
struct SpeechEngineVocabularyTests {
    @Test("Whisper supports custom vocabulary")
    func whisperSupports() {
        #expect(SpeechEngine.whisper.supportsCustomVocabulary == true)
    }

    @Test("Parakeet does not support custom vocabulary — gate failed (2026-12-10)")
    func parakeetNoSupport() {
        #expect(SpeechEngine.parakeet.supportsCustomVocabulary == false)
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
