/// Which STT engine a transcription method uses.
public enum SpeechEngine: String, Codable, Sendable, CaseIterable {
    case whisper
    case apple
    case cohere
    case parakeet

    /// Whether this engine is backed by FluidAudio.
    public var isFluid: Bool {
        self == .cohere || self == .parakeet
    }

    /// Whether this engine supports custom vocabulary biasing.
    /// Only Whisper supports custom vocabulary (via prompt tokens).
    /// Parakeet's CTC vocabulary boosting failed the STTLab A/B gate
    /// (2026-12-10) — see specs/projects/fluid_v2/results/vocabulary.md.
    /// Apple and Cohere have no vocabulary support.
    public var supportsCustomVocabulary: Bool {
        self == .whisper
    }
}

/// Separately downloadable model components managed by this package.
/// Apple assets are system-managed and are NOT a component.
public enum ModelComponent: String, Codable, Sendable, CaseIterable {
    /// WhisperKit STT model (models/argmaxinc/whisperkit-coreml/<model>).
    case whisper
    /// SpeakerKit diarization model (models/argmaxinc/speakerkit-coreml).
    case speakerID
    /// Cohere Transcribe 2.0 Nano model (models/FluidInference/cohere-transcribe-2.0-nano/q8).
    case cohere
    /// Parakeet TDT Ultra model (models/FluidInference/parakeet-ultra).
    case parakeet
}

public extension Set<ModelComponent> {
    /// Every model component.
    static var all: Self {
        Set(ModelComponent.allCases)
    }

    /// Components a job on `engine` needs on disk. Speaker ID is always required.
    static func required(for engine: SpeechEngine) -> Self {
        switch engine {
        case .whisper: [.whisper, .speakerID]
        case .apple: [.speakerID]
        case .cohere: [.cohere, .speakerID]
        case .parakeet: [.parakeet, .speakerID]
        }
    }
}

/// Per-call transcription configuration.
///
/// Carries the method identity and (for Apple) the locale. Callers that
/// pass `nil` get the engine's default method.
public struct TranscriptionConfig: Codable, Sendable, Equatable {
    /// Which transcription method to use.
    public let method: TranscriptionMethod

    /// Locale identifier for Apple (e.g. "en_US"). Ignored for Whisper.
    public let locale: String?

    public init(method: TranscriptionMethod, locale: String? = nil) {
        self.method = method
        self.locale = locale
    }

    /// Config for the current Whisper method.
    public static func whisper() -> TranscriptionConfig {
        TranscriptionConfig(method: .current, locale: nil)
    }

    /// Config for Apple Speech with a specific locale.
    public static func apple(locale: String) -> TranscriptionConfig {
        TranscriptionConfig(method: .appleV1, locale: locale)
    }

    /// Config for the locked Cohere Nano method.
    public static func cohere() -> TranscriptionConfig {
        TranscriptionConfig(method: .cohereNanoV1, locale: nil)
    }

    /// Config for the locked Parakeet Ultra method.
    public static func parakeet() -> TranscriptionConfig {
        TranscriptionConfig(method: .parakeetUltraV2, locale: nil)
    }

    /// The engine this config targets.
    public var engine: SpeechEngine {
        method.engine
    }
}
