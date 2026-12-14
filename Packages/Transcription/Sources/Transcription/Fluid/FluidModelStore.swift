import FluidAudio
import Foundation
import os.log

/// Manages Fluid model files on disk: download, presence check, and deletion.
///
/// Models live under `ModelStorage.modelsDirectory/FluidInference/<folderName>/`,
/// beside the WhisperKit and SpeakerKit model directories. A `.biscotti-revision`
/// marker file inside the directory pins the model to a specific Hugging Face commit;
/// a revision bump triggers a re-download.
@_spi(STTLab)
public enum FluidModelStore {
    private static let log = Logger(
        subsystem: "net.scosman.biscotti",
        category: "FluidModelStore"
    )

    /// Name of the revision marker file written after a successful download.
    private static let revisionFileName = ".biscotti-revision"

    /// Guards one-time setup of `ModelRegistry.revisionOverrides`.
    private static let registryConfigured: Bool = {
        ModelRegistry.revisionOverrides = FluidModelCatalog.revisionOverrides
        return true
    }()

    // MARK: - Paths

    /// On-disk directory for a specific Fluid model.
    ///
    /// Layout: `<modelsDirectory>/FluidInference/<folderName>/`
    public static func directory(for model: FluidModel) -> URL {
        ModelStorage.modelsDirectory
            .appendingPathComponent("FluidInference", isDirectory: true)
            .appendingPathComponent(model.folderName, isDirectory: true)
    }

    /// On-disk directory for the vocabulary boosting (CTC) model, if the model supports it.
    public static func boostingDirectory(for model: FluidModel) -> URL? {
        guard let folder = model.boostingFolder else { return nil }
        return ModelStorage.modelsDirectory
            .appendingPathComponent("FluidInference", isDirectory: true)
            .appendingPathComponent(folder, isDirectory: true)
    }

    // MARK: - Presence

    /// Whether the model's files are on disk and the revision matches the catalog pin.
    ///
    /// Uses FluidAudio's own `AsrModels.modelsExist` for Parakeet TDT models
    /// (checks vocabulary + all four `.mlmodelc` bundles), combined with the
    /// revision marker so a pin bump triggers a re-download.
    public static func isPresent(_ model: FluidModel) -> Bool {
        let dir = directory(for: model)
        guard FileManager.default.fileExists(atPath: dir.path) else { return false }

        // Check revision marker
        let revisionFile = dir.appendingPathComponent(revisionFileName)
        guard let storedRevision = try? String(contentsOf: revisionFile, encoding: .utf8),
              storedRevision.trimmingCharacters(in: .whitespacesAndNewlines) == model.revision
        else { return false }

        // Family-specific model check (primary files only; the CTC boosting
        // model is checked separately via boostingModelPresent and fetched
        // lazily at transcription time for existing installs).
        switch model.family {
        case .parakeetTDT:
            guard let version = model.asrVersion,
                  let precision = model.encoderPrecision
            else { return false }
            return AsrModels.modelsExist(
                at: dir,
                version: version,
                encoderPrecision: precision
            )
        case .cohere:
            return cohereModelsExist(at: dir)
        }
    }

    // MARK: - Download

