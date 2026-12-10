import Foundation
import Testing
import Transcription
@testable import ModelManagementUI

// MARK: - Trait text

@Suite("LanguageListFormatter -- traitText")
struct LanguageListFormatterTraitTextTests {
    @Test("auto mode shows count and auto-detection")
    func autoMode() {
        let input = LanguageTraitInput(
            codes: Array(repeating: "en", count: 25),
            mode: .auto
        )
        #expect(LanguageListFormatter.traitText(input) == "25 languages, auto-detection")
    }

    @Test("manual mode shows count and manual selection")
    func manualMode() {
        let codes = ["en", "es", "fr", "de", "pt", "it", "zh", "ja", "ko", "ru"]
        let input = LanguageTraitInput(codes: codes, mode: .manual(defaultCode: "en"))
        #expect(LanguageListFormatter.traitText(input) == "10 languages, manual selection")
    }

    @Test("unavailable mode shows Manual selection without count")
    func unavailableMode() {
        let input = LanguageTraitInput(codes: [], mode: .unavailable)
        #expect(LanguageListFormatter.traitText(input) == "Manual selection")
    }
}

// MARK: - Help text

@Suite("LanguageListFormatter -- helpText")
struct LanguageListFormatterHelpTextTests {
    private let locale = Locale(identifier: "en_US")

    @Test("short auto list (5 codes) is one paragraph with all names")
    func shortAutoList() {
        let codes = ["en", "es", "fr", "de", "pt"]
        let input = LanguageTraitInput(codes: codes, mode: .auto)
        let text = LanguageListFormatter.helpText(input, displayLocale: locale)

        #expect(text.hasPrefix("Automatic language detection for 5 languages:"))
        #expect(!text.contains("All languages:"))
        #expect(!text.contains("\n\n"))
        // All five should appear
        #expect(text.contains("English"))
        #expect(text.contains("Spanish"))
        #expect(text.contains("French"))
        #expect(text.contains("German"))
        #expect(text.contains("Portuguese"))
    }

    @Test("long auto list (>16 codes) has two paragraphs with common and full list")
    func longAutoList() {
        let codes = SpeechEngineLanguages.whisper
        let input = LanguageTraitInput(codes: codes, mode: .auto)
        let text = LanguageListFormatter.helpText(input, displayLocale: locale)

        #expect(text.contains("Automatic language detection for 100 languages including"))
        #expect(text.contains("\n\nAll languages:"))
    }

    // MARK: - Boundary at 16/17

    @Test("16 codes produces short form (no All languages)")
    func boundary16() {
        // First 16 priority codes
        let codes = Array(LanguageListFormatter.priority.prefix(16))
        let input = LanguageTraitInput(codes: codes, mode: .auto)
        let text = LanguageListFormatter.helpText(input, displayLocale: locale)

        #expect(text.hasPrefix("Automatic language detection for 16 languages:"))
        #expect(!text.contains("All languages:"))
        #expect(!text.contains("\n\n"))
    }

    @Test("17 codes produces long form (has All languages)")
    func boundary17() {
        // First 17 priority codes (priority has 20, so take 17)
        let codes = Array(LanguageListFormatter.priority.prefix(17))
        let input = LanguageTraitInput(codes: codes, mode: .auto)
        let text = LanguageListFormatter.helpText(input, displayLocale: locale)

        #expect(text.contains("17 languages including"))
        #expect(text.contains("\n\nAll languages:"))
    }

    // MARK: - Manual mode

    @Test("manual helpText starts with selection prompt and marks default")
    func manualHelpText() {
        let codes = ["en", "es", "fr", "de", "pt"]
        let input = LanguageTraitInput(codes: codes, mode: .manual(defaultCode: "en"))
        let text = LanguageListFormatter.helpText(input, displayLocale: locale)

        #expect(text.hasPrefix("You must select a language."))
        #expect(text.contains("English (default)"))
        // Other names present without (default)
        #expect(text.contains("Spanish"))
        #expect(!text.contains("Spanish (default)"))
    }

