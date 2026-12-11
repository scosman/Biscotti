import DataStore
import Foundation
import os
import Transcription

/// Status string emitted by the engine when the warm-up (first-load compile)
/// runs after a Fluid model download. Matches the literal in
/// `InProcessTranscriptionEngine.downloadFluidIfNeeded`.
private let preparingModelStatus = "Preparing speech-to-text model"

/// Single owner of speech-engine state in the app process.
///
/// Mirrors `Intelligence.ModelManager` for LLMs. Onboarding, the STT sheet,
/// and Settings all read and act through this. The manager uses its own
/// `Transcriber` (via the `Transcribing` seam) for downloads/presence/delete
/// so a job's `shutdown()` never cuts a sheet download.
@MainActor @Observable
public final class SpeechEngineManager {
    // MARK: - Observable state

    /// User's explicit engine choice. `nil` = no explicit choice (follow recommendation).
    public private(set) var selection: SpeechEngine?

    /// Generation counter for model awareness. Default 0 (never seen the
    /// selection screen). Set to `currentModelGeneration` when the user sees
    /// the model-choice sheet (any entry), completes onboarding's model step,
    /// or clicks the sidebar upgrade prompt. App-made writes (pin,
    /// persistTargetIfUnset) do NOT set it.
    public private(set) var sttEngineChosenInGeneration: Int = 0

    /// Generation counter for the welcome alert. Default 0 (never shown).
    /// Set to `currentModelGeneration` the first time the welcome alert is
    /// presented after a generation bump.
    public private(set) var sttGenerationWelcomeShown: Int = 0

    /// Current Apple Speech availability.
    public private(set) var appleAvailability: AppleSpeechAvailability = .requiresOSUpdate(
        currentMajor: ProcessInfo.processInfo.operatingSystemVersion.majorVersion
    )

    /// Sorted list of supported Apple locales for the picker.
    public private(set) var appleLocales: [AppleLocaleOption] = []

    /// Resolved Apple locale (stored if valid, else computed default).
    public private(set) var appleLocale: String = "en_US"

    /// Apple asset download/install state.
    public package(set) var apple: EngineDownloadState = .notDownloaded

    /// Whisper model download state.
    public package(set) var whisper: EngineDownloadState = .notDownloaded

    /// Speaker ID model download state.
    public package(set) var speakerID: EngineDownloadState = .notDownloaded

    /// Cohere Nano model download state.
    public package(set) var cohere: EngineDownloadState = .notDownloaded

    /// Parakeet Ultra model download state.
    public package(set) var parakeet: EngineDownloadState = .notDownloaded

    /// Per-engine disk-space availability. Apple is always true (system-managed).
    private var diskMap: [SpeechEngine: Bool] = [
        .whisper: true, .apple: true, .cohere: true, .parakeet: true
    ]

    // MARK: - Derived

    /// The engine the UI badges as Recommended and the target when the
    /// user has made no explicit choice.
    public var recommended: SpeechEngine {
        SpeechEnginePolicy.recommended(ramGB: ramGB)
    }

    /// The engine that transcribes new meetings.
    /// Selection if set (and Apple is available when apple is selected), else recommended.
    public var target: SpeechEngine {
        if let selection {
            if selection == .apple, case .available = appleAvailability {
                return .apple
            } else if selection == .apple {
                return recommended
            }
            return selection
        }
        return recommended
    }

    /// Whether the given engine is ready to transcribe.
    public func isReady(_ engine: SpeechEngine) -> Bool {
        switch engine {
        case .apple:
            if case .available = appleAvailability, apple == .downloaded {
                return true
            }
            return false
        case .whisper:
            return whisper == .downloaded
        case .cohere:
            return cohere == .downloaded
        case .parakeet:
            return parakeet == .downloaded
        }
    }

    /// Whether the current target engine is ready.
    public var targetReady: Bool {
        isReady(target)
    }