    /// Downloads the model if not already present. Returns `true` when a fresh
    /// download occurred, `false` when the model was already on disk.
    ///
    /// **Progress contract:** each `ensureDownloaded` call owns one progress
    /// pipeline (mapper → throttle → downstream). Do not share a single
    /// `progress` callback across concurrent calls — the mapper state is
    /// scoped to this invocation.
    ///
    /// - Parameters:
    ///   - model: The catalog entry to download.
    ///   - status: Callback for user-facing status messages.
    ///   - progress: Optional callback receiving the overall mapped download
    ///     fraction in [0, 1]. `nil` disables progress reporting.
    @discardableResult
    public static func ensureDownloaded(
        _ model: FluidModel,
        status: @escaping @Sendable (String) -> Void,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> Bool {
        _ = registryConfigured // ensure revision overrides before presence check
        if isPresent(model) { return false }

        let dir = directory(for: model)
        log.info("Downloading Fluid model \(model.id) to \(dir.path)")
        status("Downloading speech-to-text model")

        // Map primary download progress to [0, primaryWeight].
        let primaryWeight = Self.primaryProgressWeight(for: model)
        let scaledProgress: (@Sendable (Double) -> Void)? = progress.map { callback in
            { @Sendable (fraction: Double) in callback(primaryWeight * fraction) }
        }
        try await downloadPrimaryModel(model, to: dir, progress: scaledProgress)

        // Write revision marker
        try writeRevisionMarker(model)

        // Download the CTC boosting model for vocabulary boosting if supported.
        // If this fails, a retry will see isPresent == true (primary is complete)
        // and skip the whole download. The CTC model self-heals lazily at the
        // next transcription job via loadBoostingModels/ensureBoostingModel.
        if model.supportsVocabularyBoosting {
            // CTC progress mapped to the tail of the overall bar.
            let ctcProgress: (@Sendable (Double) -> Void)? = progress.map { callback in
                { @Sendable (fraction: Double) in callback(primaryWeight + (1 - primaryWeight) * fraction) }
            }
            try await ensureBoostingModel(model, progress: ctcProgress)
        }
        return true
    }

    /// Download the primary ASR model files for the given catalog entry.
    private static func downloadPrimaryModel(
        _ model: FluidModel,
        to dir: URL,
        progress: (@Sendable (Double) -> Void)?
    ) async throws {
        switch model.family {
        case .parakeetTDT:
            guard let version = model.asrVersion,
                  let precision = model.encoderPrecision
            else {
                throw TranscriptionError.downloadFailed(
                    "Invalid Parakeet TDT model configuration for \(model.id)"
                )
            }
            do {
                let handler = Self.makeParakeetProgressHandler(
                    progress, hasFusedEncoder: version.hasFusedEncoder
                )
                // FluidAudio's download replaces the last path component with
                // `folderName`; passing the final folder makes that a no-op.
                _ = try await AsrModels.download(
                    to: dir,
                    version: version,
                    encoderPrecision: precision,
                    progressHandler: handler
                )
            } catch {
                throw TranscriptionError.downloadFailed(
                    "FluidAudio download failed for \(model.id): \(error.localizedDescription)"
                )
            }

        case .cohere:
            do {
                let handler = Self.makeCohereProgressHandler(progress)
                // ModelHub.download appends Repo.folderName ("cohere-transcribe-2.0-nano/q8")
                // to the given directory, so pass the FluidInference/ parent.
                let fluidInferenceDir = ModelStorage.modelsDirectory
                    .appendingPathComponent("FluidInference", isDirectory: true)
                try await ModelHub.download(
                    .cohereTranscribe2NanoCoreml,
                    to: fluidInferenceDir,
                    progressHandler: handler
                )
            } catch {
                throw TranscriptionError.downloadFailed(
                    "FluidAudio download failed for \(model.id): \(error.localizedDescription)"
                )
            }
        }
    }

    // MARK: - Progress-handler factories

    /// Builds a progress handler for Parakeet's multi-component download.
    ///
    /// `AsrModels.download` calls `ModelHub.loadModels` once per model
    /// component (4 for non-fused, 3 for fused). The *first* call's
    /// `download()` fetches ALL missing files (because `effectiveModels`
    /// is the full required set); subsequent calls hit the cache and
    /// only compile. `ParakeetProgressMapper` weights accordingly:
    /// most of the bar tracks the network download (call 1's raw 0→0.5),
    /// and the compile/cache steps share the tail. The throttle then
    /// deduplicates for XPC transport.
    ///
    /// - Parameter hasFusedEncoder: `true` for versions that fuse
    ///   preprocessor + encoder (3 `loadModels` calls); `false` for separate
    ///   preprocessor + encoder + decoder + joint (4 calls). Coupled to
    ///   `AsrModels.download`'s internal spec list at FluidAudio rev e2097ea;
    ///   update `specCount` if FluidAudio changes the loop.
    static func makeParakeetProgressHandler(
        _ downstream: (@Sendable (Double) -> Void)?,
        hasFusedEncoder: Bool
    ) -> ProgressHandler? {
        downstream.map { callback in
            let specCount = hasFusedEncoder ? 3 : 4
            let throttle = DownloadProgressThrottle(downstream: callback)
            let mapper = ParakeetProgressMapper(
                totalCalls: specCount, downstream: throttle.report
            )
            return { (progress: DownloadProgress) in
                mapper.report(progress.fractionCompleted)
            }
        }
    }

    /// FluidAudio's `downloadPhaseWeight` for repo-level downloads (the
    /// value hard-coded in `ModelHub.download` at pinned revision e2097ea).
    /// The standalone download path never calls `compiling()`/`finished()`,
    /// so the raw fraction caps at this value. Update if FluidAudio changes
    /// the constant.
    static let cohereDownloadPhaseWeight = 0.5

    /// Rescales a raw Cohere download fraction from the 0→`downloadPhaseWeight`
    /// range to 0→1. `ModelHub.download` (repo-level) caps at the weight
    /// because it never calls `finished()`.
    static func rescaleCohereProgress(_ rawFraction: Double) -> Double {
        min(rawFraction / cohereDownloadPhaseWeight, 1.0)
    }

    /// Builds a progress handler for Cohere's single-call repo download.
    ///
    /// `ModelHub.download` (repo-level) creates a `ProgressReporter` with
    /// `downloadPhaseWeight` 0.5 and returns without calling `finished()`:
    /// the raw fraction caps at ~0.5 when all bytes land. `rescaleCohereProgress`
    /// maps this to 0→1. The throttle then deduplicates.
    static func makeCohereProgressHandler(
        _ downstream: (@Sendable (Double) -> Void)?
    ) -> ProgressHandler? {
        downstream.map { callback in
            let throttle = DownloadProgressThrottle(downstream: callback)
            return { (progress: DownloadProgress) in
                throttle.report(rescaleCohereProgress(progress.fractionCompleted))
            }
        }
    }

    // MARK: - Progress weighting

    /// Fraction of the overall download progress bar allocated to the primary
    /// model (vs the CTC boosting model). When the model has no boosting
    /// component, the primary gets the full bar.
    static func primaryProgressWeight(for model: FluidModel) -> Double {
        guard model.supportsVocabularyBoosting, model.boostingEstimatedBytes > 0 else { return 1.0 }
        let total = Double(model.estimatedDownloadBytes + model.boostingEstimatedBytes)
        return Double(model.estimatedDownloadBytes) / total
    }

    // MARK: - Delete

    /// Removes the model's directory and any CTC boosting model from disk.
    public static func delete(_ model: FluidModel) throws {
        try ModelStorage.removeDirectory(directory(for: model))
        if let boostDir = boostingDirectory(for: model),
           FileManager.default.fileExists(atPath: boostDir.path)
        {
            try ModelStorage.removeDirectory(boostDir)
        }
    }

    // MARK: - Private

    private static func writeRevisionMarker(_ model: FluidModel) throws {
        let dir = directory(for: model)
        // Ensure the directory exists (the download may have created it via
        // a different path component, e.g. FluidAudio's Repo.folderName).
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true
        )
        let revisionFile = dir.appendingPathComponent(revisionFileName)
        try model.revision.write(to: revisionFile, atomically: true, encoding: .utf8)
    }