    @Test("manual long list has two paragraphs")
    func manualLongList() {
        // 20 codes from priority list
        let codes = LanguageListFormatter.priority
        let input = LanguageTraitInput(codes: codes, mode: .manual(defaultCode: "en"))
        let text = LanguageListFormatter.helpText(input, displayLocale: locale)

        #expect(text.hasPrefix("You must select a language."))
        #expect(text.contains("20 languages including"))
        #expect(text.contains("\n\nAll languages:"))
        #expect(text.contains("English (default)"))
    }

    // MARK: - Unavailable

    @Test("unavailable helpText is fixed string")
    func unavailableHelpText() {
        let input = LanguageTraitInput(codes: [], mode: .unavailable)
        let text = LanguageListFormatter.helpText(input, displayLocale: locale)
        #expect(text == "Apple Speech requires macOS 26 or later.")
    }
}

// MARK: - joinedWithAnd

@Suite("LanguageListFormatter -- joinedWithAnd")
struct LanguageListFormatterJoinTests {
    @Test("empty array returns empty string")
    func emptyArray() {
        #expect(LanguageListFormatter.joinedWithAnd([]) == "")
    }

    @Test("single item returns that item")
    func singleItem() {
        #expect(LanguageListFormatter.joinedWithAnd(["Alpha"]) == "Alpha")
    }

    @Test("two items joined with and")
    func twoItems() {
        #expect(LanguageListFormatter.joinedWithAnd(["Alpha", "Beta"]) == "Alpha and Beta")
    }

    @Test("three items: comma-separated with and before last, no Oxford comma")
    func threeItems() {
        #expect(
            LanguageListFormatter.joinedWithAnd(["Alpha", "Beta", "Gamma"])
                == "Alpha, Beta and Gamma"
        )
    }

    @Test("four items: commas with and before last")
    func fourItems() {
        #expect(
            LanguageListFormatter.joinedWithAnd(["A", "B", "C", "D"])
                == "A, B, C and D"
        )
    }
}

// MARK: - sortByPopularity

@Suite("LanguageListFormatter -- sortByPopularity")
struct LanguageListFormatterSortTests {
    @Test("priority codes come first in priority order")
    func priorityOrder() {
        // Mix of priority codes in random order
        let codes = ["fr", "en", "ko", "es"]
        let sorted = LanguageListFormatter.sortByPopularity(codes, defaultFirst: nil)
        // en is index 0 in priority, es is 1, fr is 2, ko is 8
        #expect(sorted == ["en", "es", "fr", "ko"])
    }

    @Test("speakerRank codes come after priority codes")
    func speakerRankAfterPriority() {
        // bn is in speakerRank, en is in priority
        let codes = ["bn", "en"]
        let sorted = LanguageListFormatter.sortByPopularity(codes, defaultFirst: nil)
        #expect(sorted == ["en", "bn"])
    }

    @Test("unknown codes come last, alphabetically")
    func unknownCodesLast() {
        // "xx" and "zz" are not in priority or speakerRank
        let codes = ["zz", "en", "xx"]
        let sorted = LanguageListFormatter.sortByPopularity(codes, defaultFirst: nil)
        #expect(sorted == ["en", "xx", "zz"])
    }

    @Test("defaultFirst moves that code to index 0")
    func defaultFirstMoves() {
        let codes = ["en", "es", "fr"]
        let sorted = LanguageListFormatter.sortByPopularity(codes, defaultFirst: "fr")
        #expect(sorted[0] == "fr")
        // en and es still in relative priority order after fr
        #expect(sorted[1] == "en")
        #expect(sorted[2] == "es")
    }

    @Test("defaultFirst with code already first is a no-op")
    func defaultFirstAlreadyFirst() {
        let codes = ["en", "es", "fr"]
        let sorted = LanguageListFormatter.sortByPopularity(codes, defaultFirst: "en")
        #expect(sorted == ["en", "es", "fr"])
    }
}
