import Foundation
import os.log
import SpeakerKit
import WhisperKit

/// In-process implementation of `TranscriptionEngine`.
///
/// Refactored from `ArgMaxProcessor` in the experiment. Runs WhisperKit (STT)
/// and SpeakerKit (diarization) in the calling process. Used by the CLI harness
/// and as the fallback when no XPC host is present.
public actor InProcessTranscriptionEngine: TranscriptionEngine {
    private static let log = Logger(
        subsystem: "net.scosman.biscotti",
        category: "TranscriberEngine"
    )

    private let method: TranscriptionMethod
    private let defaultSettings: ResolvedMethodSettings
    private let statusMachine: ModelStatusMachine
    private let diskSpaceChecker: DiskSpaceChecking
    private let modelCache: ModelCache
    private var whisperKit: WhisperKit?
    private var speakerKit: SpeakerKit?

    /// Components whose files a download replaced since they were loaded.
    /// The next load unloads the old instance and loads again. Never unloaded
    /// at download time: a job may be using the instance (``processAudio``
    /// does not hold ``modelWork`` while it transcribes or diarizes).
    ///
    /// The reload assumes jobs on one engine run one at a time, as every
    /// caller does (`TranscriptionService` runs one job at a time; the XPC
    /// worker gives each connection its own engine), so no other job is
    /// using the instance the next load replaces. Overlapping jobs are
    /// unsupported anyway: they share the status machine, and on low-RAM
    /// Macs sequential loading unloads models between a job's stages.
    private var staleComponents: Set<ModelComponent> = []

    /// Serializes this engine's model downloads, repairs, loads and deletes.
    /// The actor is re-entered at every `await`, so without this two
    /// overlapping calls could interleave. This is per engine instance (the
    /// XPC worker runs one engine per connection); engines and processes
    /// coordinate through ``ModelCache``'s per-component file lock.
    ///
    /// Waiting for it is not cancellable: a call cancelled while queued
    /// still waits for the call ahead (e.g. a multi-GB Whisper download) to
    /// finish, then throws `CancellationError` before doing any work.
    private let modelWork = AsyncSerialLock()

    /// Calls waiting for ``modelWork``, so tests can tell when a call has queued.
    var queuedModelWorkCount: Int {
        modelWork.waiterCount
    }

    /// Estimated bytes required for the Whisper model download.
    private var estimatedWhisperDownloadBytes: Int64 {
        if defaultSettings.sttModel.contains("1307MB") {
            1_400_000_000 // ~1.3 GB + headroom
        } else if defaultSettings.sttModel.contains("1049MB") {
            1_150_000_000
        } else if defaultSettings.sttModel.contains("954MB") {
            1_050_000_000
        } else if defaultSettings.sttModel.contains("626MB") {
            750_000_000
        } else {
            3_300_000_000 // full-precision ~3.1 GB + headroom
        }
    }

    /// Estimated bytes for SpeakerKit download.
    private static let estimatedSpeakerIDDownloadBytes: Int64 = 50_000_000

    public init(
        method: TranscriptionMethod = .current
    ) {
        self.init(method: method, diskSpaceChecker: SystemDiskSpaceChecker())
    }

    /// Internal init for testing with an injected disk-space checker, model
    /// cache (file listing + SDK download seams) and starting status (e.g.
    /// `.ready`, as if models were loaded).
    init(
        method: TranscriptionMethod = .current,
        diskSpaceChecker: DiskSpaceChecking,
        modelCache: ModelCache = .live(),
        initialStatus: ModelStatus = .needsDownload
    ) {
        self.method = method
        defaultSettings = MethodResolver.resolve(method)
        statusMachine = ModelStatusMachine(initial: initialStatus)
        self.diskSpaceChecker = diskSpaceChecker
        self.modelCache = modelCache
    }

    // MARK: - TranscriptionEngine

    public func ensureModelsDownloaded(
        components: Set<ModelComponent>,
        status: @escaping @Sendable (String) -> Void,
        progress: (@Sendable (Double) -> Void)?
    ) async throws {
        await modelWork.acquire()
        defer { modelWork.release() }
        // Waiting for modelWork does not observe cancellation; stop here
        // rather than check disk, take the file lock and hit the network.
        try Task.checkCancellation()
        Self.log.debug("ensureModelsDownloaded: begin, components=\(components.map(\.rawValue))")
        try await checkDiskSpace(components: components)

        // Announced only when a component really downloads (see
        // ``ModelCache/ensureDownloaded(_:onDownload:)``): the update check on
        // complete models, run before every job, stays silent and leaves the
        // status alone. No numeric progress: the SDK's only progress signal is
        // file-count weighted (one ~3 GB file counts the same as a tiny
        // config), which is misleading, so we report a status message per
        // component instead.
        let statusBefore = await statusMachine.current
        let downloadStarted = FirstReportRelay<ModelComponent> { [statusMachine] component in
            await statusMachine.transition(to: .downloading(progress: 0.0))
            status(Self.downloadMessage(for: component))
        }
        for component in [ModelComponent.whisper, .speakerID] where components.contains(component) {
            try await ensureComponentDownloaded(component, downloadStarted: downloadStarted, statusBefore: statusBefore)
        }
        await downloadStarted.finish()
        await statusMachine.endDownload(returningTo: statusBefore)
        if components.contains(.cohere) {
            try await downloadFluidIfNeeded(
                model: FluidModelCatalog.cohereNano, status: status, progress: progress
            )
        }
        if components.contains(.parakeet) {
            try await downloadFluidIfNeeded(
                model: FluidModelCatalog.parakeetUltra, status: status, progress: progress
            )
        }
        Self.log.debug("ensureModelsDownloaded: complete")
    }

    // swiftlint:disable:next function_body_length
    public func processAudio(
        micPath: String?,
        systemPath: String?,
        customVocabulary: [String],
        config: TranscriptionConfig
    ) async throws -> TranscriptResult {
        Self.log.debug("processAudio: begin, engine=\(config.engine.rawValue)")
        let startTime = CFAbsoluteTimeGetCurrent()
        let settings = MethodResolver.resolve(config.method)

        let mergeResult = try loadAndMergeAudio(micPath: micPath, systemPath: systemPath)

        await statusMachine.transition(to: .running)

        let sttResults: [TranscriptionResult]
        var fluidLanguage: String?
        var vocabularyAppliedFlag: Bool?
        switch settings.engine {
        case .whisper:
            sttResults = try await runWhisperSTT(
                audioArray: mergeResult.samples,
                customVocabulary: customVocabulary,
                settings: settings
            )
            if settings.sequentialLoading { await unloadWhisperKit() }
        case .apple:
            guard let locale = config.locale else {
                throw TranscriptionError.engineUnavailable("No locale specified for Apple Speech")
            }
            sttResults = try await runAppleSTT(
                samples: mergeResult.samples,
                duration: mergeResult.duration,
                locale: locale,
                status: { _ in } // status messages go through the XPC status channel
            )
        case .cohere, .parakeet:
            let fluidResult = try await runFluidSTT(
                samples: mergeResult.samples,
                config: config,
                customVocabulary: config.engine == .parakeet ? customVocabulary : [],
                status: { _ in }
            )
            sttResults = fluidResult.results
            fluidLanguage = fluidResult.language
            vocabularyAppliedFlag = fluidResult.vocabularyApplied
        }

        let diarization = try await runDiarization(audioArray: mergeResult.samples)
        if settings.sequentialLoading { await unloadSpeakerKit() }

        let language = resolveLanguage(
            engine: settings.engine, results: sttResults,
            locale: config.locale, fluidLanguage: fluidLanguage
        )
        let result = assembleResult(
            sttResults: sttResults, diarization: diarization,
            audioDuration: mergeResult.duration, startTime: startTime,
            methodId: config.method.id, language: language,
            settings: settings,
            vocabularyApplied: vocabularyAppliedFlag
        )
        await statusMachine.transition(to: .ready)
        Self.log.debug("processAudio: complete")
        return result
    }

    public func unloadModels() async {
        Self.log.debug("unloadModels: begin")
        await unloadWhisperKit()
        await unloadSpeakerKit()
        await statusMachine.transition(to: .needsDownload)
        Self.log.debug("unloadModels: complete")
    }

    public func modelsPresent(components: Set<ModelComponent>) async -> Bool {
        Self.log.debug("modelsPresent: checking components=\(components.map(\.rawValue))")
        return components.allSatisfy { component in
            switch component {
            case .whisper, .speakerID:
                modelCache.isPresent(.forComponent(component, settings: defaultSettings))
            case .cohere:
                FluidModelStore.isPresent(FluidModelCatalog.cohereNano)
            case .parakeet:
                FluidModelStore.isPresent(FluidModelCatalog.parakeetUltra)
            }
        }
    }

    public func deleteModels(_ components: Set<ModelComponent>) async throws {
        await modelWork.acquire()
        defer { modelWork.release() }
        // As in ensureModelsDownloaded: a call cancelled while queued deletes nothing.
        try Task.checkCancellation()
        Self.log.debug("deleteModels: \(components.map(\.rawValue))")
        await unloadModels()
        for component in components.sorted(by: { $0.rawValue < $1.rawValue }) {
            switch component {
            case .whisper, .speakerID:
                try await modelCache.delete(source(for: component))
            case .cohere:
                try FluidModelStore.delete(FluidModelCatalog.cohereNano)
            case .parakeet:
                try FluidModelStore.delete(FluidModelCatalog.parakeetUltra)
            }
        }
    }

    public func status() async -> ModelStatus {
        await statusMachine.current
    }
}

