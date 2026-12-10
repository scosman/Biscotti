import Foundation
import Testing
@testable import Transcription

@Suite("CohereLoopGuard")
struct CohereLoopGuardTests {
    // MARK: - No loops

    @Test("empty input returns no loops")
    func emptyInput() {
        let loops = CohereLoopGuard.detectLoops(in: [])
        #expect(loops.isEmpty)
    }

    @Test("short input below threshold returns no loops")
    func shortInput() {
        let words = ["the", "quick", "brown", "fox"]
        #expect(!CohereLoopGuard.hasLoop(in: words))
    }

    @Test("non-repeating text returns no loops")
    func noRepeats() {
        let words = Array(repeating: "word", count: 23)
            .enumerated().map { "\($0.element)\($0.offset)" }
        #expect(!CohereLoopGuard.hasLoop(in: words))
    }

    @Test("unique words return no loops")
    func uniqueWords() {
        let words = (0 ..< 50).map { "word\($0)" }
        let loops = CohereLoopGuard.detectLoops(in: words)
        #expect(loops.isEmpty)
    }

    // MARK: - Basic detection

    @Test("detects a simple 8-word run repeated 3 times")
    func simpleLoop() {
        let run = ["the", "quick", "brown", "fox", "jumps", "over", "the", "dog"]
        let words = run + run + run
        let loops = CohereLoopGuard.detectLoops(in: words)
        #expect(loops.count == 1)
        #expect(loops[0].startIndex == 0)
        #expect(loops[0].runLength == 8)
        #expect(loops[0].repetitions == 3)
    }

    @Test("hasLoop returns true for a looping transcript")
    func hasLoopTrue() {
        let run = ["a", "b", "c", "d", "e", "f", "g", "h"]
        let words = run + run + run
        #expect(CohereLoopGuard.hasLoop(in: words))
    }

    @Test("detects loop embedded in normal text")
    func embeddedLoop() {
        let prefix = ["hello", "world"]
        let run = ["the", "quick", "brown", "fox", "jumps", "over", "the", "dog"]
        let suffix = ["goodbye", "earth"]
        let words = prefix + run + run + run + suffix
        let loops = CohereLoopGuard.detectLoops(in: words)
        #expect(loops.count == 1)
        #expect(loops[0].startIndex == 2)
        #expect(loops[0].runLength == 8)
        #expect(loops[0].repetitions == 3)
    }

    // MARK: - Thresholds

    @Test("2 repetitions are not enough with default threshold")
    func belowRepThreshold() {
        let run = ["a", "b", "c", "d", "e", "f", "g", "h"]
        let words = run + run
        #expect(!CohereLoopGuard.hasLoop(in: words))
    }

    @Test("7-word run is too short with default threshold")
    func belowRunLengthThreshold() {
        let run = ["a", "b", "c", "d", "e", "f", "g"]
        let words = run + run + run
        #expect(!CohereLoopGuard.hasLoop(in: words))
    }

    @Test("custom thresholds: 4-word run repeated 2 times")
    func customThresholds() {
        let run = ["one", "two", "three", "four"]
        let words = run + run
        let loops = CohereLoopGuard.detectLoops(in: words, minRunLength: 4, minRepetitions: 2)
        #expect(loops.count == 1)
        #expect(loops[0].runLength == 4)
        #expect(loops[0].repetitions == 2)
    }

    // MARK: - Case insensitivity

    @Test("detection is case-insensitive")
    func caseInsensitive() {
        let run1 = ["The", "Quick", "Brown", "Fox", "Jumps", "Over", "The", "Dog"]
        let run2 = ["the", "quick", "brown", "fox", "jumps", "over", "the", "dog"]
        let run3 = ["THE", "QUICK", "BROWN", "FOX", "JUMPS", "OVER", "THE", "DOG"]
        let words = run1 + run2 + run3
        #expect(CohereLoopGuard.hasLoop(in: words))
    }

    // MARK: - Multiple repetitions

    @Test("detects more than 3 repetitions")
    func manyRepetitions() {
        let run = ["a", "b", "c", "d", "e", "f", "g", "h"]
        let words = run + run + run + run + run
        let loops = CohereLoopGuard.detectLoops(in: words)
        #expect(loops.count == 1)
        #expect(loops[0].repetitions == 5)
    }

    // MARK: - Whitespace handling

    @Test("leading/trailing whitespace on words is ignored")
    func whitespaceHandling() {
        let run1 = [" the ", "quick", " brown", "fox ", "jumps", "over", "the", "dog"]
        let run2 = ["the", " quick ", "brown", "fox", " jumps ", "over", " the", "dog "]
        let run3 = ["the", "quick", "brown", "fox", "jumps", "over", "the", "dog"]
        let words = run1 + run2 + run3
        #expect(CohereLoopGuard.hasLoop(in: words))
    }
}