    /// Whether any download is in flight (any engine or speaker ID).
    public var isAnyDownloadInFlight: Bool {
        isInFlight(apple) || isInFlight(whisper) || isInFlight(speakerID)
            || isInFlight(cohere) || isInFlight(parakeet)
    }

    /// Whether there is enough disk space for the given engine's download.
    public func hasEnoughDisk(for engine: SpeechEngine) -> Bool {
        diskMap[engine] ?? true
    }

    /// Whether the given engine supports custom vocabulary biasing.
    public func isVocabularyCapable(_ engine: SpeechEngine) -> Bool {
        engine.supportsCustomVocabulary
    }

    /// The vocabulary-capable engine the app should offer when the target
    /// can't use vocabulary.
    public var vocabularyEngine: SpeechEngine {
        SpeechEnginePolicy.vocabularyEngine(
            recommended: recommended,
            capable: { $0.supportsCustomVocabulary }
        )
    }

    /// The language name from the resolved locale.
    public var appleLanguageName: String {
        appleLocales.first(where: { $0.id == appleLocale })?.languageName
            ?? Locale.current.localizedString(
                forLanguageCode: Locale(identifier: appleLocale)
                    .language.languageCode?.identifier ?? ""
            )
            ?? "English"
    }

    /// Summary label for the current target engine (used in Settings/onboarding).
    public var summaryLabel: String {
        switch target {
        case .apple:
            "Apple Speech (\(appleLanguageName) only)"
        case .whisper, .cohere, .parakeet:
            SpeechEngineDisplay.name(target)
        }
    }

    /// Current macOS major version.
    public var osMajorVersion: Int {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion
    }

    /// Config for a transcription job using the current target engine.
    public func jobConfig() -> TranscriptionConfig {
        switch target {
        case .apple: .apple(locale: appleLocale)
        case .whisper: .whisper()
        case .cohere: .cohere()
        case .parakeet: .parakeet()
        }
    }

    /// Model components needed by the current target engine.
    public func jobComponents() -> Set<ModelComponent> {
        .required(for: target)
    }

    /// Whether custom vocabulary is effectively on.
    /// Returns true only when the stored preference is on AND the target
    /// engine supports custom vocabulary.
    public func effectiveCustomVocabulary(storedPreference: Bool) -> Bool {
        storedPreference && isVocabularyCapable(target)
    }

    /// Whether the sidebar should show the "New models available" prompt.
    /// True when the user has not seen the current generation's model choices.
    /// Applies to any selected engine — not just Whisper (user decision).
    public var showUpgradePrompt: Bool {
        sttEngineChosenInGeneration < SpeechEnginePolicy.currentModelGeneration
    }

    /// Whether the welcome alert should be shown on the first main-window
    /// appearance. True when the user has not seen the welcome alert for
    /// this generation AND has not yet seen the model choices. Delegates
    /// to the pure predicate on ``SpeechEnginePolicy``.
    public var showWelcomeAlert: Bool {
        SpeechEnginePolicy.shouldShowWelcomeAlert(
            welcomeShown: sttGenerationWelcomeShown,
            chosenInGeneration: sttEngineChosenInGeneration
        )
    }

    // MARK: - Dependencies

    private let store: DataStore
    private let transcriber: any Transcribing
    private let appleProvider: any AppleSpeechProviding
    private let diskProbe: @Sendable () -> Int64?
    private let isJobInFlightFn: @MainActor () -> Bool
    let ramGB: Int
    private let logger = Logger(
        subsystem: "net.scosman.biscotti",
        category: "SpeechEngineManager"
    )

    private static let whisperDiskMinimumBytes: Int64 = 750 * 1_048_576

    // MARK: - Init

    public init(
        store: DataStore,
        transcriber: any Transcribing,
        apple: any AppleSpeechProviding,
        diskProbe: @escaping @Sendable () -> Int64?,
        isJobInFlight: @escaping @MainActor () -> Bool,
        ramGB: Int = SpeechEnginePolicy.systemRAMGB
    ) {
        self.store = store
        self.transcriber = transcriber
        appleProvider = apple
        self.diskProbe = diskProbe
        isJobInFlightFn = isJobInFlight
        self.ramGB = ramGB
    }

