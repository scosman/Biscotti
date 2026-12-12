import Foundation
import Testing
@_spi(STTLab) @testable import Transcription

@Suite("FluidResultBridge")
struct FluidResultBridgeTests {
    /// Simple parameters that don't trigger segmenter splits for most tests.
    static let noSplitParams = FluidSegmenter.Parameters(
        pauseSplitSeconds: 100,
        sentenceSplitMinSeconds: 100,
        maxSegmentSeconds: 100
    )

    // MARK: - Helpers

    private func makeTranscript(
        words: [FluidWord],
        language: String = "en"
    ) -> FluidTranscript {
        FluidTranscript(
            tokens: [],
            words: words,
            language: language,
            languageConfidence: 0.95,
            loadSeconds: 0.1,
            decodeSeconds: 0.5
        )
    }

    // MARK: - Empty

    @Test("empty transcript produces empty results")
    func emptyTranscript() {
        let transcript = makeTranscript(words: [])
        let results = FluidResultBridge.results(from: transcript, parameters: Self.noSplitParams)
        #expect(results.isEmpty)
    }

    // MARK: - Leading spaces

    @Test("words get leading spaces in WordTiming")
    func leadingSpacesOnWords() {
        let words = [
            FluidWord(text: "Hello", start: 0.0, end: 0.5, probability: 0.9),
            FluidWord(text: "world", start: 0.5, end: 1.0, probability: 0.8)
        ]
        let transcript = makeTranscript(words: words)
        let results = FluidResultBridge.results(from: transcript, parameters: Self.noSplitParams)
        #expect(results.count == 1)
        let segment = results[0].segments[0]
        #expect(segment.words?[0].word == " Hello")
        #expect(segment.words?[1].word == " world")
    }

    // MARK: - Segment text

    @Test("segment text joins words with spaces")
    func segmentTextJoinsWithSpaces() {
        let words = [
            FluidWord(text: "Hello", start: 0.0, end: 0.5, probability: 0.9),
            FluidWord(text: "world", start: 0.5, end: 1.0, probability: 0.8)
        ]
        let transcript = makeTranscript(words: words)
        let results = FluidResultBridge.results(from: transcript, parameters: Self.noSplitParams)
        let segment = results[0].segments[0]
        #expect(segment.text == "Hello world")
    }

    // MARK: - Probability passthrough

    @Test("probability passes through to WordTiming")
    func probabilityPassthrough() throws {
        let words = [
            FluidWord(text: "test", start: 0.0, end: 0.5, probability: 0.42)
        ]
        let transcript = makeTranscript(words: words)
        let results = FluidResultBridge.results(from: transcript, parameters: Self.noSplitParams)
        let timing = try #require(results[0].segments[0].words?[0])
        #expect(timing.probability == 0.42)
    }

    // MARK: - Segment bounds

    @Test("segment start and end come from first and last word")
    func segmentBoundsFromWords() {
        let words = [
            FluidWord(text: "first", start: 1.0, end: 2.0, probability: 0.9),
            FluidWord(text: "last", start: 3.0, end: 4.0, probability: 0.9)
        ]
        let transcript = makeTranscript(words: words)
        let results = FluidResultBridge.results(from: transcript, parameters: Self.noSplitParams)
        let segment = results[0].segments[0]
        #expect(segment.start == 1.0)
        #expect(segment.end == 4.0)
    }

    // MARK: - Language passthrough

    @Test("language passes through to result")
    func languagePassthrough() {
        let words = [FluidWord(text: "test", start: 0.0, end: 0.5, probability: 0.9)]
        let transcript = makeTranscript(words: words, language: "fr")
        let results = FluidResultBridge.results(from: transcript, parameters: Self.noSplitParams)
        #expect(results[0].language == "fr")
    }

    // MARK: - Spaceless scripts

    @Test("Chinese text has no leading spaces on words")
    func chineseNoLeadingSpaces() {
        let words = [
            FluidWord(text: "你好", start: 0.0, end: 0.5, probability: 0.9),
            FluidWord(text: "世界", start: 0.5, end: 1.0, probability: 0.9)
        ]
        let transcript = makeTranscript(words: words, language: "zh")
        let results = FluidResultBridge.results(from: transcript, parameters: Self.noSplitParams)
        let segment = results[0].segments[0]
        #expect(segment.words?[0].word == "你好")
        #expect(segment.words?[1].word == "世界")
        #expect(segment.text == "你好世界")
    }

    @Test("Japanese text joins without spaces")
    func japaneseNoSpaces() {
        let words = [
            FluidWord(text: "こんにちは", start: 0.0, end: 0.5, probability: 0.9),
            FluidWord(text: "世界", start: 0.5, end: 1.0, probability: 0.9)
        ]
        let transcript = makeTranscript(words: words, language: "ja")
        let results = FluidResultBridge.results(from: transcript, parameters: Self.noSplitParams)
        let segment = results[0].segments[0]
        #expect(segment.text == "こんにちは世界")
    }

    @Test("Thai text joins without spaces")
    func thaiNoSpaces() {
        let words = [
            FluidWord(text: "สวัสดี", start: 0.0, end: 0.5, probability: 0.9),
            FluidWord(text: "โลก", start: 0.5, end: 1.0, probability: 0.9)
        ]
        let transcript = makeTranscript(words: words, language: "th")
        let results = FluidResultBridge.results(from: transcript, parameters: Self.noSplitParams)
        let segment = results[0].segments[0]
        #expect(segment.text == "สวัสดีโลก")
    }

    @Test("English text gets normal spaces")
    func englishHasSpaces() {
        let words = [
            FluidWord(text: "Hello", start: 0.0, end: 0.5, probability: 0.9),
            FluidWord(text: "world", start: 0.5, end: 1.0, probability: 0.9)
        ]
        let transcript = makeTranscript(words: words, language: "en")
        let results = FluidResultBridge.results(from: transcript, parameters: Self.noSplitParams)
        let segment = results[0].segments[0]
        #expect(segment.text == "Hello world")
        #expect(segment.words?[0].word == " Hello")
    }

    // MARK: - Multiple segments

    @Test("segmenter splits produce multiple TranscriptionSegments")
    func multipleSegments() {
        let splitParams = FluidSegmenter.Parameters(
            pauseSplitSeconds: 1.0,
            sentenceSplitMinSeconds: 100,
            maxSegmentSeconds: 100
        )
        let words = [
            FluidWord(text: "first", start: 0.0, end: 0.5, probability: 0.9),
            // 2.0s gap triggers pause split
            FluidWord(text: "second", start: 2.5, end: 3.0, probability: 0.9)
        ]
        let transcript = makeTranscript(words: words)
        let results = FluidResultBridge.results(from: transcript, parameters: splitParams)
        #expect(results.count == 1) // One TranscriptionResult
        #expect(results[0].segments.count == 2) // Two segments
        #expect(results[0].segments[0].id == 0)
        #expect(results[0].segments[1].id == 1)
    }
}
