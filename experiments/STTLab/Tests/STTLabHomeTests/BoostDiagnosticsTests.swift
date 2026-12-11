import STTLabCore
@testable import STTLabHome
@_spi(STTLab) import Transcription
import Testing

@Suite("FluidRunner.buildDiagnostics")
struct BoostDiagnosticsTests {
    @Test("termIndex resolves against the raw vocabulary, not the filtered list")
    func termIndexResolvesAgainstRawVocabulary() {
        // Raw vocab has a <4-char term ("AI") at index 1 that filterTerms drops.
        // The kept term "Biscotti" is at raw index 2.
        let rawVocab = ["WhisperKit", "AI", "Biscotti"]
        let decisions = [
            FluidVocabularyBooster.Decision(
                candidate: FluidVocabularyBooster.Candidate(
                    wordRange: 5 ..< 6,
                    term: "Biscotti",
                    fit: 0.5,
                    originalScore: -2.0
                ),
                tier: .high,
                minProbability: 0.3,
                originalFrequency: 1
            ),
        ]

        let diag = FluidRunner.buildDiagnostics(
            from: decisions,
            rawVocabulary: rawVocab,
            windows: 10,
            rescoreSeconds: 1.5
        )

        #expect(diag.events.count == 1)
        // "Biscotti" is at raw index 2 — not index 1 (which it would be in
        // the filtered list ["WhisperKit", "Biscotti"]).
        #expect(diag.events[0].termIndex == 2)
        #expect(diag.events[0].wordStart == 5)
        #expect(diag.events[0].wordEnd == 6)
        #expect(diag.events[0].tier == "high")
        #expect(diag.highCount == 1)
        #expect(diag.lowCount == 0)
        #expect(diag.windows == 10)
    }
}