    // MARK: - Refresh

    /// Recomputes all state from live sources and persistence.
    /// Called on launch, Settings load, sheet open, onboarding model step.
    public func refresh() async {
        await refreshAppleState()
        await refreshSettings()
        await refreshDownloadStates()
        refreshDiskMap()
    }

    // MARK: - Private

    /// Sets selection, persists `sttEngineSelection`. When the engine is
    /// `.apple`, also persists `appleSpeechLocale` if the stored value is empty.
    /// Does NOT set `sttEngineChosenInGeneration`.
    private func writeSelection(_ engine: SpeechEngine) async {
        selection = engine
        let locale = appleLocale
        do {
            try await store.updateSettings { settings in
                settings.sttEngineSelection = engine.rawValue
                if engine == .apple, settings.appleSpeechLocale.isEmpty {
                    settings.appleSpeechLocale = locale
                }
            }
        } catch {
            logger.error("Failed to persist engine selection: \(error)")
        }
    }

    /// Sets selection AND marks the current model generation. Used for
    /// explicit user actions (choose/download in sheet, onboarding pick,
    /// sidebar upgrade prompt).
    public func writeSelectionChosen(_ engine: SpeechEngine) async {
        selection = engine
        sttEngineChosenInGeneration = SpeechEnginePolicy.currentModelGeneration
        let locale = appleLocale
        let gen = SpeechEnginePolicy.currentModelGeneration
        do {
            try await store.updateSettings { settings in
                settings.sttEngineSelection = engine.rawValue
                settings.sttEngineChosenInGeneration = gen
                if engine == .apple, settings.appleSpeechLocale.isEmpty {
                    settings.appleSpeechLocale = locale
                }
            }
        } catch {
            logger.error("Failed to persist engine selection (chosen): \(error)")
        }
    }

    /// Whether `state` is in-flight (downloading or preparing).
    private func isInFlight(_ state: EngineDownloadState) -> Bool {
        switch state {
        case .downloading, .preparing: true
        default: false
        }
    }

    /// Sets a row to `.downloaded` / `.notDownloaded` from `isPresent`,
    /// unless a download is in flight. Writes only if the row is unchanged
    /// once `isPresent` returns: a download that started or finished during
    /// the check keeps its state (otherwise the stale result would clear an
    /// in-flight mark and let a second download start).
    private func refreshDownloadState(
        _ row: ReferenceWritableKeyPath<SpeechEngineManager, EngineDownloadState>,
        isPresent: @MainActor () async -> Bool
    ) async {
        let before = self[keyPath: row]
        guard !isInFlight(before) else { return }
        let present = await isPresent()
        guard self[keyPath: row] == before else { return }
        self[keyPath: row] = present ? .downloaded : .notDownloaded
    }

    // MARK: - Refresh helpers (extracted for body-length)

    private func refreshAppleState() async {
        appleAvailability = appleProvider.availability()
        var supported: [String] = []
        if case .available = appleAvailability {
            supported = await appleProvider.supportedLocales()
            appleLocales = AppleLocalePolicy.options(for: supported)
        } else {
            appleLocales = []
        }

        let settings = await (try? store.settings()) ?? AppSettingsData()
        let storedLocale = settings.appleSpeechLocale
        if !storedLocale.isEmpty, supported.contains(storedLocale) {
            appleLocale = storedLocale
        } else {
            let equivalent = await appleProvider.supportedLocale(
                equivalentTo: Locale.current.identifier
            )
            appleLocale = AppleLocalePolicy.defaultLocale(
                current: .current,
                supported: supported,
                equivalent: equivalent
            )
        }
    }

