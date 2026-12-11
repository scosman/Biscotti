import AppCore
import DataStore
import Foundation
import Transcription
import TranscriptionService

/// Which action is blocked by the vocabulary alert.
enum PendingActionKind {
    case choose
    case download
}

/// View model for the Speech to Text Model sheet.
///
/// Delegates all engine state to `SpeechEngineManager` via `AppCore` and
/// owns only ephemeral presentation state (alerts, pending actions).
@MainActor @Observable
public final class SpeechModelSheetViewModel {
    private let core: AppCore
    private var engines: SpeechEngineManager {
        core.speechEngines
    }

    // MARK: - Reads

    /// Row data for the sheet, built from the current engine snapshot.
    public var rows: [SpeechEngineRow] {
        SpeechEngineRowBuilder.rows(snapshot)
    }

    /// Supported Apple locales for the picker.
    public var localeOptions: [AppleLocaleOption] {
        engines.appleLocales
    }

    /// Currently resolved Apple locale.
    public var selectedLocale: String {
        engines.appleLocale
    }

    /// Whether the user's custom vocabulary preference is effectively on.
    /// Loaded in `onAppear` from persisted settings.
    public private(set) var vocabularyStoredOn = false

    // MARK: - Presentation state

    /// "Apple Speech requires macOS 26" alert.
    public var showLearnMore = false

    /// "Turn Off Custom Vocabulary?" alert.
    public var showTurnOffVocabulary = false

    /// "Can't Delete While Transcribing" alert.
    public var showCantDeleteWhileTranscribing = false

    /// Engine pending delete confirmation.
    public var deleteCandidate: SpeechEngine?

    /// Stashed action awaiting the vocabulary alert decision.
    private var pendingAction: (engine: SpeechEngine, kind: PendingActionKind)?

    // MARK: - Init

    public init(core: AppCore) {
        self.core = core
    }

    // MARK: - Lifecycle

    /// Refresh engine state, load the vocabulary preference, and mark that the
    /// user has seen the current model generation (dismisses the sidebar prompt).
    public func onAppear() async {
        await engines.refresh()
        let settings = await (try? core.store.settings()) ?? AppSettingsData()
        vocabularyStoredOn = settings.customVocabularyResolved
        // Mark generation so the "New models available" prompt dismisses.
        await engines.markModelGenerationSeen()
    }

    // MARK: - Actions

    /// Tap the Download button for an engine.
    public func tapDownload(_ engine: SpeechEngine) {
        if shouldGuardVocabulary(for: engine) {
            pendingAction = (engine, .download)
            showTurnOffVocabulary = true
            return
        }
        Task { await engines.download(engine) }
    }

    /// Tap the Retry button (same as download).
    public func tapRetry(_ engine: SpeechEngine) {
        tapDownload(engine)
    }

    /// Tap the Choose Model button for an engine.
    public func tapChoose(_ engine: SpeechEngine) {
        if shouldGuardVocabulary(for: engine) {
            pendingAction = (engine, .choose)
            showTurnOffVocabulary = true
            return
        }
        Task { await engines.writeSelectionChosen(engine) }
    }

    /// Stage a delete confirmation for the given engine.
    /// If a transcription job is in flight, show the "can't delete" alert
    /// instead of the delete confirmation (user feedback: button stays
    /// enabled but clicking explains why deletion is blocked).
    public func tapDelete(_ engine: SpeechEngine) {
        if core.transcription.isJobInFlight {
            showCantDeleteWhileTranscribing = true
            return
        }
        deleteCandidate = engine
    }

    /// Execute the pending engine deletion.
    public func confirmDelete() {
        guard let engine = deleteCandidate else { return }
        deleteCandidate = nil
        Task { await engines.delete(engine) }
    }

    /// Execute the stashed action after the user confirms vocabulary off.
    public func confirmTurnOffVocabulary() {
        showTurnOffVocabulary = false
        guard let action = pendingAction else { return }
        pendingAction = nil
        Task {
            switch action.kind {
            case .download:
                await engines.download(action.engine)
            case .choose:
                await engines.writeSelectionChosen(action.engine)
            }
        }
    }