// MARK: - Read-only disk checks

extension InProcessTranscriptionEngine {
    /// Whether `component` is on disk in the shared model cache, without
    /// loading, downloading or touching the network (see ``ModelCache/isPresent(_:)``).
    static func componentPresent(
        _ component: ModelComponent,
        settings: ResolvedMethodSettings
    ) -> Bool {
        switch component {
        case .whisper, .speakerID:
            ModelCache.live().isPresent(.forComponent(component, settings: settings))
        case .cohere:
            FluidModelStore.isPresent(FluidModelCatalog.cohereNano)
        case .parakeet:
            FluidModelStore.isPresent(FluidModelCatalog.parakeetUltra)
        }
    }

    /// The model source for `component` under this engine's method.
    func source(for component: ModelComponent) -> ModelSource {
        .forComponent(component, settings: defaultSettings)
    }
}

// MARK: - Processing helpers

private extension InProcessTranscriptionEngine {
    func loadAndMergeAudio(
        micPath: String?, systemPath: String?
    ) throws -> AudioLoading.MergeResult {
        try AudioLoading.loadAndMerge(micPath: micPath, systemPath: systemPath)
    }

    func runWhisperSTT(
        audioArray: [Float],
        customVocabulary: [String],
        settings: ResolvedMethodSettings
    ) async throws -> [TranscriptionResult] {
        do {
            try await ensureWhisperKitLoaded()

            var decodingOptions = DecodingOptions(
                detectLanguage: settings.detectLanguage,
                wordTimestamps: settings.enableWordTimestamps
            )

            if let promptText = VocabularyFormatter.formatPrompt(from: customVocabulary) {
                if let tokenizer = whisperKit?.tokenizer {
                    decodingOptions.promptTokens = tokenizer.encode(text: promptText)
                }
            }

            guard let whisper = whisperKit else {
                throw TranscriptionError.modelLoadFailed("WhisperKit is nil after loading")
            }
            return try await whisper.transcribe(
                audioArray: audioArray,
                decodeOptions: decodingOptions
            )
        } catch let error as TranscriptionError {
            await statusMachine.transition(to: .error(error))
            throw error
        } catch {
            let wrappedError = TranscriptionError.transcriptionFailed(error.localizedDescription)
            await statusMachine.transition(to: .error(wrappedError))
            throw wrappedError
        }
    }

