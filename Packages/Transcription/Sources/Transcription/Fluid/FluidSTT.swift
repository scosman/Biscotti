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
    ///
    /// - Parameters:
    ///   - samples: 16 kHz mono audio samples.
    ///   - model: The Fluid model to use.
    ///   - vocabulary: Custom vocabulary terms for boosting (Parakeet only, English only).
    ///   - status: Status message callback.
    public static func transcribe(
        samples: [Float],
        model: FluidModel,
        vocabulary: [String] = [],
        gate: FluidVocabularyBooster.Gate = .production,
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

        // 4. Cohere loop guard: split-and-re-decode on detected loops,
        //    and re-decode capped windows as two halves (functional spec §4.4).
        var tokens = decoded.tokens
        var cappedWindows = decoded.cappedWindows
        if model.family == .cohere {
            let result = try await handleCohereRetries(
                tokens: tokens,
                cappedWindows: cappedWindows,
                samples: samples,
                model: model
            )
            tokens = result.tokens
            cappedWindows = result.cappedWindows
        }

        // 5. Word building + language labelling + vocabulary boosting
        return await assembleTranscript(
            tokens: tokens, samples: samples,
            vocabulary: vocabulary, gate: gate, model: model,
            loadSeconds: decoded.loadSeconds, decodeSeconds: decoded.decodeSeconds,
            status: status
        )
    }

    /// Result of a load-decode-unload cycle.
    struct DecodeResult {
        var tokens: [FluidToken]
        var loadSeconds: Double
        var decodeSeconds: Double
        var cappedWindows: Int
    }

    /// Load, decode, and unload. Returns tokens with timing measurements.
    /// Visible to `CohereRetryHelpers` (same module) for half-decode reuse.
    static func loadAndDecode(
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
        let cappedWindows: Int
        let decodeStart = CFAbsoluteTimeGetCurrent()
        do {
            tokens = try await adapter.transcribe(samples)
            cappedWindows = await (adapter as? CohereAdapter)?.lastCappedWindows ?? 0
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

        return DecodeResult(
            tokens: tokens, loadSeconds: loadSeconds,
            decodeSeconds: decodeSeconds, cappedWindows: cappedWindows
        )
    }

    /// Handle Cohere-specific post-decode retries: loop-guard split-and-re-decode
    /// and capped-window re-decode-as-two-halves (functional spec §4.4).
    private static func handleCohereRetries(
        tokens: [FluidToken],
        cappedWindows: Int,
        samples: [Float],
        model: FluidModel
    ) async throws -> (tokens: [FluidToken], cappedWindows: Int) {
        let words = FluidWordBuilder.words(from: tokens)
        let wordTexts = words.map(\.text)
        let loops = CohereLoopGuard.detectLoops(in: wordTexts)

        // Split-and-re-decode on detected loop
        if !loops.isEmpty {
            if let result = try await CohereRetryHelpers.retryLoop(
                loops: loops, words: words, samples: samples, model: model
            ) {
                return result
            }
        }

        // Capped-window re-decode-as-two-halves
        if cappedWindows > 0 {
            if let result = try await CohereRetryHelpers.retryCappedWindows(
                tokens: tokens, cappedWindows: cappedWindows,
                hasLoop: !loops.isEmpty, samples: samples, model: model
            ) {
                return result
            }
        }

        return (tokens, cappedWindows)
    }

    // swiftlint:disable function_parameter_count

    /// Build words, detect language, optionally boost vocabulary, and assemble
    /// the final transcript.
    @_spi(STTLab)
    public static func assembleTranscript(
        tokens: [FluidToken],
        samples: [Float],
        vocabulary: [String],
        gate: FluidVocabularyBooster.Gate = .production,
        model: FluidModel,
        loadSeconds: Double,
        decodeSeconds: Double,
        status: @escaping @Sendable (String) -> Void
    ) async -> FluidTranscript {
        // swiftlint:enable function_parameter_count
        var words = FluidWordBuilder.words(from: tokens)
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

        // Vocabulary boosting: Parakeet only, English only, non-empty vocabulary.
        var vocabularyApplied: Bool?
        var boostDecisions: [FluidVocabularyBooster.Decision] = []
        var boostWindows = 0
        var boostRescoreSeconds = 0.0
        if model.supportsVocabularyBoosting {
            let terms = FluidVocabularyBooster.filterTerms(vocabulary)
            if terms.isEmpty || langCode != "en" {
                if langCode != "en", !vocabulary.isEmpty {
                    log.info("Vocabulary boosting skipped: language is \(langCode), not English")
                }
                vocabularyApplied = false
            } else if let ctc = await FluidModelStore.loadBoostingModels(model, status: status) {
                let out = await FluidVocabularyBooster.boost(
                    words: words, samples: samples, terms: terms,
                    ctcModels: ctc, gate: gate
                )
                words = out.words
                vocabularyApplied = out.applied
                boostDecisions = out.decisions
                boostWindows = out.windows
                boostRescoreSeconds = out.rescoreSeconds
            } else {
                // CTC unavailable: log, continue without vocabulary.
                log.warning("CTC boosting model unavailable, continuing without vocabulary")
                vocabularyApplied = false
            }
        }
        // For non-boosting models (Cohere), vocabularyApplied stays nil.

        return FluidTranscript(
            tokens: tokens,
            words: words,
            language: langCode,
            languageConfidence: langConfidence,
            loadSeconds: loadSeconds,
            decodeSeconds: decodeSeconds,
            vocabularyApplied: vocabularyApplied,
            boostDecisions: boostDecisions,
            boostWindows: boostWindows,
            boostRescoreSeconds: boostRescoreSeconds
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

// MARK: - Cohere retry helpers (extracted for lint body-length)

/// Closure type for decoding a half of the audio. Returns tokens and capped-window
/// count. The `timeOffset` lets the caller shift token times to absolute position.
/// Production code uses `CohereRetryHelpers.liveDecodeHalf`; tests inject a mock.
typealias DecodeHalfFn = (
    _ samples: [Float], _ timeOffset: Double
) async throws -> (tokens: [FluidToken], cappedWindows: Int)

/// Helpers for Cohere loop-guard split-and-re-decode and capped-window
/// re-decode-as-two-halves (functional spec §4.4).
enum CohereRetryHelpers {
    private static let log = Logger(
        subsystem: "net.scosman.biscotti",
        category: "CohereRetry"
    )

    /// Production decode-half: loads a fresh Cohere adapter, runs `FluidSTT.loadAndDecode`,
    /// and shifts token times by the given offset. Reuses the main path (which includes
    /// empty-tokens check, timing logs, and proper cancellation propagation).
    static func liveDecodeHalf(
        model: FluidModel
    ) -> DecodeHalfFn {
        { samples, timeOffset in
            let adapter = CohereAdapter()
            let result = try await FluidSTT.loadAndDecode(
                adapter: adapter, model: model, samples: samples
            )
            let adjusted = result.tokens.map { tok in
                FluidToken(
                    text: tok.text,
                    start: tok.start + timeOffset,
                    end: tok.end + timeOffset,
                    confidence: tok.confidence
                )
            }
            return (adjusted, result.cappedWindows)
        }
    }

    /// Split audio at the first loop's midpoint, re-decode both halves,
    /// and return the combined result if the loop is resolved.
    /// Rethrows `CancellationError` (architecture §6 / A9).
    static func retryLoop(
        loops: [CohereLoopGuard.Loop],
        words: [FluidWord],
        samples: [Float],
        model: FluidModel,
        decodeHalf: DecodeHalfFn? = nil
    ) async throws -> (tokens: [FluidToken], cappedWindows: Int)? {
        log.warning(
            "Cohere loop guard: \(loops.count) loop(s) detected, attempting split-and-re-decode"
        )
        let decode = decodeHalf ?? liveDecodeHalf(model: model)
        let loop = loops[0]
        let loopStartWord = words[loop.startIndex]
        let loopEndIdx = min(
            loop.startIndex + loop.runLength * loop.repetitions - 1,
            words.count - 1
        )
        let loopEndWord = words[loopEndIdx]
        let splitTime = (loopStartWord.start + loopEndWord.end) / 2.0
        let splitSample = Int(splitTime * 16000.0)

        guard splitSample > 0, splitSample < samples.count else { return nil }
        do {
            try Task.checkCancellation()
            let firstHalf = Array(samples[0 ..< splitSample])
            let secondHalf = Array(samples[splitSample...])
            let (tokA, capA) = try await decode(firstHalf, 0)
            let (tokB, capB) = try await decode(secondHalf, splitTime)
            let combined = tokA + tokB
            let combinedTexts = FluidWordBuilder.words(from: combined).map(\.text)
            if !CohereLoopGuard.hasLoop(in: combinedTexts) {
                log.info("Cohere loop guard: split-and-re-decode resolved the loop")
                return (combined, capA + capB)
            }
            log.warning("Cohere loop guard: split still loops, keeping original")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled { throw CancellationError() }
            log.warning("Cohere loop guard: split failed (\(error.localizedDescription))")
        }
        return nil
    }

    /// Split audio at the midpoint, re-decode both halves, and return
    /// the combined result if it has more words and no loop.
    ///
    /// **Whole-file bisect fallback:** FluidAudio's `cappedWindows` is a plain
    /// count — it exposes no window boundary positions or sample ranges. The only
    /// option is to split the full audio at `samples.count / 2`. This costs a
    /// full second decode of the entire file, but capped windows are rare (observed
    /// on < 5 % of Cohere runs in Phase 5 hardware testing).
    ///
    /// Rethrows `CancellationError` (architecture §6 / A9).
    static func retryCappedWindows(
        tokens: [FluidToken],
        cappedWindows: Int,
        hasLoop: Bool,
        samples: [Float],
        model: FluidModel,
        decodeHalf: DecodeHalfFn? = nil
    ) async throws -> (tokens: [FluidToken], cappedWindows: Int)? {
        log.warning(
            "Cohere: \(cappedWindows) capped window(s), re-decoding as two halves"
        )
        let decode = decodeHalf ?? liveDecodeHalf(model: model)
        let midSample = samples.count / 2
        guard midSample > 0 else { return nil }
        do {
            try Task.checkCancellation()
            let firstHalf = Array(samples[0 ..< midSample])
            let secondHalf = Array(samples[midSample...])
            let midTime = Double(midSample) / 16000.0
            let (tokA, capA) = try await decode(firstHalf, 0)
            let (tokB, capB) = try await decode(secondHalf, midTime)
            let combined = tokA + tokB
            let combinedWords = FluidWordBuilder.words(from: combined)
            let originalWords = FluidWordBuilder.words(from: tokens)
            let combinedHasLoop = CohereLoopGuard.hasLoop(in: combinedWords.map(\.text))

            // Accept the re-decode if it has no loop and at least as many words.
            // When the original had no loop either, require strictly more words
            // (a same-count re-decode with no quality gain is not worth keeping).
            if !combinedHasLoop {
                let minCount = hasLoop ? originalWords.count : originalWords.count + 1
                if combinedWords.count >= minCount {
                    log.info(
                        "Cohere: capped re-decode produced \(combinedWords.count) words (was \(originalWords.count))"
                    )
                    return (combined, capA + capB)
                }
            }
            log.info("Cohere: capped re-decode not better, keeping original")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled { throw CancellationError() }
            log.warning("Cohere: capped re-decode failed (\(error.localizedDescription))")
        }
        return nil
    }
}
