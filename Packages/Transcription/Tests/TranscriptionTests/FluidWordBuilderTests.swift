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

// MARK: - Bare boundary and real Parakeet token shapes

/// Tests for bare boundary handling and other real Parakeet token patterns
/// that the original test suite did not cover. Split into a separate suite
/// to stay within the type-body-length lint rule.
@Suite("FluidWordBuilder — real token shapes")
struct FluidWordBuilderRealTokenTests {
    // MARK: - Bare boundary

    @Test("bare space before digits splits into a new word")
    func bareBoundaryBeforeDigits() {
        // Parakeet writes "about 500" as: ▁about, " ", 5, 0, 0
        let tokens = [
            FluidToken(text: "▁about", start: 0.0, end: 0.3, confidence: 0.9),
            FluidToken(text: " ", start: 0.3, end: 0.32, confidence: 0.85),
            FluidToken(text: "5", start: 0.32, end: 0.4, confidence: 0.88),
            FluidToken(text: "0", start: 0.4, end: 0.5, confidence: 0.87),
            FluidToken(text: "0", start: 0.5, end: 0.6, confidence: 0.89)
        ]
        let words = FluidWordBuilder.words(from: tokens)
        #expect(words.count == 2)
        #expect(words[0].text == "about")
        #expect(words[1].text == "500")
    }

    @Test("bare sentencepiece boundary before digits splits into a new word")
    func bareSentencepieceBoundaryBeforeDigits() {
        let tokens = [
            FluidToken(text: "▁total", start: 0.0, end: 0.3, confidence: 0.9),
            FluidToken(text: "▁", start: 0.3, end: 0.32, confidence: 0.85),
            FluidToken(text: "7", start: 0.32, end: 0.4, confidence: 0.88)
        ]
        let words = FluidWordBuilder.words(from: tokens)
        #expect(words.count == 2)
        #expect(words[0].text == "total")
        #expect(words[1].text == "7")
    }

    @Test("bare boundary before decimal number")
    func bareBoundaryBeforeDecimal() {
        // "took 3.5 hours": ▁took, " ", 3, ., 5, ▁hours
        let tokens = [
            FluidToken(text: "▁took", start: 0.0, end: 0.3, confidence: 0.9),
            FluidToken(text: " ", start: 0.3, end: 0.32, confidence: 0.85),
            FluidToken(text: "3", start: 0.32, end: 0.4, confidence: 0.88),
            FluidToken(text: ".", start: 0.4, end: 0.42, confidence: nil),
            FluidToken(text: "5", start: 0.42, end: 0.5, confidence: 0.86),
            FluidToken(text: "▁hours", start: 0.5, end: 0.8, confidence: 0.95)
        ]
        let words = FluidWordBuilder.words(from: tokens)
        #expect(words.count == 3)
        #expect(words[0].text == "took")
        #expect(words[1].text == "3.5")
        #expect(words[2].text == "hours")
    }

    @Test("consecutive bare boundaries still split correctly")
    func consecutiveBareBoundaries() {
        let tokens = [
            FluidToken(text: "▁word", start: 0.0, end: 0.3, confidence: 0.9),
            FluidToken(text: " ", start: 0.3, end: 0.32, confidence: nil),
            FluidToken(text: " ", start: 0.32, end: 0.34, confidence: nil),
            FluidToken(text: "9", start: 0.34, end: 0.5, confidence: 0.88)
        ]
        let words = FluidWordBuilder.words(from: tokens)
        #expect(words.count == 2)
        #expect(words[0].text == "word")
        #expect(words[1].text == "9")
    }

    // MARK: - Punctuation boundary tokens

    @Test("space-dash boundary appends to previous word")
    func spaceDashBoundaryAppendsToExisting() {
        let tokens = [
            FluidToken(text: "▁think", start: 0.0, end: 0.3, confidence: 0.9),
            FluidToken(text: " -", start: 0.3, end: 0.32, confidence: nil),
            FluidToken(text: "▁well", start: 0.4, end: 0.6, confidence: 0.85)
        ]
        let words = FluidWordBuilder.words(from: tokens)
        #expect(words.count == 2)
        #expect(words[0].text == "think-")
        #expect(words[1].text == "well")
    }

    @Test("space-apostrophe boundary appends to previous word")
    func spaceApostropheBoundaryAppendsToExisting() {
        let tokens = [
            FluidToken(text: "▁well", start: 0.0, end: 0.3, confidence: 0.9),
            FluidToken(text: " '", start: 0.3, end: 0.32, confidence: nil),
            FluidToken(text: "▁maybe", start: 0.4, end: 0.6, confidence: 0.85)
        ]
        let words = FluidWordBuilder.words(from: tokens)
        #expect(words.count == 2)
        #expect(words[0].text == "well'")
        #expect(words[1].text == "maybe")
    }

    @Test("<unk> is skipped")
    func unknownTokenSkipped() {
        let tokens = [
            FluidToken(text: "▁hello", start: 0.0, end: 0.3, confidence: 0.9),
            FluidToken(text: "<unk>", start: 0.3, end: 0.4, confidence: nil),
            FluidToken(text: "▁world", start: 0.4, end: 0.6, confidence: 0.8)
        ]
        let words = FluidWordBuilder.words(from: tokens)
        #expect(words.count == 2)
        #expect(words[0].text == "hello")
        #expect(words[1].text == "world")
    }
}