    /// Whether the CTC boosting model files are present on disk with the correct revision.
    public static func boostingModelPresent(_ model: FluidModel) -> Bool {
        guard let boostDir = boostingDirectory(for: model),
              let revision = model.boostingRevision
        else { return false }
        guard FileManager.default.fileExists(atPath: boostDir.path) else { return false }

        // Check revision marker
        let revisionFile = boostDir.appendingPathComponent(revisionFileName)
        guard let stored = try? String(contentsOf: revisionFile, encoding: .utf8),
              stored.trimmingCharacters(in: .whitespacesAndNewlines) == revision
        else { return false }

        // Use FluidAudio's own completeness check (MelSpectrogram + AudioEncoder + vocab + tokenizer).
        return CtcModels.modelsExist(at: boostDir)
    }

    // Test seam: when set, `ensureBoostingModel` calls this closure instead
    // of downloading from HuggingFace. Package-internal; not visible to app code.
    // swiftlint:disable:next identifier_name
    @TaskLocal static var _boostingDownloadOverride: (@Sendable (FluidModel) async throws -> Void)?

    /// Download the CTC boosting model if not already present.
    ///
    /// Uses `CtcModels.download(to:, variant: .ctc110m)` which downloads from the
    /// correct HuggingFace repo (`FluidInference/parakeet-ctc-110m-coreml`).
    static func ensureBoostingModel(
        _ model: FluidModel,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        // Test seam: delegate to the override when set.
        if let override = _boostingDownloadOverride {
            try await override(model)
            return
        }
        guard let boostDir = boostingDirectory(for: model),
              let revision = model.boostingRevision
        else { return }
        guard !boostingModelPresent(model) else { return }

        log.info("Downloading CTC boosting model for \(model.id)")
        do {
            let handler: ProgressHandler? = progress.map { callback in
                let throttle = DownloadProgressThrottle(downstream: callback)
                return { (dlProgress: DownloadProgress) in
                    throttle.report(dlProgress.fractionCompleted)
                }
            }
            _ = try await CtcModels.download(
                to: boostDir,
                variant: .ctc110m,
                progressHandler: handler
            )
        } catch {
            throw TranscriptionError.downloadFailed(
                "CTC boosting model download failed: \(error.localizedDescription)"
            )
        }

        // Write revision marker
        try FileManager.default.createDirectory(
            at: boostDir, withIntermediateDirectories: true
        )
        let revisionFile = boostDir.appendingPathComponent(revisionFileName)
        try revision.write(to: revisionFile, atomically: true, encoding: .utf8)
        log.info("CTC boosting model download complete")
    }