    func runAppleSTT(
        samples: [Float],
        duration: TimeInterval,
        locale: String,
        status: @escaping @Sendable (String) -> Void
    ) async throws -> [TranscriptionResult] {
        do {
            #if canImport(Speech)
                if #available(macOS 26, *) {
                    return try await AppleSpeechSTT.transcribe(
                        samples: samples,
                        duration: duration,
                        locale: locale,
                        status: status
                    )
                }
            #endif
            throw TranscriptionError.engineUnavailable(
                "Apple Speech requires macOS 26 or later"
            )
        } catch let error as TranscriptionError {
            await statusMachine.transition(to: .error(error))
            throw error
        } catch {
            let wrappedError = TranscriptionError.transcriptionFailed(error.localizedDescription)
            await statusMachine.transition(to: .error(wrappedError))
            throw wrappedError
        }
    }

    func runDiarization(audioArray: [Float]) async throws -> DiarizationResult {
        do {
            try await ensureSpeakerKitLoaded()

            guard let speaker = speakerKit else {
                throw TranscriptionError.modelLoadFailed("SpeakerKit is nil after loading")
            }
            return try await speaker.diarize(
                audioArray: audioArray,
                options: DiarizationSettings.options
            )
        } catch let error as TranscriptionError {
            await statusMachine.transition(to: .error(error))
            throw error
        } catch {
            let wrappedError = TranscriptionError.diarizationFailed(error.localizedDescription)
            await statusMachine.transition(to: .error(wrappedError))
            throw wrappedError
        }
    }

    // swiftlint:disable:next function_parameter_count
    func assembleResult(
        sttResults: [TranscriptionResult],
        diarization: DiarizationResult,
        audioDuration: TimeInterval,
        startTime: CFAbsoluteTime,
        methodId: String,
        language: String,
        settings: ResolvedMethodSettings,
        vocabularyApplied: Bool? = nil
    ) -> TranscriptResult {
        let strategy: SpeakerInfoStrategy = switch settings.diarizationStrategy {
        case .subsegment: .subsegment
        case .segment: .segment
        }

        let speakerSegmentGroups = diarization.addSpeakerInfo(
            to: sttResults,
            strategy: strategy
        )

        let segments = SegmentBuilder.buildSegments(from: speakerSegmentGroups)
        let elapsed = CFAbsoluteTimeGetCurrent() - startTime
        let spans = SpeakerDurations.spans(from: diarization)

        let rawResult = TranscriptResult(
            transcriptionMethodId: methodId,
            language: language,
            speakerCount: diarization.speakerCount,
            segments: segments,
            embeddingSets: EmbeddingSetBuilder.build(from: diarization),
            speakerSpeechDurations: SpeakerDurations.compute(spans),
            processingDuration: elapsed,
            vocabularyApplied: vocabularyApplied
        )

        return TranscriptSanitizer.sanitize(rawResult, audioDuration: audioDuration)
    }

    /// Pick the detected language from the engine-specific source.
    func resolveLanguage(
        engine: SpeechEngine,
        results: [TranscriptionResult],
        locale: String?,
        fluidLanguage: String?
    ) -> String {
        switch engine {
        case .whisper: results.first?.language ?? "unknown"
        case .apple: locale ?? "unknown"
        case .cohere, .parakeet: fluidLanguage ?? "unknown"
        }
    }
}

