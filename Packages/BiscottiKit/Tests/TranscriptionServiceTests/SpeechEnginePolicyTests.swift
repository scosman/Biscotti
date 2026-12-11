import Foundation
import Testing
import Transcription
import TranscriptionService

// MARK: - SpeechEnginePolicy

@Suite("SpeechEnginePolicy")
struct SpeechEnginePolicyTests {
    @Test("recommends Cohere for 16+ GB RAM")
    func recommendsCohere16GB() {
        #expect(SpeechEnginePolicy.recommended(ramGB: 16) == .cohere)
        #expect(SpeechEnginePolicy.recommended(ramGB: 32) == .cohere)
        #expect(SpeechEnginePolicy.recommended(ramGB: 64) == .cohere)
    }

    @Test("recommends Parakeet for less than 16 GB RAM")
    func recommendsParakeetLowRAM() {
        #expect(SpeechEnginePolicy.recommended(ramGB: 8) == .parakeet)
        #expect(SpeechEnginePolicy.recommended(ramGB: 15) == .parakeet)
    }

    @Test("sheetOrder is Cohere, Parakeet, Whisper, Apple")
    func sheetOrderCorrect() {
        #expect(SpeechEnginePolicy.sheetOrder == [.cohere, .parakeet, .whisper, .apple])
    }

    @Test("vocabularyEngine returns recommended when it is capable")
    func vocabularyEngineRecommendedCapable() {
        // If recommended engine supports vocabulary, return it
        let result = SpeechEnginePolicy.vocabularyEngine(
            recommended: .whisper,
            capable: { $0 == .whisper }
        )
        #expect(result == .whisper)
    }

    @Test("vocabularyEngine falls back to Parakeet when recommended is not capable")
    func vocabularyEngineFallsBackToParakeet() {
        // Recommended is Cohere (not vocab-capable); Parakeet is capable -> Parakeet
        let result = SpeechEnginePolicy.vocabularyEngine(
            recommended: .cohere,
            capable: { $0 == .whisper || $0 == .parakeet }
        )
        #expect(result == .parakeet)
    }

    @Test("vocabularyEngine falls back to Whisper when Parakeet cannot run")
    func vocabularyEngineFallsBackToWhisperNoParakeet() {
        let result = SpeechEnginePolicy.vocabularyEngine(
            recommended: .cohere,
            capable: { $0 == .whisper || $0 == .parakeet },
            canRunParakeet: false
        )
        #expect(result == .whisper)
    }

    @Test("vocabularyEngine falls back to Whisper when no other engine is capable")
    func vocabularyEngineFallsBackToWhisperNoneCapable() {
        let result = SpeechEnginePolicy.vocabularyEngine(
            recommended: .cohere,
            capable: { $0 == .whisper }
        )
        #expect(result == .whisper)
    }

    @Test("fallbackAfterDelete prefers recommended when ready and not deleted")
    func fallbackPrefersRecommended() {
        let result = SpeechEnginePolicy.fallbackAfterDelete(
            deleted: .whisper,
            recommended: .cohere,
            isReady: { $0 == .cohere }
        )
        #expect(result == .cohere)
    }

    @Test("fallbackAfterDelete skips recommended when it is the deleted engine")
    func fallbackSkipsDeletedRecommended() {
        let result = SpeechEnginePolicy.fallbackAfterDelete(
            deleted: .cohere,
            recommended: .cohere,
            isReady: { $0 == .whisper || $0 == .parakeet }
        )
        // First ready in sheetOrder that isn't cohere: parakeet
        #expect(result == .parakeet)
    }

    @Test("fallbackAfterDelete returns nil when no engine is ready")
    func fallbackNilWhenNoneReady() {
        let result = SpeechEnginePolicy.fallbackAfterDelete(
            deleted: .whisper,
            recommended: .cohere,
            isReady: { _ in false }
        )
        #expect(result == nil)
    }

    @Test("fallbackAfterDelete returns first ready in sheetOrder when recommended not ready")
    func fallbackFirstReadyInOrder() {
        let result = SpeechEnginePolicy.fallbackAfterDelete(
            deleted: .whisper,
            recommended: .cohere,
            isReady: { $0 == .apple } // cohere not ready, apple is
        )
        #expect(result == .apple)
    }

    @Test("systemRAMGB returns a positive value")
    func systemRAMPositive() {
        #expect(SpeechEnginePolicy.systemRAMGB > 0)
    }

    // MARK: - shouldShowWelcomeAlert

    @Test("welcome alert shows when both welcomeShown and chosenInGeneration are behind")
    func welcomeAlertShowsBothBehind() {
        #expect(
            SpeechEnginePolicy.shouldShowWelcomeAlert(
                welcomeShown: 0, chosenInGeneration: 0
            ) == true
        )
    }

    @Test("welcome alert hidden when welcomeShown is current (already shown)")
    func welcomeAlertHiddenWhenAlreadyShown() {
        let gen = SpeechEnginePolicy.currentModelGeneration
        #expect(
            SpeechEnginePolicy.shouldShowWelcomeAlert(
                welcomeShown: gen, chosenInGeneration: 0
            ) == false
        )
    }

    @Test("welcome alert hidden when chosenInGeneration is current (user chose)")
    func welcomeAlertHiddenWhenUserChose() {
        let gen = SpeechEnginePolicy.currentModelGeneration
        #expect(
            SpeechEnginePolicy.shouldShowWelcomeAlert(
                welcomeShown: 0, chosenInGeneration: gen
            ) == false
        )
    }

    @Test("welcome alert hidden when both are current")
    func welcomeAlertHiddenWhenBothCurrent() {
        let gen = SpeechEnginePolicy.currentModelGeneration
        #expect(
            SpeechEnginePolicy.shouldShowWelcomeAlert(
                welcomeShown: gen, chosenInGeneration: gen
            ) == false
        )
    }
}

// MARK: - AppleLocalePolicy

@Suite("AppleLocalePolicy")
struct AppleLocalePolicyTests {
    @Test("defaultLocale returns equivalent when present in supported")
    func defaultLocaleReturnsEquivalent() {
        let result = AppleLocalePolicy.defaultLocale(
            current: Locale(identifier: "en_US"),
            supported: ["en_US", "fr_FR", "de_DE"],
            equivalent: "en_US"
        )
        #expect(result == "en_US")
    }

    @Test("defaultLocale returns same-language fallback when equivalent is nil")
    func defaultLocaleSameLanguageFallback() {
        let result = AppleLocalePolicy.defaultLocale(
            current: Locale(identifier: "fr_CA"),
            supported: ["en_US", "fr_FR", "de_DE"],
            equivalent: nil
        )
        #expect(result == "fr_FR")
    }

    @Test("defaultLocale returns en_US when no match")
    func defaultLocaleEnUSFallback() {
        let result = AppleLocalePolicy.defaultLocale(
            current: Locale(identifier: "ja_JP"),
            supported: ["en_US", "fr_FR", "de_DE"],
            equivalent: nil
        )
        #expect(result == "en_US")
    }

    @Test("options returns sorted AppleLocaleOption values")
    func optionsSorted() {
        let result = AppleLocalePolicy.options(
            for: ["fr_FR", "de_DE", "en_US"],
            displayLocale: Locale(identifier: "en_US")
        )
        #expect(result.count == 3)
        // Sorted by displayName: English, French, German
        #expect(result[0].id == "en_US")
        #expect(result[1].id == "fr_FR")
        #expect(result[2].id == "de_DE")

        // Each option has non-empty displayName and languageName
        for option in result {
            #expect(!option.displayName.isEmpty)
            #expect(!option.languageName.isEmpty)
        }
    }
}