    /// Cancel the vocabulary alert without executing the action.
    public func cancelTurnOffVocabulary() {
        showTurnOffVocabulary = false
        pendingAction = nil
    }

    /// Change the Apple locale.
    public func setLocale(_ id: String) {
        Task { await engines.setAppleLocale(id) }
    }

    // MARK: - Alert messages

    /// Message for the delete confirmation dialog.
    public func deleteMessage(for engine: SpeechEngine) -> String {
        var base = SpeechEngineDisplay.deleteFreesLabel(engine)
            ?? "You can download it again anytime."
        if vocabularyStoredOn, engines.target == engine {
            let fallback = SpeechEnginePolicy.fallbackAfterDelete(
                deleted: engine,
                recommended: engines.recommended,
                isReady: { engines.isReady($0) }
            )
            let resultingEngine = fallback ?? engine
            if !resultingEngine.supportsCustomVocabulary {
                base += " Custom vocabulary turns off until you switch to a model that supports it."
            }
        }
        return base
    }

    /// Message for the "Turn Off Custom Vocabulary?" alert.
    /// Uses the pending engine name from the stashed action.
    public var turnOffVocabularyMessage: String {
        if let engine = pendingAction?.engine {
            let name = SpeechEngineDisplay.name(engine)
            return "\(name) doesn\u{2019}t support custom vocabulary. You need to disable it to switch models."
        }
        return "This model doesn\u{2019}t support custom vocabulary. You need to disable it to switch models."
    }

    /// Message for the "Apple Speech requires macOS 26" learn-more alert.
    public var learnMoreMessage: String {
        "This Mac is running macOS \(engines.osMajorVersion). Update macOS to use Apple\u{2019}s built-in speech model. Whisper works on this Mac today."
    }

    // MARK: - Private

    /// Whether switching to or downloading the given engine should guard vocabulary.
    private func shouldGuardVocabulary(for engine: SpeechEngine) -> Bool {
        guard !engine.supportsCustomVocabulary else { return false }
        return engines.effectiveCustomVocabulary(storedPreference: vocabularyStoredOn)
    }

    /// Builds a snapshot from the current engine manager state.
    private var snapshot: SpeechEngineSnapshot {
        SpeechEngineSnapshot(
            availability: engines.appleAvailability,
            recommended: engines.recommended,
            target: engines.target,
            apple: engines.apple,
            whisper: engines.whisper,
            cohere: engines.cohere,
            parakeet: engines.parakeet,
            hasEnoughDisk: [
                .whisper: engines.hasEnoughDisk(for: .whisper),
                .cohere: engines.hasEnoughDisk(for: .cohere),
                .parakeet: engines.hasEnoughDisk(for: .parakeet)
            ],
            isAnyDownloadInFlight: engines.isAnyDownloadInFlight,
            isJobInFlight: core.transcription.isJobInFlight,
            osMajor: engines.osMajorVersion,
            languages: languageInputs
        )
    }

    /// Builds `LanguageTraitInput` values for each engine.
    private var languageInputs: [SpeechEngine: LanguageTraitInput] {
        var result: [SpeechEngine: LanguageTraitInput] = [
            .whisper: LanguageTraitInput(
                codes: SpeechEngineLanguages.whisper,
                mode: .auto
            ),
            .cohere: LanguageTraitInput(
                codes: SpeechEngineLanguages.cohere,
                mode: .auto
            ),
            .parakeet: LanguageTraitInput(
                codes: SpeechEngineLanguages.parakeet,
                mode: .auto
            )
        ]

        // Apple: use runtime locales reduced to distinct language codes
        switch engines.appleAvailability {
        case .available:
            var seen = Set<String>()
            var distinct: [String] = []
            for option in engines.appleLocales {
                let code = Locale(identifier: option.id).language.languageCode?.identifier ?? option.id
                if seen.insert(code).inserted {
                    distinct.append(code)
                }
            }
            let defaultLangCode = Locale(identifier: engines.appleLocale)
                .language.languageCode?.identifier ?? "en"
            result[.apple] = LanguageTraitInput(
                codes: distinct,
                mode: .manual(defaultCode: defaultLangCode)
            )
        default:
            result[.apple] = LanguageTraitInput(codes: [], mode: .unavailable)
        }

        return result
    }
}