// MARK: - Model lifecycle helpers

private extension InProcessTranscriptionEngine {
    /// Loads WhisperKit if needed, read-only: from the files in the cache,
    /// with no download, network or cache writes (see
    /// ``WhisperKitConfigFactory/forLoading(model:repo:modelFolder:downloadBase:)``).
    /// Downloading and repair only happen in
    /// ``ensureModelsDownloaded(components:status:)``, which callers run
    /// first. Serialized with this engine's downloads.
    func ensureWhisperKitLoaded() async throws {
        await modelWork.acquire()
        defer { modelWork.release() }
        if staleComponents.remove(.whisper) != nil {
            Self.log.info("WhisperKit: model files changed; reloading")
            await unloadWhisperKit()
        }
        if whisperKit == nil {
            Self.log.info("WhisperKit: loading model (first init)")
            await statusMachine.transition(to: .loading)
            do {
                whisperKit = try await WhisperKit(makeWhisperLoadConfig())
            } catch {
                let wrappedError = TranscriptionError.modelLoadFailed(
                    "WhisperKit: \(error.localizedDescription)"
                )
                await statusMachine.transition(to: .error(wrappedError))
                throw wrappedError
            }
            Self.log.info("WhisperKit: model loaded")
            await statusMachine.transition(to: .ready)
        } else {
            Self.log.debug("WhisperKit: reloading existing model")
            try await whisperKit?.loadModels()
        }
    }