    private func refreshSettings() async {
        let settings = await (try? store.settings()) ?? AppSettingsData()
        selection = SpeechEngine(rawValue: settings.sttEngineSelection)
        sttEngineChosenInGeneration = settings.sttEngineChosenInGeneration
        sttGenerationWelcomeShown = settings.sttGenerationWelcomeShown
    }

    private func refreshDownloadStates() async {
        await refreshDownloadState(\.whisper) { await transcriber.modelsPresent([.whisper]) }
        await refreshDownloadState(\.speakerID) { await transcriber.modelsPresent([.speakerID]) }
        if case .available = appleAvailability {
            await refreshDownloadState(\.apple) { await appleProvider.assetsInstalled(locale: appleLocale) }
        } else if !isInFlight(apple) {
            apple = .notDownloaded
        }
        await refreshDownloadState(\.cohere) { await transcriber.modelsPresent([.cohere]) }
        await refreshDownloadState(\.parakeet) { await transcriber.modelsPresent([.parakeet]) }
    }

    private func refreshDiskMap() {
        let available = diskProbe() ?? .max
        diskMap[.whisper] = available >= Self.whisperDiskMinimumBytes
        diskMap[.cohere] = available >= FluidModelCatalog.cohereNano.estimatedDownloadBytes
        diskMap[.parakeet] = available >= FluidModelCatalog.parakeetUltra.estimatedDownloadBytes + FluidModelCatalog.parakeetUltra.boostingEstimatedBytes
        diskMap[.apple] = true
    }
}

// MARK: - Actions (extracted for lint body-length + cyclomatic-complexity)

public extension SpeechEngineManager {
    /// Download an engine. Saves selection immediately before the download starts.
    /// Sets `sttEngineChosenInGeneration` to current (this is an explicit user action).
    func download(_ engine: SpeechEngine) async {
        guard canStartDownload(engine) else { return }
        // Mark in flight before the first `await`, so the guard above and
        // this mark are one main-actor step: a download started while the
        // selection is being saved is refused.
        markInFlight(engine)
        await writeSelectionChosen(engine)
        switch engine {
        case .whisper: await downloadWhisperModels()
        case .apple: await downloadAppleAssets()
        case .cohere: await downloadFluidModel(engine: .cohere)
        case .parakeet: await downloadFluidModel(engine: .parakeet)
        }
    }

    /// Select an already-ready engine. Requires `isReady(engine)`.
    /// Sets `sttEngineChosenInGeneration` to current (this is an explicit user action).
    func choose(_ engine: SpeechEngine) async {
        guard isReady(engine) else { return }
        await writeSelectionChosen(engine)
    }

    /// Delete an engine's model files and fall back if it was the target.
    func delete(_ engine: SpeechEngine) async {
        guard engine != .apple else { return }
        guard downloadState(for: engine) == .downloaded else { return }
        guard !isJobInFlightFn() else { return }
        do {
            switch engine {
            case .whisper:
                try await transcriber.deleteModels([.whisper])
                whisper = .notDownloaded
            case .cohere:
                try await transcriber.deleteModels([.cohere])
                cohere = .notDownloaded
            case .parakeet:
                try await transcriber.deleteModels([.parakeet])
                parakeet = .notDownloaded
            case .apple:
                return
            }
        } catch {
            logger.error("delete(\(engine.rawValue)) failed: \(error)")
            await refreshDeletedState(engine)
            return
        }
        await transcriber.shutdown()
        await applyDeleteFallback(deleted: engine)
    }

    /// Change the Apple locale. Persists and re-checks assets.
    func setAppleLocale(_ id: String) async {
        guard appleLocales.contains(where: { $0.id == id }) else { return }
        appleLocale = id
        do {
            try await store.updateSettings { $0.appleSpeechLocale = id }
        } catch {
            logger.error("Failed to persist Apple locale: \(error)")
        }
        apple = await appleProvider.assetsInstalled(locale: id)
            ? .downloaded : .notDownloaded
    }

