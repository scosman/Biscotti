import FluidAudio
import Foundation
import os.log

/// Entry point for Fluid transcription: downloads (if needed), loads, decodes,
/// and unloads a Fluid model. Each call is a standalone job; the model is
/// released immediately after decoding.
@_spi(STTLab)
public enum FluidSTT {
    private static let log = Logger(
        subsystem: "net.scosman.biscotti",
        category: "FluidSTT"
    )

    /// RMS threshold below which audio is considered silent.
    /// Silent audio returns a valid empty transcript, not an error.
    private static let silenceRMSFloor: Float = 0.001

    /// Transcribe 16 kHz mono samples with a specific Fluid model.
    ///
    /// Downloads the model if it is not already on disk. The model is loaded,
    /// used, and unloaded within this single call. On error or cancellation the
    /// model is still unloaded.
    public static func transcribe(
        samples: [Float],
        model: FluidModel,
        status: @escaping @Sendable (String) -> Void
    ) async throws -> FluidTranscript {
        // 1. Ensure downloaded
        try await FluidModelStore.ensureDownloaded(model, status: status)

        // 2. Pick the adapter
        let adapter: any FluidFamilyAdapter = switch model.family {
        case .parakeetTDT: ParakeetTDTAdapter()
        case .cohere: CohereAdapter()
        }

        // 3. Load, decode, unload
        let decoded = try await loadAndDecode(
            adapter: adapter, model: model, samples: samples
        )

        // 4. Word building + language labelling
        let transcript = assembleTranscript(
            tokens: decoded.tokens, model: model,
            loadSeconds: decoded.loadSeconds, decodeSeconds: decoded.decodeSeconds
        )

        // 5. Cohere loop guard: flag if the transcript has repeated word loops,
        //    which Cohere Nano exhibits on some audio. The transcript is still
        //    returned (the loop may cover only part of the output); callers
        //    (STTLab, the production pipeline) can use this information.
        if model.family == .cohere {
            let wordTexts = transcript.words.map(\.text)
            if CohereLoopGuard.hasLoop(in: wordTexts) {
                log.warning(
                    "Cohere loop guard: repeated-word loop detected in \(model.id) output"
                )
            }
        }

        return transcript
    }

    /// Result of a load-decode-unload cycle.
    private struct DecodeResult {
        var tokens: [FluidToken]
        var loadSeconds: Double
        var decodeSeconds: Double
    }

    /// Load, decode, and unload. Returns tokens with timing measurements.
    private static func loadAndDecode(
        adapter: any FluidFamilyAdapter,
        model: FluidModel,
        samples: [Float]
    ) async throws -> DecodeResult {
        // Load (timed)
        let loadStart = CFAbsoluteTimeGetCurrent()
        do {
            try await adapter.load(model)
        } catch let error as TranscriptionError {
            throw error
        } catch {
            throw TranscriptionError.modelLoadFailed(
                "Fluid model load failed for \(model.id): \(error.localizedDescription)"
            )
        }
        let loadSeconds = CFAbsoluteTimeGetCurrent() - loadStart
        let shortRev = String(model.revision.prefix(8))
        log.info("Fluid \(model.id) rev \(shortRev) loaded in \(String(format: "%.1f", loadSeconds))s")

        // Decode (timed), always unloading afterwards
        let tokens: [FluidToken]
        let decodeStart = CFAbsoluteTimeGetCurrent()
        do {
            tokens = try await adapter.transcribe(samples)
        } catch {
            await adapter.unload()
            if error is CancellationError { throw error }
            if let txError = error as? TranscriptionError { throw txError }
            throw TranscriptionError.transcriptionFailed(
                "Fluid decode failed for \(model.id): \(error.localizedDescription)"
            )
        }
        let decodeSeconds = CFAbsoluteTimeGetCurrent() - decodeStart
        await adapter.unload()
        let audioDuration = Double(samples.count) / 16000.0
        let rtf = decodeSeconds > 0 ? audioDuration / decodeSeconds : 0
        log.info(
            "Fluid \(model.id) decoded \(String(format: "%.1f", audioDuration))s audio in \(String(format: "%.1f", decodeSeconds))s (RTF \(String(format: "%.1f", rtf))x), \(tokens.count) tokens"
        )

        // Check for empty tokens on non-silent audio
        if tokens.isEmpty, !isSilent(samples) {
            throw TranscriptionError.transcriptionFailed("No speech decoded")
        }

        return DecodeResult(tokens: tokens, loadSeconds: loadSeconds, decodeSeconds: decodeSeconds)
    }

    /// Build words, detect language, and assemble the final transcript.
    private static func assembleTranscript(
        tokens: [FluidToken],
        model: FluidModel,
        loadSeconds: Double,
        decodeSeconds: Double
    ) -> FluidTranscript {
        let words = FluidWordBuilder.words(from: tokens)
        log.info("Fluid \(model.id) assembled \(words.count) words from \(tokens.count) tokens")
        let fullText = words.map(\.text).joined(separator: " ")
        let (langCode, langConfidence) = FluidLanguageLabeler.label(
            text: fullText,
            allowed: model.languages
        )
        if let confidence = langConfidence {
            log.info("Fluid language: \(langCode) (confidence \(String(format: "%.2f", confidence)))")
        } else {
            log.info("Fluid language: \(langCode)")
        }

        return FluidTranscript(
            tokens: tokens,
            words: words,
            language: langCode,
            languageConfidence: langConfidence,
            loadSeconds: loadSeconds,
            decodeSeconds: decodeSeconds
        )
    }

    /// Download (if needed) then load and immediately unload a model so the
    /// Neural Engine compile is cached and the `.biscotti-revision` marker is
    /// on disk. Callers like STTLab's `fluid load` reach warm-up without a
    /// prior `ensureDownloaded`, so this method must handle that path.
    @_spi(STTLab)
    public static func warmUp(_ model: FluidModel) async throws {
        // Ensure the model is downloaded and the revision marker exists.
        // This also sets ModelRegistry.revisionOverrides so FluidAudio's
        // internal download uses the pinned revision, not "main".
        try await FluidModelStore.ensureDownloaded(model) { _ in }
        log.info("Warm-up: loading \(model.id)")
        switch model.family {
        case .parakeetTDT:
            guard let version = model.asrVersion,
                  let precision = model.encoderPrecision
            else { return }
            let dir = FluidModelStore.directory(for: model)
            let models = try await AsrModels.load(
                from: dir,
                version: version,
                encoderPrecision: precision
            )
            let config = ASRConfig(melChunkContext: model.melChunkContext)
            let manager = AsrManager(config: config)
            try await manager.loadModels(models)
            await manager.cleanup()
        case .cohere:
            let adapter = CohereAdapter()
            try await adapter.load(model)
            await adapter.unload()
        }
        log.info("Warm-up: unloaded \(model.id)")
    }

    // MARK: - Private

    /// Check whether the audio samples are effectively silent.
    private static func isSilent(_ samples: [Float]) -> Bool {
        guard !samples.isEmpty else { return true }
        let sumOfSquares = samples.reduce(Float(0)) { $0 + $1 * $1 }
        let rms = (sumOfSquares / Float(samples.count)).squareRoot()
        return rms < silenceRMSFloor
    }
}
