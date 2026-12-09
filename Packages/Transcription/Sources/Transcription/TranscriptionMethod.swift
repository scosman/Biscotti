/// An opaque, extensible identity for a transcription configuration.
///
/// There are no transcription options — each fixed method bakes in every
/// output-affecting parameter (STT model, diarization model, diarization
/// strategy, word-timestamps, language detection). The engine owns the
/// id→settings mapping; callers receive the id in
/// ``TranscriptResult/transcriptionMethodId``.
///
/// Adding a new method later is purely additive.
public struct TranscriptionMethod: Sendable, Equatable, Codable {
    /// The opaque method identifier (e.g. `"v1"`).
    public let id: String

    /// Create a method from its opaque identifier.
    public init(id: String) {
        self.id = id
    }

    /// The original method: WhisperKit large-v3 (Sept 2024, 626 MB) +
    /// Pyannote v4 community-1, `.subsegment` diarization, word-timestamps on,
    /// sequential loading on low-RAM Macs, language detection off (English).
    public static let v1 = TranscriptionMethod(id: "v1") // swiftlint:disable:this identifier_name

    /// The current method: `v1` settings plus Whisper language detection, so
    /// non-English audio is transcribed in its spoken language.
    public static let v2 = TranscriptionMethod(id: "v2") // swiftlint:disable:this identifier_name

    /// Apple Speech method: SpeechTranscriber on macOS 26+. Words are grouped
    /// from attributed-string runs; diarization uses SpeakerKit (same as Whisper).
    public static let appleV1 = TranscriptionMethod(id: "apple-v1")

    /// Parakeet Ultra via FluidAudio (Parakeet TDT family, int8 precision).
    public static let parakeetUltraV1 = TranscriptionMethod(id: "parakeet-ultra-v1")

    /// Parakeet v3 via FluidAudio (Parakeet TDT family, int8V2 precision).
    public static let parakeetV3V1 = TranscriptionMethod(id: "parakeet-v3-v1")

    /// Cohere Transcribe 2.0 Nano via FluidAudio (Cohere family).
    public static let cohereNanoV1 = TranscriptionMethod(id: "cohere-nano-v1")

    /// The locked Fluid model. Set at the lock (stage 4); `parakeetUltraV1` until then.
    public static let fluidCurrent: TranscriptionMethod = .parakeetUltraV1

    /// The current default method the engine uses.
    public static let current: TranscriptionMethod = .v2

    /// Which STT engine this method uses.
    public var engine: SpeechEngine {
        if FluidModelCatalog.model(forMethodID: id) != nil { return .fluid }
        return id.hasPrefix("apple") ? .apple : .whisper
    }
}
