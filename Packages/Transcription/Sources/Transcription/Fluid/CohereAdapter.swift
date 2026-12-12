import FluidAudio
import Foundation
import os.log

/// Adapter for the Cohere Transcribe 2.0 model family (Nano).
///
/// Wraps FluidAudio's `CoherePipeline` with pause-aligned chunking (20 s max),
/// clean mode (catalog default; overridable via `FluidModel.cohereTranscriptMode`),
/// and language detection off (Biscotti's `FluidLanguageLabeler` handles language
/// post-decode). The adapter maps `tokenTimings` to `[FluidToken]` so the tokens
/// go through `FluidWordBuilder` like Parakeet (punctuation end-time, monotonic
/// enforcement, probability clamping still apply).
///
/// The decode-loop cap (256-slot KV cache) is surfaced as `cappedWindows`; the
/// caller (STTLab, `FluidSTT`) decides whether to treat it as a warning or an
/// error.
actor CohereAdapter: FluidFamilyAdapter {
    private static let log = Logger(
        subsystem: "net.scosman.biscotti",
        category: "CohereAdapter"
    )

    /// Maximum chunk length for pause-aligned chunking (seconds).
    /// Keeps each window well within the 256-token decode budget.
    static let chunkMaxSeconds: Float = 20.0

    /// Search window for finding a pause to split at (seconds).
    static let chunkSearchSeconds: Float = 10.0

    private var pipeline: CoherePipeline?
    private var loadedModels: CoherePipeline.LoadedModels?
    private var transcriptMode: CohereAsrConfig.TranscriptMode = .verbatim

    /// Number of windows that hit the decode cap in the last `transcribe` call.
    /// Exposed so `FluidSTT` can log a warning.
    private(set) var lastCappedWindows: Int = 0

    func load(_ model: FluidModel) async throws {
        let dir = FluidModelStore.directory(for: model)

        let models: CoherePipeline.LoadedModels
        do {
            models = try await CoherePipeline.loadModels(
                encoderDir: dir,
                decoderDir: dir,
                vocabDir: dir,
                model: .transcribe2Nano,
                wordTimestamps: true
            )
        } catch {
            throw TranscriptionError.modelLoadFailed(
                "Cohere model load failed for \(model.id): \(error.localizedDescription)"
            )
        }

        // Map the model's transcript mode to FluidAudio's enum.
        // The catalog sets "clean" for Cohere Nano; nil or unrecognised values
        // fall back to verbatim (the FluidAudio default).
        transcriptMode = model.cohereTranscriptMode
            .flatMap { CohereAsrConfig.TranscriptMode(rawValue: $0.lowercased()) }
            ?? .verbatim

        let pipe = CoherePipeline()
        pipeline = pipe
        loadedModels = models
    }

    func transcribe(_ samples: [Float]) async throws -> [FluidToken] {
        guard let pipe = pipeline, let models = loadedModels else {
            throw TranscriptionError.transcriptionFailed("Cohere adapter not loaded")
        }

        // Use nil language (auto-detect) with verbatim mode and pause-aligned chunking.
        // Biscotti's FluidLanguageLabeler handles language labeling post-decode.
        //
        // maxConcurrency 2: on a 32-min meeting, a clean A/B (AC power, no
        // contention) measured decode 43.6 s (c1) → 39.6 s (c2) → 39.3 s (c4),
        // about 8 % end-to-end faster at 2, byte-identical output (5 809 words,
        // same timestamps, same speakers) at every setting; 4 adds nothing
        // (inference-bound), slightly more memory.
        let result = try await pipe.transcribeLong(
            audio: samples,
            models: models,
            language: nil,
            transcriptMode: transcriptMode,
            chunking: .pauseAligned(
                maxSeconds: Self.chunkMaxSeconds,
                searchSeconds: Self.chunkSearchSeconds
            ),
            maxConcurrency: 2
        )

        lastCappedWindows = result.cappedWindows

        if result.cappedWindows > 0 {
            Self.log.warning(
                "Cohere: \(result.cappedWindows) window(s) hit the decode cap"
            )
        }

        // Surface partial alignment failures so STTLab runs can flag them.
        if let alignmentError = result.alignmentError {
            Self.log.warning("Cohere alignment: \(alignmentError)")
        }

        // Prefer tokenTimings (word-level from the CTC aligner) when available.
        // Fall back to building tokens from the raw text if the aligner was not loaded.
        if let timings = result.tokenTimings {
            return timings.map { timing in
                FluidToken(
                    text: timing.token,
                    start: timing.startTime,
                    end: timing.endTime,
                    confidence: timing.confidence
                )
            }
        }

        // No word timestamps: the alignment head was not loaded or all words
        // failed alignment. This produces one giant "word" for the entire audio,
        // which is unusable for STTLab evaluation.
        Self.log.warning("Cohere: no tokenTimings, returning full text as single token")
        let duration = Double(samples.count) / 16000.0
        return result.text.isEmpty ? [] : [
            FluidToken(
                text: "▁" + result.text,
                start: 0,
                end: duration,
                confidence: 1.0
            )
        ]
    }

    func unload() async {
        pipeline = nil
        loadedModels = nil
    }
}