    /// Load the CTC boosting models, downloading if needed. Returns nil on failure.
    ///
    /// Called from `FluidSTT.assembleTranscript` when vocabulary boosting is active.
    /// A failure here means the job runs without vocabulary (never a user error).
    @_spi(STTLab)
    public static func loadBoostingModels(
        _ model: FluidModel,
        status: @escaping @Sendable (String) -> Void
    ) async -> CtcModels? {
        guard let boostDir = boostingDirectory(for: model) else {
            log.warning("No boosting directory for \(model.id)")
            return nil
        }
        do {
            status("Downloading custom vocabulary model")
            try await ensureBoostingModel(model)
            return try await CtcModels.load(from: boostDir, variant: .ctc110m)
        } catch {
            log.error("CTC boosting model load failed: \(error.localizedDescription)")
            return nil
        }
    }
}

// MARK: - Cohere presence check (extracted for type_body_length)

private extension FluidModelStore {
    /// Check whether the Cohere Transcribe 2.0 Nano model files are present.
    ///
    /// Uses the same file set FluidAudio's `ModelNames.CohereTranscribe
    /// .requiredModelsWithWordTimestamps` expects: the v3 encoder (with
    /// alignment outputs), v5 decoder with its cross-attention K/V model,
    /// vocab, alignment head, and alignment tokenizer. Falls back to the v4
    /// then v3 decoder if v5 is absent (FluidAudio's `loadModels` does the same).
    static func cohereModelsExist(at dir: URL) -> Bool {
        let fileManager = FileManager.default
        // Encoder: prefer v3, accept v2 or v1.
        let hasEncoder = fileManager.fileExists(
            atPath: dir.appendingPathComponent("cohere_encoder_v3.mlmodelc").path
        ) || fileManager.fileExists(
            atPath: dir.appendingPathComponent("cohere_encoder_v2.mlmodelc").path
        ) || fileManager.fileExists(
            atPath: dir.appendingPathComponent("cohere_encoder.mlmodelc").path
        )
        // Decoder: prefer v5 (needs cohere_cross_kv), accept v4 or v3.
        let hasDecoderV5 = fileManager.fileExists(
            atPath: dir.appendingPathComponent("cohere_decoder_cache_external_v5.mlmodelc").path
        ) && fileManager.fileExists(
            atPath: dir.appendingPathComponent("cohere_cross_kv.mlmodelc").path
        )
        let hasDecoder = hasDecoderV5 || fileManager.fileExists(
            atPath: dir.appendingPathComponent("cohere_decoder_cache_external_v4.mlmodelc").path
        ) || fileManager.fileExists(
            atPath: dir.appendingPathComponent("cohere_decoder_cache_external_v3.mlmodelc").path
        )
        let hasVocab = fileManager.fileExists(
            atPath: dir.appendingPathComponent("vocab.json").path
        )
        // Word timestamp heads: required so the adapter gets per-word timings
        // instead of falling back to a single token for the entire audio.
        let hasAlignmentHead = fileManager.fileExists(
            atPath: dir.appendingPathComponent("cohere_alignment_head.mlmodelc").path
        )
        let hasAlignmentTokenizer = fileManager.fileExists(
            atPath: dir.appendingPathComponent("alignment_tokenizer.json").path
        )
        return hasEncoder && hasDecoder && hasVocab && hasAlignmentHead && hasAlignmentTokenizer
    }
}