    /// Loads SpeakerKit if needed, read-only; see ``ensureWhisperKitLoaded()``.
    /// The models load as the instance is created (not lazily in `diarize`),
    /// so the load runs with ``modelWork`` held.
    func ensureSpeakerKitLoaded() async throws {
        await modelWork.acquire()
        defer { modelWork.release() }
        if staleComponents.remove(.speakerID) != nil {
            Self.log.info("SpeakerKit: model files changed; reloading")
            await unloadSpeakerKit()
        }
        if speakerKit == nil {
            Self.log.info("SpeakerKit: loading model (first init)")
            do {
                speakerKit = try await SpeakerKit(makeSpeakerLoadConfig())
            } catch {
                let wrappedError = TranscriptionError.modelLoadFailed(
                    "SpeakerKit: \(error.localizedDescription)"
                )
                await statusMachine.transition(to: .error(wrappedError))
                throw wrappedError
            }
            Self.log.info("SpeakerKit: model loaded")
        } else {
            Self.log.debug("SpeakerKit: reloading existing model")
            try await speakerKit?.ensureModelsLoaded()
        }
    }

    func unloadWhisperKit() async {
        await whisperKit?.unloadModels()
        whisperKit = nil
    }

    func unloadSpeakerKit() async {
        await speakerKit?.unloadModels()
        speakerKit = nil
    }
}

// MARK: - Download helpers

private extension InProcessTranscriptionEngine {
    func checkDiskSpace(components: Set<ModelComponent>) async throws {
        var requiredBytes: Int64 = 0
        if components.contains(.whisper), !modelCache.isPresent(source(for: .whisper)) {
            requiredBytes += estimatedWhisperDownloadBytes
        }
        if components.contains(.speakerID), !modelCache.isPresent(source(for: .speakerID)) {
            requiredBytes += Self.estimatedSpeakerIDDownloadBytes
        }
        if components.contains(.cohere), !FluidModelStore.isPresent(FluidModelCatalog.cohereNano) {
            requiredBytes += FluidModelCatalog.cohereNano.estimatedDownloadBytes
        }
        if components.contains(.parakeet), !FluidModelStore.isPresent(FluidModelCatalog.parakeetUltra) {
            requiredBytes += FluidModelCatalog.parakeetUltra.estimatedDownloadBytes + FluidModelCatalog.parakeetUltra.boostingEstimatedBytes
        }
        guard requiredBytes > 0 else { return }

        do {
            try diskSpaceChecker.checkAvailableSpace(requiredBytes: requiredBytes)
        } catch let error as TranscriptionError {
            await statusMachine.transition(to: .error(error))
            throw error
        } catch {
            let wrappedError = TranscriptionError.insufficientDisk(
                requiredBytes: requiredBytes,
                availableBytes: 0
            )
            await statusMachine.transition(to: .error(wrappedError))
            throw wrappedError
        }
    }

    /// The status message for a download of `component`.
    static func downloadMessage(for component: ModelComponent) -> String {
        switch component {
        case .whisper: "Downloading speech-to-text model"
        case .speakerID: "Downloading speaker ID model"
        case .cohere: "Downloading Cohere speech-to-text model"
        case .parakeet: "Downloading Parakeet speech-to-text model"
        }
    }