    /// Download Speaker ID models independently.
    func downloadSpeakerID() async {
        guard !isAnyDownloadInFlight else { return }
        speakerID = .downloading(fraction: nil)
        do {
            try await transcriber.ensureModelsDownloaded([.speakerID], status: nil)
            speakerID = .downloaded
        } catch is CancellationError {
            speakerID = .notDownloaded
        } catch {
            speakerID = .failed(message: error.localizedDescription)
        }
        await transcriber.shutdown()
    }

    /// Persist the target engine as the selection if no explicit choice was made.
    /// Does NOT set `sttEngineChosenInGeneration` — this is an app-made write.
    func persistTargetIfUnset() async {
        guard selection == nil else { return }
        await writeSelection(target)
    }

    /// Pin existing Whisper users to Whisper when the recommendation changes.
    /// Conditions: recommended is not .whisper, no explicit selection, onboarding
    /// done, and Whisper is downloaded. Idempotent: once a selection exists,
    /// this is a no-op. Does NOT set `sttEngineChosenInGeneration`.
    func pinExistingUserIfNeeded(onboardingComplete: Bool) async {
        guard recommended != .whisper else { return }
        guard selection == nil else { return }
        guard onboardingComplete else { return }
        guard isReady(.whisper) else { return }
        await writeSelection(.whisper)
    }

    /// Mark that the user has seen the current generation's model choices.
    /// Called when the model-choice sheet opens (any entry point) and when
    /// onboarding's model step completes. A new user who finishes onboarding
    /// has just seen the current models and should not see "New models available."
    func markModelGenerationSeen() async {
        guard sttEngineChosenInGeneration < SpeechEnginePolicy.currentModelGeneration else { return }
        sttEngineChosenInGeneration = SpeechEnginePolicy.currentModelGeneration
        let gen = SpeechEnginePolicy.currentModelGeneration
        do {
            try await store.updateSettings { settings in
                settings.sttEngineChosenInGeneration = gen
            }
        } catch {
            logger.error("Failed to persist sttEngineChosenInGeneration: \(error)")
        }
    }

    /// Mark the welcome alert as shown for the current generation. Called
    /// when the alert is presented (regardless of which button is tapped).
    func markWelcomeAlertShown() async {
        guard sttGenerationWelcomeShown < SpeechEnginePolicy.currentModelGeneration else { return }
        sttGenerationWelcomeShown = SpeechEnginePolicy.currentModelGeneration
        let gen = SpeechEnginePolicy.currentModelGeneration
        do {
            try await store.updateSettings { settings in
                settings.sttGenerationWelcomeShown = gen
            }
        } catch {
            logger.error("Failed to persist sttGenerationWelcomeShown: \(error)")
        }
    }

    /// Called when the user taps the sidebar upgrade prompt. Sets the
    /// generation to current immediately (seeing the choices is a choice).
    /// The UI opens Settings/sheet after calling this.
    func handleUpgradePromptTapped() async {
        sttEngineChosenInGeneration = SpeechEnginePolicy.currentModelGeneration
        let gen = SpeechEnginePolicy.currentModelGeneration
        do {
            try await store.updateSettings { settings in
                settings.sttEngineChosenInGeneration = gen
            }
        } catch {
            logger.error("Failed to persist sttEngineChosenInGeneration: \(error)")
        }
    }

    /// Downloads Whisper models. Extracted from `download(_:)` for lint;
    /// `download(_:)` has already marked it in flight.
    internal func downloadWhisperModels() async {
        do {
            try await transcriber.ensureModelsDownloaded([.whisper], status: nil)
            whisper = .downloaded
        } catch is CancellationError {
            whisper = .notDownloaded
        } catch {
            whisper = .failed(message: error.localizedDescription)
        }
        await transcriber.shutdown()
    }

