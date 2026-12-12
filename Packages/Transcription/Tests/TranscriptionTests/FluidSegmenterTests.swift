import Foundation
import Testing
@testable import Transcription

@Suite("FluidSegmenter")
struct FluidSegmenterTests {
    /// Convenience parameters for tests (not the production `tuned` values).
    static let params = FluidSegmenter.Parameters(
        pauseSplitSeconds: 2.0,
        sentenceSplitMinSeconds: 5.0,
        maxSegmentSeconds: 15.0
    )

    // MARK: - Empty input

    @Test("empty word list returns empty segments")
    func emptyInput() {
        let result = FluidSegmenter.segments([], Self.params)
        #expect(result.isEmpty)
    }

    // MARK: - Pause split

    @Test("pause split fires at gap >= threshold")
    func pauseSplitAtThreshold() {
        let words = [
            FluidWord(text: "Hello", start: 0.0, end: 1.0, probability: 0.9),
            FluidWord(text: "world", start: 3.0, end: 4.0, probability: 0.9)
        ]
        let result = FluidSegmenter.segments(words, Self.params)
        #expect(result.count == 2)
        #expect(result[0].count == 1)
        #expect(result[1].count == 1)
    }

    @Test("no pause split when gap is below threshold")
    func noPauseSplitBelowThreshold() {
        let words = [
            FluidWord(text: "Hello", start: 0.0, end: 1.0, probability: 0.9),
            FluidWord(text: "world", start: 2.5, end: 3.5, probability: 0.9)
        ]
        let result = FluidSegmenter.segments(words, Self.params)
        #expect(result.count == 1)
        #expect(result[0].count == 2)
    }

    // MARK: - Sentence split

    @Test("sentence-end split after reaching minimum duration")
    func sentenceSplitAfterMinDuration() {
        let words = [
            FluidWord(text: "The", start: 0.0, end: 0.3, probability: 0.9),
            FluidWord(text: "quick", start: 0.3, end: 0.6, probability: 0.9),
            FluidWord(text: "fox.", start: 0.6, end: 5.5, probability: 0.9),
            FluidWord(text: "Then", start: 5.6, end: 6.0, probability: 0.9)
        ]
        let result = FluidSegmenter.segments(words, Self.params)
        // "fox." ends at 5.5, segment spans 5.5s >= sentenceSplitMinSeconds (5.0).
        #expect(result.count == 2)
        #expect(result[0].count == 3)
        #expect(result[1].count == 1)
    }

    @Test("no sentence split before reaching minimum duration")
    func noSentenceSplitBeforeMinDuration() {
        let words = [
            FluidWord(text: "Short.", start: 0.0, end: 1.0, probability: 0.9),
            FluidWord(text: "More", start: 1.0, end: 2.0, probability: 0.9)
        ]
        let result = FluidSegmenter.segments(words, Self.params)
        // Segment spans 1.0s < 5.0, so no sentence split.
        #expect(result.count == 1)
        #expect(result[0].count == 2)
    }

    @Test("sentence split recognizes question marks and exclamation marks")
    func sentenceSplitVariousPunctuation() {
        let words = [
            FluidWord(text: "Really?", start: 0.0, end: 5.5, probability: 0.9),
            FluidWord(text: "Yes!", start: 5.6, end: 11.5, probability: 0.9),
            FluidWord(text: "More", start: 11.6, end: 12.0, probability: 0.9)
        ]
        let result = FluidSegmenter.segments(words, Self.params)
        #expect(result.count == 3)
    }

    @Test("sentence split ignores trailing quotes")
    func sentenceSplitIgnoresTrailingQuotes() {
        let words = [
            FluidWord(text: "sentence.\"", start: 0.0, end: 5.5, probability: 0.9),
            FluidWord(text: "Next", start: 5.6, end: 6.0, probability: 0.9)
        ]
        let result = FluidSegmenter.segments(words, Self.params)
        // Stripping the quote reveals ".". Segment spans 5.5s >= 5.0, so split.
        #expect(result.count == 2)
    }

    // MARK: - Max cap

    @Test("max cap with best boundary at last sentence end")
    func maxCapSplitAtSentenceEnd() {
        // Build a segment that exceeds maxSegmentSeconds (15.0).
        // Include a sentence end partway through.
        let words = [
            FluidWord(text: "Start.", start: 0.0, end: 3.0, probability: 0.9),
            FluidWord(text: "middle", start: 3.0, end: 7.0, probability: 0.9),
            FluidWord(text: "continues", start: 7.0, end: 12.0, probability: 0.9),
            // This word would push span to 16.0, triggering max cap
            FluidWord(text: "end", start: 12.0, end: 16.0, probability: 0.9)
        ]
        let result = FluidSegmenter.segments(words, Self.params)
        // Best boundary is after "Start." (last sentence end).
        #expect(result.count == 2)
        #expect(result[0].last?.text == "Start.")
    }

    @Test("max cap with largest gap when no sentence end")
    func maxCapSplitAtLargestGap() {
        let words = [
            FluidWord(text: "aaa", start: 0.0, end: 2.0, probability: 0.9),
            FluidWord(text: "bbb", start: 2.0, end: 4.0, probability: 0.9),
            // 1.5s gap here
            FluidWord(text: "ccc", start: 5.5, end: 8.0, probability: 0.9),
            FluidWord(text: "ddd", start: 8.0, end: 12.0, probability: 0.9),
            // This word pushes span to 16.0
            FluidWord(text: "eee", start: 12.0, end: 16.0, probability: 0.9)
        ]
        let result = FluidSegmenter.segments(words, Self.params)
        // Largest gap is between bbb(4.0) and ccc(5.5) = 1.5s.
        // Split after "bbb".
        #expect(result.count == 2)
        #expect(result[0].last?.text == "bbb")
    }

    @Test("single word longer than cap is its own segment")
    func singleLongWordIsOwnSegment() {
        let words = [
            FluidWord(text: "long", start: 0.0, end: 20.0, probability: 0.9),
            FluidWord(text: "next", start: 20.0, end: 21.0, probability: 0.9)
        ]
        let result = FluidSegmenter.segments(words, Self.params)
        // Single word can't be split further, so it forms its own segment.
        #expect(result.count == 2)
        #expect(result[0].count == 1)
        #expect(result[0][0].text == "long")
    }

    // MARK: - No empty segments

    @Test("single word produces one segment")
    func singleWord() {
        let words = [
            FluidWord(text: "alone", start: 0.0, end: 1.0, probability: 0.9)
        ]
        let result = FluidSegmenter.segments(words, Self.params)
        #expect(result.count == 1)
        #expect(result[0].count == 1)
    }

    // MARK: - Combined rules

    @Test("pause and sentence splits work together")
    func combinedPauseAndSentence() {
        let words = [
            FluidWord(text: "first.", start: 0.0, end: 5.5, probability: 0.9),
            // Sentence split fires (5.5s >= 5.0, ends with ".")
            FluidWord(text: "second", start: 5.6, end: 6.0, probability: 0.9),
            // Pause split (gap 2.5s >= 2.0)
            FluidWord(text: "third", start: 8.5, end: 9.0, probability: 0.9)
        ]
        let result = FluidSegmenter.segments(words, Self.params)
        #expect(result.count == 3)
    }
}
