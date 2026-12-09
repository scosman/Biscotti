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
            // Stage 3: Cohere presence check will go here.
            return false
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
        if isPresent(model) { return false }

        // Ensure revision overrides are set before any download.
        _ = registryConfigured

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
            throw TranscriptionError.downloadFailed(
                "Cohere download not implemented (stage 3)"
            )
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
        let revisionFile = dir.appendingPathComponent(revisionFileName)
        try model.revision.write(to: revisionFile, atomically: true, encoding: .utf8)
    }
}
