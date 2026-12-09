import WhisperKit

/// Converts ``FluidTranscript`` segments into WhisperKit's
/// `[TranscriptionResult]` so the shared assembly path
/// (SpeakerKit attribution, SegmentBuilder, sanitizer) can consume them.
///
/// Pure, no FluidAudio dependency. Specified in `fluid_engine.md` §7,
/// implemented in phase 2.
///
/// SPI because the method signature uses ``FluidTranscript`` (SPI).
/// Deviation from spec §12 (spec says plain public): FluidResultBridge must
/// be @_spi(STTLab) because its method takes FluidTranscript, which is SPI.
@_spi(STTLab)
public enum FluidResultBridge {
    /// Bridge a transcript to WhisperKit types using the given segmenter parameters.
    ///
    /// Full implementation (leading spaces, probabilities, segment bounds,
    /// language passthrough, spaceless scripts) is in phase 2.
    public static func results(
        from _: FluidTranscript,
        parameters _: FluidSegmenter.Parameters
    ) -> [TranscriptionResult] {
        // Phase 2: full implementation.
        []
    }
}
