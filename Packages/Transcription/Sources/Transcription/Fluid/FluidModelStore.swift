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

        // Family-specific model check
        switch model.family {
        case .parakeetTDT:
            guard let version = model.asrVersion,
                  let precision = model.encoderPrecision
            else { return false }
            guard AsrModels.modelsExist(
                at: dir,
                version: version,
                encoderPrecision: precision
            ) else { return false }
            // Check CTC boosting model if the model supports it (D10: always downloaded together).
            if model.supportsVocabularyBoosting {
                guard boostingModelPresent(model) else { return false }
            }
            return true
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

        // Write revision marker
        try writeRevisionMarker(model)

        if model.supportsVocabularyBoosting { // D10: always with the component
            try await downloadBoostingModel(model)
        }
        return true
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
    ///   `AsrModels.download`'s internal spec list at FluidAudio rev 21da845;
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
    /// value hard-coded in `ModelHub.download` at pinned revision 21da845).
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

    /// Whether the CTC boosting model is present on disk with the correct revision.
    private static func boostingModelPresent(_ model: FluidModel) -> Bool {
        guard let boostDir = boostingDirectory(for: model),
              let revision = model.boostingRevision
        else { return false }
        guard FileManager.default.fileExists(atPath: boostDir.path) else { return false }

        // Check revision marker
        let revisionFile = boostDir.appendingPathComponent(revisionFileName)
        guard let stored = try? String(contentsOf: revisionFile, encoding: .utf8),
              stored.trimmingCharacters(in: .whitespacesAndNewlines) == revision
        else { return false }

        // Check for the CTC audio encoder model
        return FileManager.default.fileExists(
            atPath: boostDir.appendingPathComponent("AudioEncoder.mlmodelc").path
        )
    }

    // Download the CTC boosting model for vocabulary boosting.
    // TODO: Wire download progress through `downloadBoostingModel` if vocabulary
    // boosting is re-enabled. The CTC model is a separate `AsrModels.download`
    // call (~100 MB); the overall bar should account for it alongside the primary
    // model download. Currently unreachable (boosting gate failed 2026-12-10).
    private static func downloadBoostingModel(_ model: FluidModel) async throws {
        guard let boostDir = boostingDirectory(for: model),
              let revision = model.boostingRevision
        else { return }
        guard !boostingModelPresent(model) else { return }

        log.info("Downloading CTC boosting model for \(model.id)")
        do {
            // AsrModels.download(to:) takes the final target directory (same
            // convention as the primary-model call above). Pass boostDir directly.
            _ = try await AsrModels.download(
                to: boostDir,
                version: .tdtCtc110m,
                encoderPrecision: .int8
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

    /// Check whether the Cohere Transcribe 2.0 Nano model files are present.
    ///
    /// Uses the same file set FluidAudio's `ModelNames.CohereTranscribe
    /// .requiredModelsWithWordTimestamps` expects: the v3 encoder (with
    /// alignment outputs), v4 decoder (the x*x re-export), vocab, alignment
    /// head, and alignment tokenizer. Falls back to the v3 decoder if v4
    /// is absent (FluidAudio's `loadModels` does the same).
    private static func cohereModelsExist(at dir: URL) -> Bool {
        let fileManager = FileManager.default
        // Encoder: prefer v3, accept v2 or v1.
        let hasEncoder = fileManager.fileExists(
            atPath: dir.appendingPathComponent("cohere_encoder_v3.mlmodelc").path
        ) || fileManager.fileExists(
            atPath: dir.appendingPathComponent("cohere_encoder_v2.mlmodelc").path
        ) || fileManager.fileExists(
            atPath: dir.appendingPathComponent("cohere_encoder.mlmodelc").path
        )
        // Decoder: prefer v4, accept v3.
        let hasDecoder = fileManager.fileExists(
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
