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
        case .parakeet: "Parakeet Ultra 0.6B \u{00B7} 630 MB"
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
}