    /// Brings `component` up to date through the model cache: downloads it if
    /// missing, repairs a partial download, and lets the SDK fetch updates
    /// (see ``ModelCache``). Always runs the SDK step, and reports
    /// `component` to `downloadStarted` only when it really downloads. Runs
    /// with ``modelWork`` held.
    ///
    /// Rethrows cancellation as `CancellationError`, with the status back to
    /// `statusBefore` (the status when the download call began: `ready` keeps
    /// models that are still loaded usable; an earlier error gives way to
    /// `needsDownload`, as cancelling is not a failure). Reports any other
    /// failure as a ``TranscriptionError`` (see ``ModelCache/DownloadFailure``).
    /// Finishes `downloadStarted` before setting either, so a late
    /// announcement cannot overwrite it.
    func ensureComponentDownloaded(
        _ component: ModelComponent,
        downloadStarted: FirstReportRelay<ModelComponent>,
        statusBefore: ModelStatus
    ) async throws {
        let modelSource = source(for: component)
        do {
            // Only a verified change marks the model stale. `.deferredToSDK`
            // has no listing to say what changed, and leaving a loaded model
            // in place is safe: WhisperKit re-reads its model files on every
            // load (`loadModels()`), and a loaded SpeakerKit keeps working from
            // memory until it is unloaded.
            let outcome = try await modelCache.ensureDownloaded(modelSource) {
                downloadStarted.report(component)
            }
            if outcome.replacedFiles {
                // Reload on next use; a running job keeps its instance.
                staleComponents.insert(component)
            }
        } catch {
            await downloadStarted.finish()
            let failure = ModelCache.DownloadFailure(error, source: modelSource)
            switch failure {
            case .cancelled:
                if case .error = statusBefore {
                    await statusMachine.forceSet(.needsDownload)
                } else {
                    await statusMachine.forceSet(statusBefore)
                }
            case let .failed(transcriptionError):
                await statusMachine.transition(to: .error(transcriptionError))
            }
            throw failure.error
        }
    }

    func downloadFluidIfNeeded(
        model: FluidModel,
        status: @escaping @Sendable (String) -> Void,
        progress: (@Sendable (Double) -> Void)?
    ) async throws {
        do {
            let didDownload = try await FluidModelStore.ensureDownloaded(
                model, status: status, progress: progress
            )
            if didDownload {
                // Warm up: load then unload so the Neural Engine compile is cached.
                status("Preparing speech-to-text model")
                do {
                    try await FluidSTT.warmUp(model)
                } catch {
                    // Warm-up failure is not a download failure. The job
                    // will surface a real load error with the normal copy.
                    Self.log.warning("Fluid warm-up failed (non-fatal): \(error.localizedDescription)")
                }
            }
        } catch {
            let wrappedError = TranscriptionError.downloadFailed(
                "Fluid model download failed: \(error.localizedDescription)"
            )
            await statusMachine.transition(to: .error(wrappedError))
            throw wrappedError
        }
    }

    /// Bundled output from a Fluid STT run.
    struct FluidSTTOutput {
        var results: [TranscriptionResult]
        var language: String
        var vocabularyApplied: Bool?
    }

    /// Run Fluid STT and return the bridge results, detected language, and vocabulary flag.
    func runFluidSTT(
        samples: [Float],
        config: TranscriptionConfig,
        customVocabulary: [String] = [],
        status: @escaping @Sendable (String) -> Void
    ) async throws -> FluidSTTOutput {
        guard let model = FluidModelCatalog.model(forMethodID: config.method.id) else {
            throw TranscriptionError.engineUnavailable(
                "Unknown Fluid method '\(config.method.id)'"
            )
        }
        do {
            let transcript = try await FluidSTT.transcribe(
                samples: samples, model: model,
                vocabulary: customVocabulary, status: status
            )
            let bridged = FluidResultBridge.results(
                from: transcript, parameters: .tuned
            )
            return FluidSTTOutput(
                results: bridged,
                language: transcript.language,
                vocabularyApplied: transcript.vocabularyApplied
            )
        } catch let error as TranscriptionError {
            await statusMachine.transition(to: .error(error))
            throw error
        } catch {
            let wrappedError = TranscriptionError.transcriptionFailed(
                "Fluid transcription failed: \(error.localizedDescription)"
            )
            await statusMachine.transition(to: .error(wrappedError))
            throw wrappedError
        }
    }

    /// The read-only WhisperKit load configuration for this engine's model.
    func makeWhisperLoadConfig() -> WhisperKitConfig {
        WhisperKitConfigFactory.forLoading(
            model: defaultSettings.sttModel,
            repo: defaultSettings.sttModelRepo,
            modelFolder: modelCache.componentDirectory(source(for: .whisper)),
            downloadBase: modelCache.downloadBase
        )
    }

    /// The read-only SpeakerKit load configuration.
    func makeSpeakerLoadConfig() -> PyannoteConfig {
        SpeakerKitConfigFactory.forLoading(
            modelFolder: modelCache.componentDirectory(source(for: .speakerID)),
            downloadBase: modelCache.downloadBase
        )
    }
}
