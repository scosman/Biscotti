import TranscriptionService

// MARK: - Snapshot (input)

/// Snapshot of SpeechEngineManager state consumed by the row builder.
/// Built once when rows are needed; avoids repeated observation reads.
public struct SpeechEngineSnapshot: Equatable, Sendable {
    public var availability: AppleSpeechAvailability
    public var recommended: SpeechEngine
    public var target: SpeechEngine
    public var apple: EngineDownloadState
    public var whisper: EngineDownloadState
    public var cohere: EngineDownloadState
    public var parakeet: EngineDownloadState
    public var hasEnoughDisk: [SpeechEngine: Bool]
    public var isAnyDownloadInFlight: Bool
    public var isJobInFlight: Bool
    public var osMajor: Int
    public var languages: [SpeechEngine: LanguageTraitInput]

    public init(
        availability: AppleSpeechAvailability,
        recommended: SpeechEngine,
        target: SpeechEngine,
        apple: EngineDownloadState,
        whisper: EngineDownloadState,
        cohere: EngineDownloadState,
        parakeet: EngineDownloadState,
        hasEnoughDisk: [SpeechEngine: Bool],
        isAnyDownloadInFlight: Bool,
        isJobInFlight: Bool,
        osMajor: Int,
        languages: [SpeechEngine: LanguageTraitInput] = [:]
    ) {
        self.availability = availability
        self.recommended = recommended
        self.target = target
        self.apple = apple
        self.whisper = whisper
        self.cohere = cohere
        self.parakeet = parakeet
        self.hasEnoughDisk = hasEnoughDisk
        self.isAnyDownloadInFlight = isAnyDownloadInFlight
        self.isJobInFlight = isJobInFlight
        self.osMajor = osMajor
        self.languages = languages
    }
}

// MARK: - Row model (output)

/// View-model for a single row in the Speech to Text Model sheet.
public struct SpeechEngineRow: Equatable, Identifiable, Sendable {
    public enum Selection: Equatable, Sendable {
        case isDefault, choose, none
    }

    public enum Progress: Equatable, Sendable {
        case none, determinate(Double), indeterminate, preparing, failed(String), insufficientDisk
    }

    public enum Action: Equatable, Sendable {
        case download(enabled: Bool), retry, delete(enabled: Bool), none
    }

    public enum Unavailable: Equatable, Sendable {
        case requiresOSUpdate, notAvailable
    }

    public struct Trait: Equatable, Sendable {
        public let text: String
        public let isPro: Bool
        public let help: String?

        public init(text: String, isPro: Bool, help: String? = nil) {
            self.text = text
            self.isPro = isPro
            self.help = help
        }
    }

    public let id: SpeechEngine
    public let engine: SpeechEngine
    public let name: String
    public let isRecommended: Bool
    public let unavailable: Unavailable?
    public let selection: Selection
    public let traits: [Trait]
    /// Whether to show the "Language:" locale picker below the trait grid.
    /// True only for Apple Speech when available.
    public let showLocaleLine: Bool
    public let technicalLine: String
    public let progress: Progress
    public let action: Action

    public init(
        engine: SpeechEngine,
        name: String,
        isRecommended: Bool,
        unavailable: Unavailable?,
        selection: Selection,
        traits: [Trait],
        showLocaleLine: Bool = false,
        technicalLine: String,
        progress: Progress,
        action: Action
    ) {
        id = engine
        self.engine = engine
        self.name = name
        self.isRecommended = isRecommended
        self.unavailable = unavailable
        self.selection = selection
        self.traits = traits
        self.showLocaleLine = showLocaleLine
        self.technicalLine = technicalLine
        self.progress = progress
        self.action = action
    }
}

// MARK: - Builder

/// Pure function that builds sheet rows from a snapshot.
public enum SpeechEngineRowBuilder {
    /// Returns rows in sheet order (cohere, parakeet, apple, whisper).
    public static func rows(_ snap: SpeechEngineSnapshot) -> [SpeechEngineRow] {
        SpeechEnginePolicy.sheetOrder.map { engine in
            switch engine {
            case .cohere: fluidRow(.cohere, snap)
            case .parakeet: fluidRow(.parakeet, snap)
            case .apple: appleRow(snap)
            case .whisper: whisperRow(snap)
            }
        }
    }

    // MARK: - Apple

