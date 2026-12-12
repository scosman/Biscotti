import FluidAudio
import Foundation
import Testing
@testable import Transcription

/// Conformance test: our ``FluidWordBuilder`` must produce the same word
/// boundaries as FluidAudio's public `buildWordTimings(from:)`, except
/// for the documented differences listed in ``FluidWordBuilder``'s doc
/// comment.
@Suite("FluidWordBuilder conformance")
struct FluidWordBuilderConformanceTests {
    /// Fixture entry matching the JSON schema in `parakeet_token_patterns.json`.
    private struct FixtureToken: Decodable {
        var text: String
        var start: Double
        var end: Double
        var confidence: Float?
    }

    /// A cleaned FluidAudio word after filtering for documented differences.
    private struct CleanedWord {
        var word: String
        var startTime: Double
    }

    // MARK: - Conformance

    @Test("word boundaries match FluidAudio except for documented differences")
    func boundariesMatchFluidAudio() throws {
        let fixture = try loadFixture()
        let fluidWords = runFluidAudioBuilder(fixture)
        let ourWords = runOurBuilder(fixture)

        // Filter FluidAudio's words to account for documented differences:
        //   #1: we skip <unk>; FluidAudio keeps it.
        //   #2: punctuation-only new-word tokens become standalone words in
        //       FluidAudio (we append them to the previous word).
        let filteredFluidWords = filterFluidAudioWords(fluidWords)

        #expect(ourWords.count == filteredFluidWords.count, "Word count mismatch")
        if ourWords.count != filteredFluidWords.count {
            Issue.record("Ours: \(ourWords.map(\.text)), Fluid: \(filteredFluidWords.map(\.word))")
            return
        }
        compareCoreText(ours: ourWords, fluid: filteredFluidWords)
        spotCheckPatterns(ourWords)
    }

    // MARK: - Helpers

    private func loadFixture() throws -> [FixtureToken] {
        let url = try #require(
            Bundle.module.url(forResource: "parakeet_token_patterns", withExtension: "json", subdirectory: "Fixtures"),
            "Fixture parakeet_token_patterns.json not found in test bundle"
        )
        return try JSONDecoder().decode([FixtureToken].self, from: Data(contentsOf: url))
    }

    private func runFluidAudioBuilder(_ fixture: [FixtureToken]) -> [WordTiming] {
        let timings: [TokenTiming] = fixture.map {
            TokenTiming(
                token: $0.text, tokenId: -1,
                startTime: $0.start, endTime: $0.end,
                confidence: $0.confidence ?? 0
            )
        }
        return buildWordTimings(from: timings)
    }

    private func runOurBuilder(_ fixture: [FixtureToken]) -> [FluidWord] {
        let tokens: [FluidToken] = fixture.map {
            FluidToken(text: $0.text, start: $0.start, end: $0.end, confidence: $0.confidence)
        }
        return FluidWordBuilder.words(from: tokens)
    }

    private func filterFluidAudioWords(_ words: [WordTiming]) -> [CleanedWord] {
        let isPunctuationOnly: (String) -> Bool = { text in
            !text.contains(where: { $0.isLetter || $0.isNumber })
        }
        return words.compactMap { timing in
            if timing.word == "<unk>" { return nil }
            if isPunctuationOnly(timing.word) { return nil }
            // Strip <unk> that FluidAudio merged as a continuation (difference #1).
            let cleaned = timing.word.replacingOccurrences(of: "<unk>", with: "")
            if cleaned.isEmpty { return nil }
            return CleanedWord(word: cleaned, startTime: timing.startTime)
        }
    }

    private func compareCoreText(ours: [FluidWord], fluid: [CleanedWord]) {
        for (idx, (ourWord, fluidWord)) in zip(ours, fluid).enumerated() {
            let ourCore = ourWord.text.trimmingCharacters(in: .punctuationCharacters)
            let fluidCore = fluidWord.word.trimmingCharacters(in: .punctuationCharacters)
            if ourCore != fluidCore {
                Issue.record("Word \(idx) core mismatch: '\(ourWord.text)' vs '\(fluidWord.word)'")
            }
        }
    }

    private func spotCheckPatterns(_ words: [FluidWord]) {
        // Bare boundary before digits: "500" must be its own word (not "was500").
        let word500 = words.first(where: { $0.text.hasPrefix("500") })
        #expect(word500 != nil, "Expected a word starting with '500'")
        #expect(word500?.text == "500", "Bare boundary should split '500' from 'was'")

        // Bare boundary before decimal: "3.5" must be its own word.
        #expect(words.first(where: { $0.text == "3.5" }) != nil, "Expected a word '3.5'")

        // Acronym with dots: "U.S." stays one word.
        #expect(words.first(where: { $0.text.hasPrefix("U.S") }) != nil, "Expected 'U.S.' as one word")

        // Contraction: "don't" stays one word.
        #expect(words.first(where: { $0.text == "don't" }) != nil, "Expected 'don't' as one word")
    }
}