// MARK: - Split-and-re-decode tests

/// Helpers for building synthetic tokens/words at known timestamps.
private enum SyntheticData {
    /// Build FluidTokens from word strings, each 0.5 s long, starting at `offset`.
    static func tokens(
        from words: [String], offset: Double = 0
    ) -> [FluidToken] {
        words.enumerated().map { idx, word in
            FluidToken(
                text: "▁" + word,
                start: offset + Double(idx) * 0.5,
                end: offset + Double(idx) * 0.5 + 0.5,
                confidence: 0.9
            )
        }
    }

    /// Build FluidWords from FluidTokens via FluidWordBuilder.
    static func words(from tokens: [FluidToken]) -> [FluidWord] {
        FluidWordBuilder.words(from: tokens)
    }

    /// Build a fake sample array of the given duration (at 16 kHz).
    static func samples(seconds: Double) -> [Float] {
        Array(repeating: Float(0.1), count: Int(seconds * 16000.0))
    }

    /// A model stub — never used in tests (the decode closure is injected).
    static let stubModel = FluidModelCatalog.cohereNano
}

@Suite("CohereRetryHelpers — retryLoop")
struct RetryLoopTests {
    @Test("split resolves a loop: returns combined tokens, no loop in result")
    func splitResolvesLoop() async throws {
        // Build a looping word sequence: 8-word run repeated 3 times
        let run = ["the", "quick", "brown", "fox", "jumps", "over", "the", "dog"]
        let loopWords = run + run + run
        let tokens = SyntheticData.tokens(from: loopWords)
        let words = SyntheticData.words(from: tokens)
        let samples = SyntheticData.samples(seconds: 12.0)
        let loops = CohereLoopGuard.detectLoops(in: words.map(\.text))

        // The decode mock returns non-looping tokens for each half.
        let halfA = ["hello", "world", "this", "is", "first", "half", "of", "audio"]
        let halfB = ["and", "this", "is", "second", "half", "of", "the", "audio"]
        let decode: DecodeHalfFn = { _, timeOffset in
            if timeOffset == 0 {
                (SyntheticData.tokens(from: halfA, offset: 0), 0)
            } else {
                (SyntheticData.tokens(from: halfB, offset: timeOffset), 0)
            }
        }

        let result = try await CohereRetryHelpers.retryLoop(
            loops: loops, words: words, samples: samples,
            model: SyntheticData.stubModel, decodeHalf: decode
        )

        #expect(result != nil)
        let resultWords = try FluidWordBuilder.words(from: #require(result?.tokens))
        #expect(!CohereLoopGuard.hasLoop(in: resultWords.map(\.text)))
        #expect(resultWords.count == halfA.count + halfB.count)
    }

    @Test("split-point is at the loop midpoint")
    func splitPointMath() async throws {
        let run = ["a", "b", "c", "d", "e", "f", "g", "h"]
        let loopWords = run + run + run
        let tokens = SyntheticData.tokens(from: loopWords)
        let words = SyntheticData.words(from: tokens)
        let samples = SyntheticData.samples(seconds: 12.0)
        let loops = CohereLoopGuard.detectLoops(in: words.map(\.text))

        // Track which sample counts the decode receives
        var firstCount = 0
        var secondCount = 0
        let decode: DecodeHalfFn = { halfSamples, timeOffset in
            if timeOffset == 0 {
                firstCount = halfSamples.count
            } else {
                secondCount = halfSamples.count
            }
            // Return non-looping tokens
            return (SyntheticData.tokens(from: ["ok"], offset: timeOffset), 0)
        }

        _ = try await CohereRetryHelpers.retryLoop(
            loops: loops, words: words, samples: samples,
            model: SyntheticData.stubModel, decodeHalf: decode
        )

        // Loop spans words 0..23 (24 words, each 0.5 s = 12 s).
        // Loop start = word 0 start = 0.0 s, loop end = word 23 end = 12.0 s.
        // Split time = (0.0 + 12.0) / 2 = 6.0 s. Split sample = 96000.
        #expect(firstCount == 96000)
        #expect(secondCount == samples.count - 96000)
    }

    @Test("time offset is passed to the second-half decode")
    func timeOffsetPassedToSecondHalf() async throws {
        let run = ["a", "b", "c", "d", "e", "f", "g", "h"]
        let loopWords = run + run + run
        let tokens = SyntheticData.tokens(from: loopWords)
        let words = SyntheticData.words(from: tokens)
        let samples = SyntheticData.samples(seconds: 12.0)
        let loops = CohereLoopGuard.detectLoops(in: words.map(\.text))

        var capturedOffset: Double = -1
        let decode: DecodeHalfFn = { _, timeOffset in
            if timeOffset > 0 { capturedOffset = timeOffset }
            return (SyntheticData.tokens(from: ["ok"], offset: timeOffset), 0)
        }

        _ = try await CohereRetryHelpers.retryLoop(
            loops: loops, words: words, samples: samples,
            model: SyntheticData.stubModel, decodeHalf: decode
        )

        // Split time = 6.0 s
        #expect(capturedOffset == 6.0)
    }

    @Test("split still loops: returns nil (keeps original)")
    func splitStillLoopsReturnsNil() async throws {
        let run = ["a", "b", "c", "d", "e", "f", "g", "h"]
        let loopWords = run + run + run
        let tokens = SyntheticData.tokens(from: loopWords)
        let words = SyntheticData.words(from: tokens)
        let samples = SyntheticData.samples(seconds: 12.0)
        let loops = CohereLoopGuard.detectLoops(in: words.map(\.text))

        // Return looping tokens for both halves
        let decode: DecodeHalfFn = { _, timeOffset in
            (SyntheticData.tokens(from: loopWords, offset: timeOffset), 0)
        }

        let result = try await CohereRetryHelpers.retryLoop(
            loops: loops, words: words, samples: samples,
            model: SyntheticData.stubModel, decodeHalf: decode
        )

        #expect(result == nil)
    }

    @Test("cancellation propagates through retryLoop")
    func cancellationPropagates() async {
        let run = ["a", "b", "c", "d", "e", "f", "g", "h"]
        let loopWords = run + run + run
        let tokens = SyntheticData.tokens(from: loopWords)
        let words = SyntheticData.words(from: tokens)
        let samples = SyntheticData.samples(seconds: 12.0)
        let loops = CohereLoopGuard.detectLoops(in: words.map(\.text))

        let decode: DecodeHalfFn = { _, _ in
            throw CancellationError()
        }

        do {
            _ = try await CohereRetryHelpers.retryLoop(
                loops: loops, words: words, samples: samples,
                model: SyntheticData.stubModel, decodeHalf: decode
            )
            Issue.record("Expected CancellationError")
        } catch is CancellationError {
            // expected
        } catch {
            Issue.record("Expected CancellationError, got \(error)")
        }
    }

    @Test("capped windows from both halves are summed")
    func cappedWindowsSummed() async throws {
        let run = ["a", "b", "c", "d", "e", "f", "g", "h"]
        let loopWords = run + run + run
        let tokens = SyntheticData.tokens(from: loopWords)
        let words = SyntheticData.words(from: tokens)
        let samples = SyntheticData.samples(seconds: 12.0)
        let loops = CohereLoopGuard.detectLoops(in: words.map(\.text))

        let decode: DecodeHalfFn = { _, timeOffset in
            let capped = timeOffset == 0 ? 2 : 3
            return (SyntheticData.tokens(from: ["ok"], offset: timeOffset), capped)
        }

        let result = try await CohereRetryHelpers.retryLoop(
            loops: loops, words: words, samples: samples,
            model: SyntheticData.stubModel, decodeHalf: decode
        )

        #expect(result != nil)
        #expect(result?.cappedWindows == 5)
    }
}

@Suite("CohereRetryHelpers — retryCappedWindows")
struct RetryCappedWindowsTests {
    @Test("re-decode with more words and no loop is accepted")
    func moreWordsAccepted() async throws {
        // Original: 4 words
        let original = SyntheticData.tokens(from: ["one", "two", "three", "four"])
        let samples = SyntheticData.samples(seconds: 4.0)

        // Re-decode returns 6 words (more than original)
        let decode: DecodeHalfFn = { _, timeOffset in
            let words = timeOffset == 0
                ? ["one", "two", "three"]
                : ["four", "five", "six"]
            return (SyntheticData.tokens(from: words, offset: timeOffset), 0)
        }

        let result = try await CohereRetryHelpers.retryCappedWindows(
            tokens: original, cappedWindows: 1, hasLoop: false,
            samples: samples, model: SyntheticData.stubModel, decodeHalf: decode
        )

        #expect(result != nil)
        let resultWords = try FluidWordBuilder.words(from: #require(result?.tokens))
        #expect(resultWords.count == 6)
    }

    @Test("re-decode with equal word count and original had loop is accepted")
    func equalCountWithLoopAccepted() async throws {
        // Original: 4 words, hasLoop = true
        let original = SyntheticData.tokens(from: ["one", "two", "three", "four"])
        let samples = SyntheticData.samples(seconds: 4.0)

        // Re-decode returns 4 words (equal count, but no loop)
        let decode: DecodeHalfFn = { _, timeOffset in
            let words = timeOffset == 0 ? ["one", "two"] : ["three", "four"]
            return (SyntheticData.tokens(from: words, offset: timeOffset), 0)
        }

        let result = try await CohereRetryHelpers.retryCappedWindows(
            tokens: original, cappedWindows: 1, hasLoop: true,
            samples: samples, model: SyntheticData.stubModel, decodeHalf: decode
        )

        #expect(result != nil)
    }

    @Test("re-decode with equal word count and no original loop is rejected")
    func equalCountNoLoopRejected() async throws {
        // Original: 4 words, hasLoop = false
        let original = SyntheticData.tokens(from: ["one", "two", "three", "four"])
        let samples = SyntheticData.samples(seconds: 4.0)

        // Re-decode returns 4 words (equal count, no improvement)
        let decode: DecodeHalfFn = { _, timeOffset in
            let words = timeOffset == 0 ? ["one", "two"] : ["three", "four"]
            return (SyntheticData.tokens(from: words, offset: timeOffset), 0)
        }

        let result = try await CohereRetryHelpers.retryCappedWindows(
            tokens: original, cappedWindows: 1, hasLoop: false,
            samples: samples, model: SyntheticData.stubModel, decodeHalf: decode
        )

        #expect(result == nil)
    }

    @Test("re-decode with fewer words is rejected")
    func fewerWordsRejected() async throws {
        let original = SyntheticData.tokens(from: ["one", "two", "three", "four"])
        let samples = SyntheticData.samples(seconds: 4.0)

        // Re-decode returns only 2 words
        let decode: DecodeHalfFn = { _, timeOffset in
            let words = timeOffset == 0 ? ["one"] : ["two"]
            return (SyntheticData.tokens(from: words, offset: timeOffset), 0)
        }

        let result = try await CohereRetryHelpers.retryCappedWindows(
            tokens: original, cappedWindows: 1, hasLoop: false,
            samples: samples, model: SyntheticData.stubModel, decodeHalf: decode
        )

        #expect(result == nil)
    }

    @Test("re-decode that introduces a loop is rejected")
    func loopingRedecodeRejected() async throws {
        let original = SyntheticData.tokens(from: ["one", "two", "three", "four"])
        let samples = SyntheticData.samples(seconds: 20.0)

        // Re-decode returns a looping sequence
        let run = ["a", "b", "c", "d", "e", "f", "g", "h"]
        let decode: DecodeHalfFn = { _, timeOffset in
            let loopWords = run + run + run
            return (SyntheticData.tokens(from: loopWords, offset: timeOffset), 0)
        }

        let result = try await CohereRetryHelpers.retryCappedWindows(
            tokens: original, cappedWindows: 1, hasLoop: false,
            samples: samples, model: SyntheticData.stubModel, decodeHalf: decode
        )

        #expect(result == nil)
    }

    @Test("midpoint bisects the sample array evenly")
    func midpointBisect() async throws {
        let original = SyntheticData.tokens(from: ["one"])
        let samples = SyntheticData.samples(seconds: 10.0)

        var firstCount = 0
        var secondCount = 0
        var capturedOffset: Double = -1
        let decode: DecodeHalfFn = { halfSamples, timeOffset in
            if timeOffset == 0 {
                firstCount = halfSamples.count
            } else {
                secondCount = halfSamples.count
                capturedOffset = timeOffset
            }
            return (SyntheticData.tokens(from: ["ok", "fine"], offset: timeOffset), 0)
        }

        _ = try await CohereRetryHelpers.retryCappedWindows(
            tokens: original, cappedWindows: 1, hasLoop: true,
            samples: samples, model: SyntheticData.stubModel, decodeHalf: decode
        )

        let mid = samples.count / 2
        #expect(firstCount == mid)
        #expect(secondCount == samples.count - mid)
        #expect(capturedOffset == Double(mid) / 16000.0)
    }

    @Test("cancellation propagates through retryCappedWindows")
    func cancellationPropagates() async {
        let original = SyntheticData.tokens(from: ["one"])
        let samples = SyntheticData.samples(seconds: 2.0)

        let decode: DecodeHalfFn = { _, _ in
            throw CancellationError()
        }

        do {
            _ = try await CohereRetryHelpers.retryCappedWindows(
                tokens: original, cappedWindows: 1, hasLoop: false,
                samples: samples, model: SyntheticData.stubModel, decodeHalf: decode
            )
            Issue.record("Expected CancellationError")
        } catch is CancellationError {
            // expected
        } catch {
            Issue.record("Expected CancellationError, got \(error)")
        }
    }
}
