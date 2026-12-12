import STTLabAnalysis
import Testing

@Suite("Repeated run flag detection")
struct RepeatedRunFlagTests {

    /// Build a word list from texts, with monotonic 1-second times.
    private func makeWords(_ texts: [String]) -> [EngineWord] {
        texts.enumerated().map { i, text in
            EngineWord(
                text: text,
                start: Double(i),
                end: Double(i) + 1.0,
                segmentIndex: 0
            )
        }
    }

    @Test("8-word run repeated 3 times is flagged")
    func detectedWhenPresent() {
        // 8 words × 3 repetitions = 24 words, plus 10 preamble.
        let preamble = (0..<10).map { "preamble\($0)" }
        let run = (0..<8).map { "word\($0)" }
        let texts = preamble + run + run + run + ["suffix"]
        let words = makeWords(texts)

        let transcript = EngineTranscript(
            engine: .challenger, words: words,
            displayText: texts.joined(separator: " ")
        )

        let flags = Flags.checkRepeatedRuns(transcripts: [(.challenger, transcript)])
        #expect(flags.count == 1)

        if case let .repeatedRun(engine, runLength, repeatCount, at) = flags.first {
            #expect(engine == .challenger)
            #expect(runLength == 8)
            #expect(repeatCount == 3)
            // Preamble is 10 words, each 1s, so the run starts at 10.0s.
            #expect(at == 10.0)
        } else {
            Issue.record("Expected .repeatedRun flag")
        }
    }

    @Test("7-word run repeated 3 times is NOT flagged (minimum is 8)")
    func sevenWordRunNotFlagged() {
        let preamble = (0..<10).map { "preamble\($0)" }
        let run = (0..<7).map { "word\($0)" }
        let texts = preamble + run + run + run + ["suffix"]
        let words = makeWords(texts)

        let transcript = EngineTranscript(
            engine: .challenger, words: words,
            displayText: texts.joined(separator: " ")
        )

        let flags = Flags.checkRepeatedRuns(transcripts: [(.challenger, transcript)])
        #expect(flags.isEmpty)
    }

    @Test("8-word run repeated only 2 times is NOT flagged (minimum 3)")
    func twoRepetitionsNotFlagged() {
        let preamble = (0..<10).map { "preamble\($0)" }
        let run = (0..<8).map { "word\($0)" }
        let texts = preamble + run + run + ["suffix"]
        let words = makeWords(texts)

        let transcript = EngineTranscript(
            engine: .challenger, words: words,
            displayText: texts.joined(separator: " ")
        )

        let flags = Flags.checkRepeatedRuns(transcripts: [(.challenger, transcript)])
        #expect(flags.isEmpty)
    }

    @Test("Non-consecutive repetitions are NOT flagged")
    func nonConsecutiveNotFlagged() {
        let run = (0..<8).map { "word\($0)" }
        let gap = ["interruption"]
        // Run, gap, run, gap, run = 3 occurrences but not consecutive.
        let texts = run + gap + run + gap + run
        let words = makeWords(texts)

        let transcript = EngineTranscript(
            engine: .challenger, words: words,
            displayText: texts.joined(separator: " ")
        )

        let flags = Flags.checkRepeatedRuns(transcripts: [(.challenger, transcript)])
        #expect(flags.isEmpty)
    }

    @Test("Case-insensitive matching")
    func caseInsensitive() {
        let preamble = (0..<10).map { "preamble\($0)" }
        let run1 = (0..<8).map { "Word\($0)" }
        let run2 = (0..<8).map { "word\($0)" }
        let run3 = (0..<8).map { "WORD\($0)" }
        let texts = preamble + run1 + run2 + run3 + ["suffix"]
        let words = makeWords(texts)

        let transcript = EngineTranscript(
            engine: .challenger, words: words,
            displayText: texts.joined(separator: " ")
        )

        let flags = Flags.checkRepeatedRuns(transcripts: [(.challenger, transcript)])
        #expect(flags.count == 1)
    }
}
