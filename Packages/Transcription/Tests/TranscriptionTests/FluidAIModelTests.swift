import Foundation
import Testing
@_spi(STTLab) @testable import Transcription

/// AI tests for Fluid engine models. Each catalog model runs end to end on
/// the 3-speaker fixture through `InProcessTranscriptionEngine`, verifying:
/// non-empty words with timings, speakers assigned, language "en", and no
/// hallucination past audio duration.
///
/// Gated by `BISCOTTI_RUN_AI_TESTS=1` (same as the Whisper AI tests).
/// A missing model skips its parameterized case; `allCatalogModelsOnDisk`
/// fails once listing every missing model with download instructions
/// (same pattern as the LLM suites).
@Suite("Fluid AI model tests", .serialized)
struct FluidAIModelTestSuite {
    @Test(
        "All Fluid catalog models on disk",
        .tags(.aiModel),
        .enabled(if: AITestGate.isEnabled)
    )
    func allCatalogModelsOnDisk() {
        let missing = FluidModelCatalog.all.filter { !FluidModelStore.isPresent($0) }
        guard !missing.isEmpty else { return }
        let details = missing.map { model in
            "- \(model.id): not on disk. Download it first via the Biscotti app or STTLab CLI."
        }.joined(separator: "\n")
        Issue.record("""
        \(missing.count) Fluid catalog model(s) not on disk, so their AI tests were skipped. \
        test-ai must cover every model in FluidModelCatalog.all:
        \(details)
        """)
    }

    @Test(
        "Fluid end-to-end: each catalog model on 3-speaker fixture",
        .tags(.aiModel),
        .enabled(if: AITestGate.isEnabled),
        arguments: FluidModelCatalog.all
    )
    func fluidEndToEnd(model: FluidModel) async throws {
        // Skip when model is not on disk (allCatalogModelsOnDisk records the failure).
        guard FluidModelStore.isPresent(model) else {
            print("[AI tests] SKIPPED \(model.id): not on disk")
            return
        }

        let mic = try #require(Bundle.module.url(
            forResource: "mic_fixture", withExtension: "wav", subdirectory: "Fixtures"
        ))
        let sys = try #require(Bundle.module.url(
            forResource: "system_fixture", withExtension: "wav", subdirectory: "Fixtures"
        ))

        let config = TranscriptionConfig(
            method: TranscriptionMethod(id: model.id), locale: nil
        )
        let result = try await Transcriber(backend: .inProcess).processAudio(
            mic: mic, system: sys, config: config
        )

        // Method id
        #expect(
            result.transcriptionMethodId == model.id,
            "Expected method id '\(model.id)', got '\(result.transcriptionMethodId)'"
        )

        // Non-empty transcript with segments
        #expect(!result.segments.isEmpty, "Fluid transcript (\(model.id)) should have segments")
        let allText = result.segments.map(\.text).joined(separator: " ")
        #expect(!allText.isEmpty, "Fluid transcript (\(model.id)) should have text")

        // Word timings exist
        let words = result.segments.compactMap(\.words).flatMap(\.self)
        #expect(!words.isEmpty, "Fluid transcript (\(model.id)) should have word timings")
        let hasTimedWords = words.contains(where: { $0.startTime > 0 || $0.endTime > 0 })
        #expect(hasTimedWords, "Fluid transcript (\(model.id)) should have timed words")

        // Multiple speakers from diarization
        let speakerIDs = Set(result.segments.map(\.speakerID))
        #expect(speakerIDs.count >= 2, "Fluid (\(model.id)): expected at least 2 speakers, got \(speakerIDs.count)")

        // Language label is English
        #expect(
            result.language == "en" || result.language.hasPrefix("en"),
            "Fluid (\(model.id)): expected language 'en', got '\(result.language)'"
        )

        // No hallucination: no segment endTime exceeds audio duration
        let duration = try TestAudioHelpers.audioDuration(mic)
        let maxEnd = result.segments.map(\.endTime).max() ?? 0
        #expect(
            maxEnd <= duration + 0.001,
            "Fluid (\(model.id)): hallucination: segment endTime \(maxEnd) exceeds audio duration \(duration)"
        )
    }
}