    /// Installs Apple assets. Extracted from `download(_:)` for lint;
    /// `download(_:)` has already marked it in flight.
    private func downloadAppleAssets() async {
        do {
            try await appleProvider.installAssets(
                locale: appleLocale
            ) { [weak self] fraction in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if case .downloading = apple {
                        apple = .downloading(fraction: fraction)
                    }
                }
            }
            apple = .downloaded
        } catch is CancellationError {
            apple = .notDownloaded
        } catch {
            apple = .failed(message: error.localizedDescription)
        }
    }

    /// Downloads a Fluid engine model (Cohere or Parakeet). Transitions
    /// through `.downloading(fraction:)` → `.preparing` (warm-up) → `.downloaded`.
    /// `download(_:)` has already marked it in flight via `markInFlight`.
    internal func downloadFluidModel(engine: SpeechEngine) async {
        let component: ModelComponent = engine == .cohere ? .cohere : .parakeet
        do {
            try await transcriber.ensureModelsDownloaded(
                [component],
                status: { [weak self] message in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if message == preparingModelStatus {
                            setFluidState(engine, .preparing)
                        }
                    }
                },
                progress: { [weak self] fraction in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if case .downloading = downloadState(for: engine) {
                            setFluidState(engine, .downloading(fraction: fraction))
                        }
                    }
                }
            )
            setFluidState(engine, .downloaded)
        } catch is CancellationError {
            setFluidState(engine, .notDownloaded)
        } catch {
            setFluidState(engine, .failed(message: error.localizedDescription))
        }
        await transcriber.shutdown()
    }
}

// MARK: - Private helpers (extracted for body-length)

private extension SpeechEngineManager {
    /// Marks the engine's download state as in-flight before the first
    /// `await` in `download(_:)`, so a concurrent call is refused.
    func markInFlight(_ engine: SpeechEngine) {
        switch engine {
        case .whisper: whisper = .downloading(fraction: nil)
        case .apple: apple = .downloading(fraction: nil)
        case .cohere: cohere = .downloading(fraction: nil)
        case .parakeet: parakeet = .downloading(fraction: nil)
        }
    }

    func canStartDownload(_ engine: SpeechEngine) -> Bool {
        guard !isAnyDownloadInFlight else { return false }
        switch engine {
        case .whisper: return hasEnoughDisk(for: .whisper)
        case .apple:
            if case .available = appleAvailability { return true }
            return false
        case .cohere: return hasEnoughDisk(for: .cohere)
        case .parakeet: return hasEnoughDisk(for: .parakeet)
        }
    }

    /// Returns the download state for a given engine.
    func downloadState(for engine: SpeechEngine) -> EngineDownloadState {
        switch engine {
        case .whisper: whisper
        case .apple: apple
        case .cohere: cohere
        case .parakeet: parakeet
        }
    }

    /// Sets the download state for a Fluid engine.
    func setFluidState(_ engine: SpeechEngine, _ state: EngineDownloadState) {
        switch engine {
        case .cohere: cohere = state
        case .parakeet: parakeet = state
        default: break
        }
    }

    /// Re-reads presence after a failed delete so the UI stays consistent.
    func refreshDeletedState(_ engine: SpeechEngine) async {
        switch engine {
        case .whisper:
            whisper = await transcriber.modelsPresent([.whisper])
                ? .downloaded : .notDownloaded
        case .cohere:
            cohere = await transcriber.modelsPresent([.cohere])
                ? .downloaded : .notDownloaded
        case .parakeet:
            parakeet = await transcriber.modelsPresent([.parakeet])
                ? .downloaded : .notDownloaded
        case .apple:
            break
        }
    }

    /// After a successful delete, switch the target if the deleted engine
    /// was the target.
    func applyDeleteFallback(deleted: SpeechEngine) async {
        guard target == deleted else { return }
        let fallback = SpeechEnginePolicy.fallbackAfterDelete(
            deleted: deleted,
            recommended: recommended,
            isReady: { self.isReady($0) }
        )
        if let fallback {
            await writeSelection(fallback)
        }
    }
}
