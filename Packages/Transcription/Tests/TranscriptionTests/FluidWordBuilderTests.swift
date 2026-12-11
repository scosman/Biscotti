import Foundation
import Testing
@testable import Transcription

@Suite("FluidWordBuilder")
struct FluidWordBuilderTests {
    // MARK: - Empty input

    @Test("empty token list returns empty words")
    func emptyInput() {
        let words = FluidWordBuilder.words(from: [])
        #expect(words.isEmpty)
    }

    // MARK: - Boundary marker variants

    @Test("sentencepiece boundary marker starts a new word")
    func sentencepieceBoundaryMarker() {
        let tokens = [
            FluidToken(text: "▁Hello", start: 0.0, end: 0.5, confidence: 0.9),
            FluidToken(text: "▁world", start: 0.5, end: 1.0, confidence: 0.8)
        ]
        let words = FluidWordBuilder.words(from: tokens)
        #expect(words.count == 2)
        #expect(words[0].text == "Hello")
        #expect(words[1].text == "world")
    }

    @Test("space boundary marker starts a new word")
    func spaceBoundaryMarker() {
        let tokens = [
            FluidToken(text: " Hello", start: 0.0, end: 0.5, confidence: 0.9),
            FluidToken(text: " world", start: 0.5, end: 1.0, confidence: 0.8)
        ]
        let words = FluidWordBuilder.words(from: tokens)
        #expect(words.count == 2)
        #expect(words[0].text == "Hello")
        #expect(words[1].text == "world")
    }

    // MARK: - Multi-piece words

    @Test("continuation pieces merge into one word")
    func multiPieceWord() {
        let tokens = [
            FluidToken(text: "▁trans", start: 0.0, end: 0.3, confidence: 0.9),
            FluidToken(text: "cri", start: 0.3, end: 0.5, confidence: 0.85),
            FluidToken(text: "ption", start: 0.5, end: 0.8, confidence: 0.8)
        ]
        let words = FluidWordBuilder.words(from: tokens)
        #expect(words.count == 1)
        #expect(words[0].text == "transcription")
    }

    // MARK: - Punctuation inside words

    @Test("don't keeps speech pieces together")
    func contractionWord() {
        let tokens = [
            FluidToken(text: "▁don", start: 0.0, end: 0.3, confidence: 0.9),
            FluidToken(text: "'", start: 0.3, end: 0.35, confidence: nil),
            FluidToken(text: "t", start: 0.35, end: 0.5, confidence: 0.8)
        ]
        let words = FluidWordBuilder.words(from: tokens)
        #expect(words.count == 1)
        #expect(words[0].text == "don't")
        // End should be at the last speech piece ("t"), not the apostrophe
        #expect(words[0].end == 0.5)
    }

    @Test("U.S. with interleaved punctuation")
    func abbreviationWithPeriods() {
        let tokens = [
            FluidToken(text: "▁U", start: 0.0, end: 0.2, confidence: 0.9),
            FluidToken(text: ".", start: 0.2, end: 0.25, confidence: nil),
            FluidToken(text: "S", start: 0.25, end: 0.4, confidence: 0.85),
            FluidToken(text: ".", start: 0.4, end: 0.45, confidence: nil)
        ]
        let words = FluidWordBuilder.words(from: tokens)
        #expect(words.count == 1)
        #expect(words[0].text == "U.S.")
        // End at the last speech piece "S"
        #expect(words[0].end == 0.4)
    }

    @Test("3.5 with decimal point")
    func numberWithDecimal() {
        let tokens = [
            FluidToken(text: "▁3", start: 0.0, end: 0.2, confidence: 0.9),
            FluidToken(text: ".", start: 0.2, end: 0.25, confidence: nil),
            FluidToken(text: "5", start: 0.25, end: 0.4, confidence: 0.85)
        ]
        let words = FluidWordBuilder.words(from: tokens)
        #expect(words.count == 1)
        #expect(words[0].text == "3.5")
        // End at the last speech piece "5"
        #expect(words[0].end == 0.4)
    }

    @Test("bare boundary token before digits starts a new word")
    func bareBoundaryBeforeDigits() {
        // Parakeet emits a number as a lone " " token, then digit pieces.
        let tokens = [
            FluidToken(text: " about", start: 0.0, end: 0.3, confidence: 0.9),
            FluidToken(text: " ", start: 0.3, end: 0.35, confidence: 0.9),
            FluidToken(text: "2", start: 0.35, end: 0.5, confidence: 0.9),
            FluidToken(text: "0", start: 0.5, end: 0.6, confidence: 0.9),
            FluidToken(text: " people", start: 0.6, end: 1.0, confidence: 0.9)
        ]
        let words = FluidWordBuilder.words(from: tokens)
        #expect(words.map(\.text) == ["about", "20", "people"])
        #expect(words[1].start == 0.35)
    }

    // MARK: - Punctuation-end rule

    @Test("trailing period does not extend word end time")
    func trailingPeriodDoesNotExtendEnd() {
        let tokens = [
            FluidToken(text: "▁sentence", start: 0.0, end: 0.5, confidence: 0.9),
            FluidToken(text: ".", start: 0.5, end: 0.82, confidence: nil)
        ]
        let words = FluidWordBuilder.words(from: tokens)
        #expect(words.count == 1)
        #expect(words[0].text == "sentence.")
        #expect(words[0].end == 0.5) // Not 0.82
    }

