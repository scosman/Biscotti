import Foundation
import Transcription

// MARK: - SpeechEnginePolicy

/// Engine recommendation, ordering, vocabulary, and delete-fallback policies.
/// Pure functions — no state, no I/O, fully testable.
public enum SpeechEnginePolicy {
    /// Bump this whenever a new model ships. The sidebar "New models available"
    /// prompt appears when `sttEngineChosenInGeneration < currentModelGeneration`.
    /// Generation 1 = initial Fluid v2 launch (Cohere Nano + Parakeet Ultra).
    public static let currentModelGeneration = 1

    /// Whether the welcome alert should be shown. True when the user has not
    /// seen the alert for the current generation AND has not seen the model
    /// choices for the current generation. Pure predicate, fully testable.
    /// The `generation` parameter defaults to `currentModelGeneration` and
    /// can be overridden in tests to simulate a future generation bump.
    public static func shouldShowWelcomeAlert(
        welcomeShown: Int,
        chosenInGeneration: Int,
        generation: Int = currentModelGeneration
    ) -> Bool {
        welcomeShown < generation
            && chosenInGeneration < generation
    }

    /// RAM-based recommendation (functional spec §8.6):
    /// Cohere for 16 GB+, Parakeet Ultra for < 16 GB.
    /// Apple and Whisper are never recommended.
    public static func recommended(ramGB: Int) -> SpeechEngine {
        ramGB >= 16 ? .cohere : .parakeet
    }

    /// Fixed row order for the Speech to Text Model sheet and Re-transcribe
    /// submenu: Cohere Nano, Parakeet Ultra, Whisper, Apple Speech.
    public static let sheetOrder: [SpeechEngine] = [.cohere, .parakeet, .whisper, .apple]

    /// The vocabulary-capable engine the app should offer when vocabulary
    /// needs to be enabled but the target can't use it.
    ///
    /// Fallback order (functional spec §7.3):
    /// 1. The recommended engine, if it supports vocabulary.
    /// 2. Parakeet Ultra, if this Mac can run it (always true on Apple Silicon).
    /// 3. Whisper (always available as a last resort).
    public static func vocabularyEngine(
        recommended: SpeechEngine,
        capable: (SpeechEngine) -> Bool,
        canRunParakeet: Bool = true
    ) -> SpeechEngine {
        if capable(recommended) { return recommended }
        if canRunParakeet, capable(.parakeet) { return .parakeet }
        return .whisper
    }

    /// Target engine after the user deletes `deleted`. Returns nil when no
    /// ready engine exists (the row shows Download).
    public static func fallbackAfterDelete(
        deleted: SpeechEngine,
        recommended: SpeechEngine,
        isReady: (SpeechEngine) -> Bool
    ) -> SpeechEngine? {
        // Prefer the recommended engine if it's not the one being deleted
        if recommended != deleted, isReady(recommended) {
            return recommended
        }
        // Else first ready engine in sheet order that isn't the deleted one
        for engine in sheetOrder where engine != deleted {
            if isReady(engine) {
                return engine
            }
        }
        return nil
    }

    /// Physical RAM in GB, read from `ProcessInfo`.
    /// Injectable override for tests via the manager's `ramGB` parameter.
    public static var systemRAMGB: Int {
        Int(ProcessInfo.processInfo.physicalMemory / (1024 * 1024 * 1024))
    }
}

// MARK: - AppleLocalePolicy

/// Pure locale resolution and display logic for Apple Speech.
public enum AppleLocalePolicy {
    /// Resolves the default Apple locale per functional spec §6.2:
    /// 1. `equivalent` (the exact/equivalent match) if non-nil and in `supported`.
    /// 2. Else a supported locale whose language code matches `current`'s,
    ///    preferring the language's primary region (e.g. `fr_FR` for French).
    /// 3. Else `en_US`.
    public static func defaultLocale(
        current: Locale,
        supported: [String],
        equivalent: String?
    ) -> String {
        // 1. Exact/equivalent match
        if let equivalent, supported.contains(equivalent) {
            return equivalent
        }

        // 2. Same-language fallback
        let currentLanguage = current.language.languageCode?.identifier ?? ""
        let sameLanguage = supported.filter { id in
            Locale(identifier: id).language.languageCode?.identifier == currentLanguage
        }
        if !sameLanguage.isEmpty {
            // Prefer the language's "default region" locale
            let primaryRegion = Locale(languageCode: Locale.LanguageCode(currentLanguage))
            let primaryID = primaryRegion.identifier
            if sameLanguage.contains(primaryID) {
                return primaryID
            }
            return sameLanguage[0]
        }

        // 3. en_US fallback
        return "en_US"
    }

    /// Builds sorted display options from supported locale identifiers.
    public static func options(
        for supported: [String],
        displayLocale: Locale = .current
    ) -> [AppleLocaleOption] {
        supported.map { id in
            let displayName = displayLocale.localizedString(forIdentifier: id) ?? id
            let languageName = displayLocale.localizedString(
                forLanguageCode: Locale(identifier: id).language.languageCode?.identifier ?? ""
            ) ?? id
            return AppleLocaleOption(
                id: id,
                displayName: displayName,
                languageName: languageName
            )
        }
        .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }
}
