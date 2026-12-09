/// Which STT engine a transcription method uses.
public enum SpeechEngine: String, Codable, Sendable, CaseIterable {
    case whisper
    case apple
    case fluid
}

/// Separately downloadable model components managed by this package.
/// Apple assets are system-managed and are NOT a component.
public enum ModelComponent: String, Codable, Sendable, CaseIterable {
    /// WhisperKit STT model (models/argmaxinc/whisperkit-coreml/<model>).
    case whisper
    /// SpeakerKit diarization model (models/argmaxinc/speakerkit-coreml).
    case speakerID
    /// FluidAudio STT model (models/FluidInference/<folderName>).
    case fluid
}

public extension Set<ModelComponent> {
    /// Components a job on `engine` needs on disk. Speaker ID is always required.
    static func required(for engine: SpeechEngine) -> Self {
        switch engine {
        case .whisper: [.whisper, .speakerID]
        case .apple: [.speakerID]
        case .fluid: [.fluid, .speakerID]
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

    /// Config for the current Fluid method.
    public static func fluid() -> TranscriptionConfig {
        TranscriptionConfig(method: .fluidCurrent, locale: nil)
    }

    /// The engine this config targets.
    public var engine: SpeechEngine {
        method.engine
    }
}