    @Test("late punctuation (3.3s gap) does not extend word end time")
    func latePunctuationDoesNotExtendEnd() {
        let tokens = [
            FluidToken(text: "▁word", start: 0.0, end: 1.0, confidence: 0.9),
            FluidToken(text: ".", start: 1.0, end: 4.3, confidence: nil)
        ]
        let words = FluidWordBuilder.words(from: tokens)
        #expect(words.count == 1)
        #expect(words[0].end == 1.0)
    }

    // MARK: - Leading pure-punctuation token

    @Test("leading punctuation-only new-word token is appended to previous word")
    func leadingPunctuationAppendsToExisting() {
        let tokens = [
            FluidToken(text: "▁Hello", start: 0.0, end: 0.5, confidence: 0.9),
            FluidToken(text: "▁,", start: 0.5, end: 0.52, confidence: nil),
            FluidToken(text: "▁world", start: 0.6, end: 1.0, confidence: 0.8)
        ]
        let words = FluidWordBuilder.words(from: tokens)
        #expect(words.count == 2)
        #expect(words[0].text == "Hello,")
        #expect(words[1].text == "world")
    }

    @Test("punctuation-only token at very start is dropped")
    func punctuationAtStartDropped() {
        let tokens = [
            FluidToken(text: "▁-", start: 0.0, end: 0.1, confidence: nil),
            FluidToken(text: "▁Hello", start: 0.1, end: 0.5, confidence: 0.9)
        ]
        let words = FluidWordBuilder.words(from: tokens)
        #expect(words.count == 1)
        #expect(words[0].text == "Hello")
    }

    // MARK: - Special tokens

    @Test("special tokens are skipped")
    func specialTokensSkipped() {
        let tokens = [
            FluidToken(text: "<blank>", start: 0.0, end: 0.1, confidence: nil),
            FluidToken(text: "▁Hello", start: 0.1, end: 0.5, confidence: 0.9),
            FluidToken(text: "<pad>", start: 0.5, end: 0.6, confidence: nil),
            FluidToken(text: "<unk>", start: 0.6, end: 0.7, confidence: nil),
            FluidToken(text: "", start: 0.7, end: 0.8, confidence: nil),
            FluidToken(text: "▁world", start: 0.8, end: 1.0, confidence: 0.8)
        ]
        let words = FluidWordBuilder.words(from: tokens)
        #expect(words.count == 2)
        #expect(words[0].text == "Hello")
        #expect(words[1].text == "world")
    }

    // MARK: - Confidence

    @Test("missing confidences default to probability 1.0")
    func missingConfidencesDefaultToOne() {
        let tokens = [
            FluidToken(text: "▁Hello", start: 0.0, end: 0.5, confidence: nil)
        ]
        let words = FluidWordBuilder.words(from: tokens)
        #expect(words.count == 1)
        #expect(words[0].probability == 1.0)
    }

    @Test("confidence is mean of speech-piece values")
    func confidenceIsMeanOfSpeechPieces() {
        let tokens = [
            FluidToken(text: "▁trans", start: 0.0, end: 0.3, confidence: 0.8),
            FluidToken(text: "cri", start: 0.3, end: 0.5, confidence: 0.6)
        ]
        let words = FluidWordBuilder.words(from: tokens)
        #expect(words.count == 1)
        #expect(abs(words[0].probability - 0.7) < 0.001) // mean of 0.8, 0.6
    }

    @Test("confidence is clamped to minimum 0.01")
    func confidenceClampedToMinimum() {
        let tokens = [
            FluidToken(text: "▁word", start: 0.0, end: 0.5, confidence: 0.005)
        ]
        let words = FluidWordBuilder.words(from: tokens)
        #expect(words.count == 1)
        #expect(words[0].probability == 0.01)
    }

    @Test("confidence is clamped to maximum 1.0")
    func confidenceClampedToMaximum() {
        // FluidAudio shouldn't report > 1.0 but be safe.
        let tokens = [
            FluidToken(text: "▁word", start: 0.0, end: 0.5, confidence: 1.5)
        ]
        let words = FluidWordBuilder.words(from: tokens)
        #expect(words.count == 1)
        #expect(words[0].probability == 1.0)
    }

    // MARK: - Monotonic times

    @Test("non-monotonic start is corrected")
    func nonMonotonicStartCorrected() {
        let tokens = [
            FluidToken(text: "▁first", start: 1.0, end: 1.5, confidence: 0.9),
            FluidToken(text: "▁second", start: 0.5, end: 2.0, confidence: 0.9)
        ]
        let words = FluidWordBuilder.words(from: tokens)
        #expect(words.count == 2)
        // Second word's start must be >= first word's start
        #expect(words[1].start >= words[0].start)
        #expect(words[1].start == 1.0)
    }

    @Test("end is at least start")
    func endAtLeastStart() {
        // Scenario: speechEnd < adjusted start due to monotonic correction
        let tokens = [
            FluidToken(text: "▁first", start: 2.0, end: 3.0, confidence: 0.9),
            FluidToken(text: "▁second", start: 1.0, end: 1.5, confidence: 0.9)
        ]
        let words = FluidWordBuilder.words(from: tokens)
        #expect(words.count == 2)
        #expect(words[1].start == 2.0) // Monotonic: >= first.start
        #expect(words[1].end >= words[1].start)
    }
}
