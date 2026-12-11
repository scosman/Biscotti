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
    private var whisperKit: WhisperKit?
    private var speakerKit: SpeakerKit?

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
        self.method = method
        defaultSettings = MethodResolver.resolve(method)
        statusMachine = ModelStatusMachine(initial: .needsDownload)
        diskSpaceChecker = SystemDiskSpaceChecker()
    }

    /// Internal init for testing with an injected disk-space checker.
    init(
        method: TranscriptionMethod = .current,
        diskSpaceChecker: DiskSpaceChecking
    ) {
        self.method = method
        defaultSettings = MethodResolver.resolve(method)
        statusMachine = ModelStatusMachine(initial: .needsDownload)
        self.diskSpaceChecker = diskSpaceChecker
    }

    // MARK: - TranscriptionEngine

    public func ensureModelsDownloaded(
        components: Set<ModelComponent>,
        status: @escaping @Sendable (String) -> Void,
        progress: (@Sendable (Double) -> Void)?
    ) async throws {
        Self.log.debug("ensureModelsDownloaded: begin, components=\(components.map(\.rawValue))")
        try await checkDiskSpace(components: components)
        await statusMachine.transition(to: .downloading(progress: 0.0))

        if components.contains(.whisper) {
            try await downloadWhisperKitIfNeeded(status: status)
        }
        if components.contains(.speakerID) {
            try await downloadSpeakerKitIfNeeded(status: status)
        }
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
        for component in components
            where !Self.componentPresent(component, settings: defaultSettings)
        {
            return false
        }
        return true
    }

    public func deleteModels(_ components: Set<ModelComponent>) async throws {
        Self.log.debug("deleteModels: \(components.map(\.rawValue))")
        await unloadModels()
        for component in components {
            switch component {
            case .whisper:
                try ModelStorage.removeDirectory(
                    ModelStorage.whisperModelDirectory(
                        repo: defaultSettings.sttModelRepo,
                        model: defaultSettings.sttModel
                    )
                )
            case .speakerID:
                try ModelStorage.removeDirectory(ModelStorage.speakerIDDirectory)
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
    /// Check if a specific model component is present on disk.
    static func componentPresent(
        _ component: ModelComponent,
        settings: ResolvedMethodSettings
    ) -> Bool {
        switch component {
        case .whisper:
            whisperKitModelsPresent(
                repo: settings.sttModelRepo,
                model: settings.sttModel
            )
        case .speakerID:
            speakerKitModelsPresent()
        case .cohere:
            FluidModelStore.isPresent(FluidModelCatalog.cohereNano)
        case .parakeet:
            FluidModelStore.isPresent(FluidModelCatalog.parakeetUltra)
        }
    }

    /// Check if WhisperKit model files are present on disk at the expected
    /// download location. Does NOT load, compile, or download anything.
    ///
    /// The Hub client writes models to:
    ///   `downloadBase/models/<repo>/<model>/`
    /// We check for at least one `.mlmodelc` directory inside that folder.
    static func whisperKitModelsPresent(
        repo: String,
        model: String
    ) -> Bool {
        let modelDir = ModelStorage.whisperModelDirectory(repo: repo, model: model)
        return directoryContainsMLModel(modelDir)
    }

    /// Check if SpeakerKit (Pyannote) model files are present on disk.
    ///
    /// SpeakerKit downloads to:
    ///   `downloadBase/models/argmaxinc/speakerkit-coreml/`
    /// We check for at least one `.mlmodelc` directory inside that folder
    /// (or its subdirectories, since SpeakerKit nests models).
    static func speakerKitModelsPresent() -> Bool {
        directoryContainsMLModel(ModelStorage.speakerIDDirectory)
    }

    /// Returns `true` if `directory` (or any immediate subdirectory) contains
    /// at least one `.mlmodelc` bundle.
    private static func directoryContainsMLModel(_ directory: URL) -> Bool {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: directory.path) else { return false }
        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return false }
        for case let url as URL in enumerator where url.pathExtension == "mlmodelc" {
            return true
        }
        return false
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
    func ensureWhisperKitLoaded() async throws {
        if whisperKit == nil {
            Self.log.info("WhisperKit: loading model (first init)")
            await statusMachine.transition(to: .loading)
            do {
                whisperKit = try await WhisperKit(
                    makeWhisperConfig(load: true, download: true)
                )
            } catch {
                let wrappedError = TranscriptionError.modelLoadFailed(
                    "WhisperKit init failed: \(error.localizedDescription)"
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

    func ensureSpeakerKitLoaded() async throws {
        if speakerKit == nil {
            Self.log.info("SpeakerKit: loading model (first init)")
            do {
                speakerKit = try await SpeakerKit(
                    makeSpeakerConfig(download: true, load: false)
                )
            } catch {
                let wrappedError = TranscriptionError.modelLoadFailed(
                    "SpeakerKit init failed: \(error.localizedDescription)"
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
        if components.contains(.whisper),
           !Self.whisperKitModelsPresent(
               repo: defaultSettings.sttModelRepo,
               model: defaultSettings.sttModel
           )
        {
            requiredBytes += estimatedWhisperDownloadBytes
        }
        if components.contains(.speakerID), !Self.speakerKitModelsPresent() {
            requiredBytes += Self.estimatedSpeakerIDDownloadBytes
        }
        if components.contains(.cohere), !FluidModelStore.isPresent(FluidModelCatalog.cohereNano) {
            requiredBytes += FluidModelCatalog.cohereNano.estimatedDownloadBytes
        }
        if components.contains(.parakeet), !FluidModelStore.isPresent(FluidModelCatalog.parakeetUltra) {
            requiredBytes += FluidModelCatalog.parakeetUltra.estimatedDownloadBytes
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

    func downloadWhisperKitIfNeeded(status: @escaping @Sendable (String) -> Void) async throws {
        guard whisperKit == nil else { return }
        status("Downloading speech-to-text model")
        do {
            whisperKit = try await WhisperKit(makeWhisperConfig(load: false, download: true))
        } catch {
            let wrappedError = TranscriptionError.downloadFailed(
                "WhisperKit download failed: \(error.localizedDescription)"
            )
            await statusMachine.transition(to: .error(wrappedError))
            throw wrappedError
        }
    }

    func downloadSpeakerKitIfNeeded(status: @escaping @Sendable (String) -> Void) async throws {
        guard speakerKit == nil else { return }
        status("Downloading speaker ID model")
        do {
            speakerKit = try await SpeakerKit(makeSpeakerConfig(download: true, load: false))
        } catch {
            let wrappedError = TranscriptionError.downloadFailed(
                "SpeakerKit download failed: \(error.localizedDescription)"
            )
            await statusMachine.transition(to: .error(wrappedError))
            throw wrappedError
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

    /// Build a WhisperKit configuration anchored at the shared cache location.
    func makeWhisperConfig(load: Bool, download: Bool) -> WhisperKitConfig {
        WhisperKitConfig(
            model: defaultSettings.sttModel,
            downloadBase: ModelStorage.downloadBase,
            modelRepo: defaultSettings.sttModelRepo,
            verbose: false,
            load: load,
            download: download
        )
    }

    /// Build a SpeakerKit (Pyannote) configuration anchored at the shared cache.
    func makeSpeakerConfig(download: Bool, load: Bool) -> PyannoteConfig {
        SpeakerKitConfigFactory.make(download: download, load: load)
    }
}
