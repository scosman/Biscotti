import Testing
@testable import Transcription

@Suite("SpeechEngineLanguages")
struct SpeechEngineLanguagesTests {
    // MARK: - Counts

    @Test("Whisper has exactly 100 codes")
    func whisperCount() {
        #expect(SpeechEngineLanguages.whisper.count == 100)
    }

    @Test("Cohere has exactly 14 codes")
    func cohereCount() {
        #expect(SpeechEngineLanguages.cohere.count == 14)
    }

    @Test("Parakeet has exactly 25 codes")
    func parakeetCount() {
        #expect(SpeechEngineLanguages.parakeet.count == 25)
    }

    // MARK: - No duplicates

    @Test("Whisper codes have no duplicates")
    func whisperNoDuplicates() {
        let codes = SpeechEngineLanguages.whisper
        #expect(Set(codes).count == codes.count)
    }

    @Test("Cohere codes have no duplicates")
    func cohereNoDuplicates() {
        let codes = SpeechEngineLanguages.cohere
        #expect(Set(codes).count == codes.count)
    }

    @Test("Parakeet codes have no duplicates")
    func parakeetNoDuplicates() {
        let codes = SpeechEngineLanguages.parakeet
        #expect(Set(codes).count == codes.count)
    }

    // MARK: - Non-empty codes

    @Test("All Whisper codes are non-empty")
    func whisperNonEmpty() {
        for code in SpeechEngineLanguages.whisper {
            #expect(!code.isEmpty)
        }
    }

    @Test("All Cohere codes are non-empty")
    func cohereNonEmpty() {
        for code in SpeechEngineLanguages.cohere {
            #expect(!code.isEmpty)
        }
    }

    @Test("All Parakeet codes are non-empty")
    func parakeetNonEmpty() {
        for code in SpeechEngineLanguages.parakeet {
            #expect(!code.isEmpty)
        }
    }

    // MARK: - Sanity: English present

    @Test("Whisper contains English")
    func whisperContainsEnglish() {
        #expect(SpeechEngineLanguages.whisper.contains("en"))
    }

    @Test("Cohere contains English")
    func cohereContainsEnglish() {
        #expect(SpeechEngineLanguages.cohere.contains("en"))
    }

    @Test("Parakeet contains English")
    func parakeetContainsEnglish() {
        #expect(SpeechEngineLanguages.parakeet.contains("en"))
    }
}
