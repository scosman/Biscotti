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
    /// - Parameters:
    ///   - model: The catalog entry to download.
    ///   - status: Callback for user-facing status messages.
    @discardableResult
    public static func ensureDownloaded(
        _ model: FluidModel,
        status: @escaping @Sendable (String) -> Void
    ) async throws -> Bool {
        // Ensure revision overrides are set before any presence check or download.
        _ = registryConfigured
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
                // FluidAudio's download replaces the last path component with
                // `folderName`; passing the final folder makes that a no-op.
                _ = try await AsrModels.download(
                    to: dir,
                    version: version,
                    encoderPrecision: precision
                )
            } catch {
                throw TranscriptionError.downloadFailed(
                    "FluidAudio download failed for \(model.id): \(error.localizedDescription)"
                )
            }

        case .cohere:
            do {
                // ModelHub.download appends Repo.folderName ("cohere-transcribe-2.0-nano/q8")
                // to the given directory, so pass the FluidInference/ parent.
                let fluidInferenceDir = ModelStorage.modelsDirectory
                    .appendingPathComponent("FluidInference", isDirectory: true)
                try await ModelHub.download(
                    .cohereTranscribe2NanoCoreml,
                    to: fluidInferenceDir
                )
            } catch {
                throw TranscriptionError.downloadFailed(
                    "FluidAudio download failed for \(model.id): \(error.localizedDescription)"
                )
            }
        }

        // Write revision marker
        try writeRevisionMarker(model)

        log.info("Fluid model \(model.id) download complete")
        return true
    }

    // MARK: - Delete

    /// Removes the model's directory from disk.
    public static func delete(_ model: FluidModel) throws {
        try ModelStorage.removeDirectory(directory(for: model))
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