    private static func appleRow(_ snap: SpeechEngineSnapshot) -> SpeechEngineRow {
        let unavailable = appleUnavailable(snap)
        let isReady = unavailable == nil && snap.apple == .downloaded
        let selection = appleSelection(unavailable: unavailable, isReady: isReady, snap: snap)
        let langInput = snap.languages[.apple]
        // When Apple is unavailable, hide the trait grid entirely —
        // the footer shows the unavailable message instead (user feedback).
        let traits: [SpeechEngineRow.Trait] = unavailable == nil
            ? appleTraits(unavailable: unavailable, isReady: isReady, langInput: langInput, snap: snap)
            : []
        let progress = appleProgress(unavailable: unavailable, snap: snap)
        let action = appleAction(unavailable: unavailable, isReady: isReady, snap: snap)
        let techLine = appleTechnicalLine(isReady: isReady, snap: snap)
        // Locale picker line shows only when Apple is available
        let showLocale = unavailable == nil && snap.availability == .available

        return SpeechEngineRow(
            engine: .apple,
            name: "Apple Speech",
            isRecommended: snap.recommended == .apple,
            unavailable: unavailable,
            selection: selection,
            traits: traits,
            showLocaleLine: showLocale,
            technicalLine: techLine,
            progress: progress,
            action: action
        )
    }

    private static func appleUnavailable(_ snap: SpeechEngineSnapshot) -> SpeechEngineRow.Unavailable? {
        switch snap.availability {
        case .available:
            nil
        case .requiresOSUpdate:
            .requiresOSUpdate
        case .unavailable:
            .notAvailable
        }
    }

    private static func appleSelection(
        unavailable: SpeechEngineRow.Unavailable?,
        isReady: Bool,
        snap: SpeechEngineSnapshot
    ) -> SpeechEngineRow.Selection {
        if unavailable != nil { return .none }
        if isReady, snap.target == .apple { return .isDefault }
        if isReady { return .choose }
        return .none
    }

    private static func appleTraits(
        unavailable _: SpeechEngineRow.Unavailable?,
        isReady: Bool,
        langInput: LanguageTraitInput?,
        snap _: SpeechEngineSnapshot
    ) -> [SpeechEngineRow.Trait] {
        let builtInText = isReady ? "Built in, no download" : "Built into macOS"
        let langTrait = langTraitForEngine(langInput, engine: .apple)
        return [
            .init(text: "Good accuracy", isPro: true),
            .init(text: "Fast \u{2013} 65\u{00D7}", isPro: true),
            langTrait,
            .init(text: builtInText, isPro: true)
        ]
    }

    private static func appleProgress(
        unavailable: SpeechEngineRow.Unavailable?,
        snap: SpeechEngineSnapshot
    ) -> SpeechEngineRow.Progress {
        if unavailable != nil { return .none }
        switch snap.apple {
        case let .downloading(fraction):
            if let fraction { return .determinate(fraction) }
            return .indeterminate
        case let .failed(message):
            return .failed(message)
        default:
            return .none
        }
    }

    private static func appleAction(
        unavailable: SpeechEngineRow.Unavailable?,
        isReady: Bool,
        snap: SpeechEngineSnapshot
    ) -> SpeechEngineRow.Action {
        if unavailable != nil { return .none }
        if case .downloading = snap.apple { return .none }
        if case .failed = snap.apple { return .retry }
        if isReady { return .none }
        return .download(enabled: !snap.isAnyDownloadInFlight)
    }

    private static func appleTechnicalLine(isReady: Bool, snap: SpeechEngineSnapshot) -> String {
        var line = "SpeechTranscriber \u{00B7} macOS \(snap.osMajor)"
        if !isReady, snap.availability == .available {
            line += " \u{00B7} system download"
        }
        return line
    }

    // MARK: - Whisper

    private static func whisperRow(_ snap: SpeechEngineSnapshot) -> SpeechEngineRow {
        let isReady = snap.whisper == .downloaded
        let selection = whisperSelection(isReady: isReady, snap: snap)
        let langInput = snap.languages[.whisper]
        let traits = whisperTraits(langInput: langInput)
        let progress = whisperProgress(isReady: isReady, snap: snap)
        let action = whisperAction(isReady: isReady, snap: snap)

        return SpeechEngineRow(
            engine: .whisper,
            name: SpeechEngineDisplay.name(.whisper),
            isRecommended: snap.recommended == .whisper,
            unavailable: nil,
            selection: selection,
            traits: traits,
            technicalLine: SpeechEngineDisplay.technicalLine(.whisper),
            progress: progress,
            action: action
        )
    }

    private static func whisperSelection(
        isReady: Bool,
        snap: SpeechEngineSnapshot
    ) -> SpeechEngineRow.Selection {
        if isReady, snap.target == .whisper { return .isDefault }
        if isReady { return .choose }
        return .none
    }

    private static func whisperTraits(langInput: LanguageTraitInput?) -> [SpeechEngineRow.Trait] {
        let langTrait = langTraitForEngine(langInput, engine: .whisper)
        return [
            .init(text: "High accuracy", isPro: true),
            .init(text: "Slowest \u{2013} 15\u{00D7}", isPro: false),
            langTrait,
            .init(text: "Custom vocabulary", isPro: true)
        ]
    }

