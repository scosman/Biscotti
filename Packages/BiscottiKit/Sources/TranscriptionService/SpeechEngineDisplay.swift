import Transcription

/// Display constants for each speech engine. All views read from here so
/// names, sizes and technical lines live in one place.
public enum SpeechEngineDisplay {
    /// User-facing engine name ("Whisper", "Apple Speech", "Cohere Nano", "Parakeet").
    public static func name(_ engine: SpeechEngine) -> String {
        switch engine {
        case .whisper: "Whisper"
        case .apple: "Apple Speech"
        case .cohere: "Cohere Nano"
        case .parakeet: "Parakeet"
        }
    }

    /// Technical line for the sheet footer (model + size).
    public static func technicalLine(_ engine: SpeechEngine) -> String {
        switch engine {
        case .whisper: "Whisper V3 Turbo \u{00B7} 626 MB"
        case .apple: "SpeechTranscriber"
        case .cohere: "Cohere Transcribe 2.0 Nano \u{00B7} 510 MB"
        case .parakeet: "Parakeet TDT 0.6B \u{00B7} 630 MB"
        }
    }

    /// Download size label, or nil for Apple (system-managed).
    public static func sizeLabel(_ engine: SpeechEngine) -> String? {
        switch engine {
        case .whisper: "626 MB"
        case .apple: nil
        case .cohere: "510 MB"
        case .parakeet: "630 MB"
        }
    }

    /// "Frees about N MB" label for the delete confirmation.
    public static func deleteFreesLabel(_ engine: SpeechEngine) -> String? {
        guard let size = sizeLabel(engine) else { return nil }
        return "This frees about \(size). You can download it again anytime."
    }

    // MARK: - Licence attribution

    /// Model and library licence information for the future attribution screen.
    /// Licence names and URLs only; no licence text is bundled.
    public struct LicenceInfo: Equatable, Sendable {
        public let name: String
        public let licence: String
        public let url: String
    }

    /// Licence attributions for all third-party models and libraries used by
    /// the speech-to-text pipeline. Covers architecture SS2.4 (Parakeet
    /// CC-BY-4.0, Cohere Apache-2.0, FluidAudio Apache-2.0).
    public static let licences: [LicenceInfo] = [
        LicenceInfo(
            name: "WhisperKit (argmax-oss-swift)",
            licence: "MIT",
            url: "https://github.com/argmaxinc/argmax-oss-swift/blob/main/LICENSE"
        ),
        LicenceInfo(
            name: "SpeakerKit (argmax-oss-swift)",
            licence: "MIT",
            url: "https://github.com/argmaxinc/argmax-oss-swift/blob/main/LICENSE"
        ),
        LicenceInfo(
            name: "Parakeet TDT Ultra",
            licence: "CC-BY-4.0",
            url: "https://huggingface.co/FluidInference/parakeet-ultra-coreml/blob/main/LICENSE"
        ),
        LicenceInfo(
            name: "Cohere Transcribe 2.0 Nano",
            licence: "Apache-2.0",
            url: "https://huggingface.co/FluidInference/cohere-transcribe-2.0-nano-coreml/blob/main/LICENSE"
        ),
        LicenceInfo(
            name: "FluidAudio",
            licence: "Apache-2.0",
            url: "https://github.com/FluidInference/FluidAudio/blob/main/LICENSE"
        )
    ]
}
