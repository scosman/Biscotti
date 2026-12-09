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