    private static func whisperProgress(
        isReady: Bool,
        snap: SpeechEngineSnapshot
    ) -> SpeechEngineRow.Progress {
        switch snap.whisper {
        case .downloading:
            return .indeterminate
        case let .failed(message):
            return .failed(message)
        default:
            break
        }
        let hasDisk = snap.hasEnoughDisk[.whisper] ?? true
        if !isReady, !hasDisk {
            return .insufficientDisk
        }
        return .none
    }

    private static func whisperAction(
        isReady: Bool,
        snap: SpeechEngineSnapshot
    ) -> SpeechEngineRow.Action {
        let hasDisk = snap.hasEnoughDisk[.whisper] ?? true
        if case .downloading = snap.whisper { return .none }
        if case .failed = snap.whisper { return .retry }
        if isReady { return .delete(enabled: true) }
        return .download(enabled: !snap.isAnyDownloadInFlight && hasDisk)
    }

    // MARK: - Fluid (Cohere / Parakeet)

    private static func fluidRow(_ engine: SpeechEngine, _ snap: SpeechEngineSnapshot) -> SpeechEngineRow {
        let state = engine == .cohere ? snap.cohere : snap.parakeet
        let isReady = state == .downloaded
        let selection = fluidSelection(isReady: isReady, engine: engine, snap: snap)
        let langInput = snap.languages[engine]
        let traits = fluidTraits(engine, langInput: langInput)
        let hasDisk = snap.hasEnoughDisk[engine] ?? true
        let progress = fluidProgress(state: state, hasDisk: hasDisk)
        let action = fluidAction(state: state, isReady: isReady, hasDisk: hasDisk, snap: snap)

        return SpeechEngineRow(
            engine: engine,
            name: SpeechEngineDisplay.name(engine),
            isRecommended: snap.recommended == engine,
            unavailable: nil,
            selection: selection,
            traits: traits,
            technicalLine: SpeechEngineDisplay.technicalLine(engine),
            progress: progress,
            action: action
        )
    }

    private static func fluidSelection(
        isReady: Bool, engine: SpeechEngine, snap: SpeechEngineSnapshot
    ) -> SpeechEngineRow.Selection {
        if isReady, snap.target == engine { return .isDefault }
        if isReady { return .choose }
        return .none
    }

    private static func fluidTraits(_ engine: SpeechEngine, langInput: LanguageTraitInput?) -> [SpeechEngineRow.Trait] {
        let speedText = engine == .cohere
            ? "Fast \u{2013} 50\u{00D7}"
            : "Very fast \u{2013} 250\u{00D7}"
        let accuracyText = engine == .cohere
            ? "Highest accuracy"
            : "High accuracy"
        let langTrait = langTraitForEngine(langInput, engine: engine)
        let vocabTrait: SpeechEngineRow.Trait = engine.supportsCustomVocabulary
            ? .init(text: "Custom vocabulary", isPro: true, help: "Works for English meetings.")
            : .init(text: "No custom vocabulary", isPro: false)
        return [
            .init(text: accuracyText, isPro: true),
            .init(text: speedText, isPro: true),
            langTrait,
            vocabTrait
        ]
    }

    private static func fluidProgress(
        state: EngineDownloadState, hasDisk: Bool
    ) -> SpeechEngineRow.Progress {
        switch state {
        case let .downloading(fraction):
            if let fraction { return .determinate(fraction) }
            return .indeterminate
        case .preparing:
            return .preparing
        case let .failed(message):
            return .failed(message)
        default:
            break
        }
        if state == .notDownloaded, !hasDisk {
            return .insufficientDisk
        }
        return .none
    }

    private static func fluidAction(
        state: EngineDownloadState, isReady: Bool, hasDisk: Bool,
        snap: SpeechEngineSnapshot
    ) -> SpeechEngineRow.Action {
        if case .downloading = state { return .none }
        if case .preparing = state { return .none }
        if case .failed = state { return .retry }
        if isReady { return .delete(enabled: true) }
        return .download(enabled: !snap.isAnyDownloadInFlight && hasDisk)
    }
}

// MARK: - Language trait helper

/// Builds the language trait for any engine.
/// Falls back to a generic trait when no `LanguageTraitInput` is provided.
private func langTraitForEngine(
    _ input: LanguageTraitInput?,
    engine: SpeechEngine
) -> SpeechEngineRow.Trait {
    guard let input else {
        // Fallback: no language data provided
        return switch engine {
        case .whisper:
            .init(text: "99 languages, auto-detection", isPro: true)
        case .apple:
            .init(text: "Manual selection", isPro: false)
        case .cohere:
            .init(text: "14 languages, auto-detection", isPro: true)
        case .parakeet:
            .init(text: "25 languages, auto-detection", isPro: true)
        }
    }
    let text = LanguageListFormatter.traitText(input)
    // Apple in manual mode is a tradeoff (minus marker)
    let isPro = switch input.mode {
    case .auto: true
    case .manual: false
    case .unavailable: false
    }
    let help = LanguageListFormatter.helpText(input)
    return .init(text: text, isPro: isPro, help: help)
}
