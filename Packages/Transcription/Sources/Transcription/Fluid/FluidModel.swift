import FluidAudio
import Foundation

/// Which FluidAudio model family an ASR model belongs to.
public enum FluidModelFamily: String, Sendable, Equatable {
    case parakeetTDT
    case cohere
}

/// A FluidAudio ASR model known to Biscotti: identity, download coordinates,
/// and the FluidAudio settings needed to load and run it.
public struct FluidModel: Sendable, Equatable, Identifiable {
    /// Method id (e.g. "parakeet-ultra-v1"). Doubles as the model identity.
    public let id: String

    /// Which family adapter to use.
    public let family: FluidModelFamily

    /// Hugging Face repository (e.g. "FluidInference/parakeet-ultra-coreml").
    public let repo: String

    /// FluidAudio's on-disk folder name (e.g. "parakeet-ultra").
    public let folderName: String

    /// Pinned Hugging Face commit SHA. A revision bump triggers a re-download.
    public let revision: String

    /// Estimated download size in bytes, used for the disk-space check.
    public let estimatedDownloadBytes: Int64

    /// ISO 639-1 language codes the model covers (from the model card).
    public let languages: [String]

    // -- Parakeet TDT only --

    /// FluidAudio model version (.ultra / .v3).
    let asrVersion: AsrModelVersion?

    /// Encoder precision (.int8 / .int8V2).
    let encoderPrecision: ParakeetEncoderPrecision?

    /// Override for the `melChunkContext` ASRConfig flag. Nil = FluidAudio default.
    let melChunkContext: Bool?
}

public extension FluidModel {
    /// Return a copy with the `melChunkContext` override changed.
    /// Used by STTLab for the Ultra A/B test (architecture §8.2).
    @_spi(STTLab)
    func with(melChunkContext override: Bool?) -> FluidModel {
        FluidModel(
            id: id,
            family: family,
            repo: repo,
            folderName: folderName,
            revision: revision,
            estimatedDownloadBytes: estimatedDownloadBytes,
            languages: languages,
            asrVersion: asrVersion,
            encoderPrecision: encoderPrecision,
            melChunkContext: override
        )
    }
}

/// The catalog of Fluid models known to Biscotti. Every production Fluid method
/// id resolves through this catalog.
public enum FluidModelCatalog {
    // MARK: - Parakeet language list (25 European languages)

    /// ISO 639-1 codes from the Parakeet TDT model cards.
    static let parakeetLanguages: [String] = [
        "bg", "hr", "cs", "da", "nl", "en", "et", "fi", "fr", "de",
        "el", "hu", "it", "lv", "lt", "mt", "pl", "pt", "ro", "sk",
        "sl", "es", "sv", "ru", "uk"
    ]

    // MARK: - Cohere language list (14 languages)

    /// ISO 639-1 codes from the Cohere Transcribe 2.0 Nano model card.
    static let cohereLanguages: [String] = [
        "en", "fr", "de", "es", "it", "pt", "nl", "pl",
        "el", "ar", "ja", "zh", "vi", "ko"
    ]

    // MARK: - Catalog entries

    /// All production Fluid models.
    public static let all: [FluidModel] = [
        FluidModel(
            id: TranscriptionMethod.parakeetUltraV1.id,
            family: .parakeetTDT,
            repo: "FluidInference/parakeet-ultra-coreml",
            folderName: "parakeet-ultra",
            // Recorded from public HF API on 2026-12-08.
            revision: "95eaa59a39d4394f047a4dc5cce480388a60d1b6",
            estimatedDownloadBytes: 750_000_000,
            languages: parakeetLanguages,
            asrVersion: .ultra,
            encoderPrecision: .int8,
            melChunkContext: nil
        ),
        FluidModel(
            id: TranscriptionMethod.parakeetV3V1.id,
            family: .parakeetTDT,
            repo: "FluidInference/parakeet-tdt-0.6b-v3-coreml",
            folderName: "parakeet-tdt-0.6b-v3",
            // Recorded from public HF API on 2026-12-08.
            revision: "7dd20fe6b1797d35f5e3307e8b1732d9a178edfe",
            estimatedDownloadBytes: 750_000_000,
            languages: parakeetLanguages,
            asrVersion: .v3,
            encoderPrecision: .int8V2,
            melChunkContext: nil
        ),
        FluidModel(
            id: TranscriptionMethod.cohereNanoV1.id,
            family: .cohere,
            repo: "FluidInference/cohere-transcribe-2.0-nano-coreml",
            // FluidAudio's Repo.cohereTranscribe2NanoCoreml.folderName is
            // "cohere-transcribe-2.0-nano/q8" (includes the variant subfolder).
            // Must match so download, presence, load and delete all agree.
            folderName: "cohere-transcribe-2.0-nano/q8",
            // Recorded from public HF API on 2026-12-09.
            revision: "98f452ae43451bd13c66d9a9ef697f439c5e8a61",
            estimatedDownloadBytes: 600_000_000,
            languages: cohereLanguages,
            asrVersion: nil,
            encoderPrecision: nil,
            melChunkContext: nil
        )
    ]

    /// Look up a model by its method id.
    public static func model(forMethodID id: String) -> FluidModel? {
        all.first { $0.id == id }
    }

    /// The locked model (the one `ModelComponent.fluid` maps to).
    /// Safe: `fluidCurrent` is always in the catalog (test-guarded).
    public static var current: FluidModel {
        guard let entry = model(forMethodID: TranscriptionMethod.fluidCurrent.id) else {
            preconditionFailure("fluidCurrent must be in catalog")
        }
        return entry
    }

    /// Revision overrides keyed by repo, for `ModelRegistry.revisionOverrides`.
    static let revisionOverrides: [String: String] = {
        var map: [String: String] = [:]
        for model in all {
            map[model.repo] = model.revision
        }
        return map
    }()
}
