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
    /// Method id (e.g. "parakeet-ultra-v2"). Doubles as the model identity.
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

    // -- Vocabulary boosting (Parakeet TDT only, Phase 8) --

    /// Hugging Face repository for the CTC boosting model (e.g. "FluidInference/parakeet-ctc-110m-coreml").
    /// Nil for models that don't support vocabulary boosting.
    let boostingRepo: String?

    /// FluidAudio's on-disk folder name for the CTC model.
    let boostingFolder: String?

    /// Pinned revision for the CTC boosting model.
    let boostingRevision: String?

    /// Whether this model supports vocabulary boosting.
    var supportsVocabularyBoosting: Bool {
        boostingRepo != nil
    }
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
            melChunkContext: override,
            boostingRepo: boostingRepo,
            boostingFolder: boostingFolder,
            boostingRevision: boostingRevision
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

    /// All production Fluid models (locked: Parakeet Ultra v2 and Cohere Nano v1).
    public static let all: [FluidModel] = [
        FluidModel(
            id: TranscriptionMethod.parakeetUltraV2.id,
            family: .parakeetTDT,
            repo: "FluidInference/parakeet-ultra-coreml",
            folderName: "parakeet-ultra",
            // Recorded from public HF API on 2026-12-08.
            revision: "95eaa59a39d4394f047a4dc5cce480388a60d1b6",
            estimatedDownloadBytes: 650_000_000, // measured 632 MB on HF
            languages: parakeetLanguages,
            asrVersion: .ultra,
            encoderPrecision: .int8,
            melChunkContext: true, // locked with melChunkContext on (Phase 5 A/B winner)
            // Vocabulary boosting disabled: the STTLab A/B gate failed (2026-12-10).
            // With default thresholds, boosting degrades WER (+0.41pp) with 1.2% precision.
            // Stricter thresholds (cbw=0, minSimilarity=0.7) also fail — see
            // specs/projects/fluid_v2/results/vocabulary.md for the full data.
            // The CTC model is NOT downloaded; Ultra has no custom vocabulary.
            // The booster infrastructure is preserved for future tuning.
            boostingRepo: nil,
            boostingFolder: nil,
            boostingRevision: nil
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
            estimatedDownloadBytes: 600_000_000, // measured 585 MB required files on HF
            languages: cohereLanguages,
            asrVersion: nil,
            encoderPrecision: nil,
            melChunkContext: nil,
            boostingRepo: nil,
            boostingFolder: nil,
            boostingRevision: nil
        )
    ]

    /// Look up a model by its method id.
    public static func model(forMethodID id: String) -> FluidModel? {
        all.first { $0.id == id }
    }

    /// The locked Parakeet Ultra model (melChunkContext on).
    public static var parakeetUltra: FluidModel {
        guard let entry = model(forMethodID: TranscriptionMethod.parakeetUltraV2.id) else {
            preconditionFailure("parakeetUltraV2 must be in catalog")
        }
        return entry
    }

    /// The locked Cohere Nano model.
    public static var cohereNano: FluidModel {
        guard let entry = model(forMethodID: TranscriptionMethod.cohereNanoV1.id) else {
            preconditionFailure("cohereNanoV1 must be in catalog")
        }
        return entry
    }

    /// Revision overrides keyed by repo, for `ModelRegistry.revisionOverrides`.
    static let revisionOverrides: [String: String] = {
        var map: [String: String] = [:]
        for model in all {
            map[model.repo] = model.revision
            if let boostRepo = model.boostingRepo,
               let boostRev = model.boostingRevision
            {
                map[boostRepo] = boostRev
            }
        }
        return map
    }()
}
