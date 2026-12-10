import Foundation

// MARK: - LanguageTraitInput

/// Input for the language trait: the engine's supported language codes
/// and whether it uses automatic detection, manual selection, or is unavailable.
public struct LanguageTraitInput: Equatable, Sendable {
    public enum Mode: Equatable, Sendable {
        /// Automatic language detection (Whisper, Cohere, Parakeet).
        case auto
        /// Manual language selection (Apple Speech). `defaultCode` is the
        /// user's current language code, shown first with "(default)".
        case manual(defaultCode: String)
        /// Engine is unavailable (macOS 15 for Apple). No count shown.
        case unavailable
    }

    public let codes: [String]
    public let mode: Mode

    public init(codes: [String], mode: Mode) {
        self.codes = codes
        self.mode = mode
    }
}

// MARK: - LanguageListFormatter

/// Formats language trait text and help tags for the Speech to Text Model sheet.
/// Pure functions; all display names come from `Locale.localizedString(forLanguageCode:)`.
public enum LanguageListFormatter {
    // MARK: - Priority list (UI design SS2.7)

    /// Languages in the fixed priority order (popularity, skewed to
    /// European user base). Used to rank `{common}` and short lists.
    public static let priority: [String] = [
        "en", "es", "fr", "de", "pt", "it", "zh", "ja", "ko", "ru",
        "ar", "hi", "nl", "pl", "tr", "sv", "uk", "vi", "id", "cs"
    ]

    /// Remaining languages ranked by total speakers (L1+L2, Ethnologue).
    /// Languages already in `priority` are excluded. Used after `priority`
    /// and before the alphabetical tail.
    public static let speakerRank: [String] = [
        "bn", "ms", "fa", "th", "ta", "ur", "te", "mr", "gu", "kn",
        "ml", "my", "am", "ro", "hu", "el", "bg", "sr", "hr", "sk",
        "fi", "da", "he", "no", "ka", "az", "uz", "kk", "si", "km",
        "ne", "sd", "pa", "sw", "ha", "yo", "so", "af", "sq", "hy",
        "bs", "sl", "lt", "lv", "et", "mk", "mn", "tg", "ps",
        "mt", "is", "cy", "eu", "gl", "ca", "lb", "la",
        "lo", "tk", "tt", "ba", "oc", "br", "mi",
        "sa", "fo", "nn", "yi", "sn", "ln", "mg", "jw", "su",
        "tl", "haw", "bo", "as", "ht", "yue", "be"
    ]

    // MARK: - Trait text

    /// Short label for the trait cell: "25 languages, auto-detection" /
    /// "30 languages, manual selection" / "Manual selection" (unavailable).
    public static func traitText(_ input: LanguageTraitInput) -> String {
        switch input.mode {
        case .auto:
            "\(input.codes.count) languages, auto-detection"
        case .manual:
            "\(input.codes.count) languages, manual selection"
        case .unavailable:
            "Manual selection"
        }
    }

    // MARK: - Help text

    /// Full help tag text per UI design SS2.7.
    /// - Parameter displayLocale: locale for `localizedString(forLanguageCode:)`.
    public static func helpText(
        _ input: LanguageTraitInput,
        displayLocale: Locale = .current
    ) -> String {
        switch input.mode {
        case .unavailable:
            "Apple Speech requires macOS 26 or later."

        case .auto:
            autoHelpText(codes: input.codes, displayLocale: displayLocale)

        case let .manual(defaultCode):
            manualHelpText(
                codes: input.codes,
                defaultCode: defaultCode,
                displayLocale: displayLocale
            )
        }
    }

    // MARK: - Private

    private static func autoHelpText(
        codes: [String],
        displayLocale: Locale
    ) -> String {
        let sorted = sortByPopularity(codes, defaultFirst: nil)
        let names = sorted.map { displayName($0, in: displayLocale) }
        let count = codes.count

        if count <= 16 {
            // Short list: one paragraph, all in popularity order
            let list = joinedWithAnd(names)
            return "Automatic language detection for \(count) languages: \(list)."
        }
        // Long list: two paragraphs
        let common = joinedWithAnd(Array(names.prefix(10)))
        let allNames = sortedAlphabetically(codes, displayLocale: displayLocale)
        let allList = allNames.joined(separator: ", ")
        return "Automatic language detection for \(count) languages including \(common).\n\nAll languages: \(allList)."
    }

    private static func manualHelpText(
        codes: [String],
        defaultCode: String,
        displayLocale: Locale
    ) -> String {
        let sorted = sortByPopularity(codes, defaultFirst: defaultCode)
        let names = sorted.map { code -> String in
            let name = displayName(code, in: displayLocale)
            return code == defaultCode ? "\(name) (default)" : name
        }
        let count = codes.count

        if count <= 16 {
            let list = joinedWithAnd(names)
            return "You must select a language. \(count) languages: \(list)."
        }
        let common = joinedWithAnd(Array(names.prefix(10)))
        let allNames = sortedAlphabetically(codes, displayLocale: displayLocale)
        let allList = allNames.joined(separator: ", ")
        return "You must select a language. \(count) languages including \(common).\n\nAll languages: \(allList)."
    }

    // MARK: - Sorting

    /// Sorts codes by popularity: priority list first (in order), then
    /// speakerRank (in order), then remaining alphabetically.
    /// If `defaultFirst` is non-nil, that code is moved to index 0.
    static func sortByPopularity(
        _ codes: [String],
        defaultFirst: String?
    ) -> [String] {
        let codeSet = Set(codes)
        var result: [String] = []

        // Priority list, in order
        for code in priority where codeSet.contains(code) {
            result.append(code)
        }
        // Speaker rank, in order
        for code in speakerRank where codeSet.contains(code) {
            if !result.contains(code) {
                result.append(code)
            }
        }
        // Remaining, alphabetically
        let covered = Set(result)
        let remaining = codes.filter { !covered.contains($0) }.sorted()
        result.append(contentsOf: remaining)

        // Move defaultFirst to front
        if let defaultFirst, let idx = result.firstIndex(of: defaultFirst), idx > 0 {
            result.remove(at: idx)
            result.insert(defaultFirst, at: 0)
        }

        return result
    }

    /// All codes alphabetically by localized display name.
    private static func sortedAlphabetically(
        _ codes: [String],
        displayLocale: Locale
    ) -> [String] {
        codes
            .map { (code: $0, name: displayName($0, in: displayLocale)) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            .map(\.name)
    }

    /// Joins items with ", " and the last two with " and " (no Oxford comma).
    static func joinedWithAnd(_ items: [String]) -> String {
        switch items.count {
        case 0: return ""
        case 1: return items[0]
        case 2: return "\(items[0]) and \(items[1])"
        default:
            let allButLast = items.dropLast().joined(separator: ", ")
            return "\(allButLast) and \(items.last!)" // swiftlint:disable:this force_unwrapping
        }
    }

    private static func displayName(_ code: String, in locale: Locale) -> String {
        locale.localizedString(forLanguageCode: code) ?? code
    }
}
