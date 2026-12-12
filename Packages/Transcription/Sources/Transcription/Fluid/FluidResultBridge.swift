import WhisperKit

/// Converts ``FluidTranscript`` segments into WhisperKit's
/// `[TranscriptionResult]` so the shared assembly path
/// (SpeakerKit attribution, SegmentBuilder, sanitizer) can consume them.
///
/// Pure, no FluidAudio dependency. Specified in `fluid_engine.md` §7.
///
/// SPI because the method signature uses ``FluidTranscript`` (SPI).
/// Deviation from spec §12 (spec says plain public): FluidResultBridge must
/// be @_spi(STTLab) because its method takes FluidTranscript, which is SPI.
@_spi(STTLab)
public enum FluidResultBridge {
    /// Languages that use spaceless scripts: words join with no separator.
    private static let spacelessLanguages: Set<String> = ["zh", "ja", "th"]

    /// Bridge a transcript to WhisperKit types using the given segmenter parameters.
    public static func results(
        from transcript: FluidTranscript,
        parameters: FluidSegmenter.Parameters
    ) -> [TranscriptionResult] {
        let wordGroups = FluidSegmenter.segments(transcript.words, parameters)
        guard !wordGroups.isEmpty else { return [] }

        let spaceless = spacelessLanguages.contains(transcript.language)
        let separator = spaceless ? "" : " "
        let wordPrefix = spaceless ? "" : " "

        var segments: [TranscriptionSegment] = []

        for (index, group) in wordGroups.enumerated() {
            guard let firstWord = group.first, let lastWord = group.last else { continue }

            let segStart = Float(firstWord.start)
            let segEnd = Float(lastWord.end)
            let segText = group.map(\.text).joined(separator: separator)

            let timings = group.map { word in
                WordTiming(
                    word: wordPrefix + word.text,
                    tokens: [],
                    start: Float(word.start),
                    end: Float(word.end),
                    probability: word.probability
                )
            }

            let segment = TranscriptionSegment(
                id: index,
                seek: 0,
                start: segStart,
                end: segEnd,
                text: segText,
                tokens: [],
                temperature: 0,
                avgLogprob: 0,
                compressionRatio: 0,
                noSpeechProb: 0,
                words: timings
            )
            segments.append(segment)
        }

        let fullText = segments.map(\.text).joined(separator: separator)
        let result = TranscriptionResult(
            text: fullText,
            segments: segments,
            language: transcript.language,
            timings: TranscriptionTimings()
        )

        return [result]
    }
}
