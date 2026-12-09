import AVFoundation
import Testing
import Transcription

// MARK: - Tag + gate

extension Tag {
    @Tag static var aiModel: Self
}

/// Gate for AI model tests. Only enabled when `BISCOTTI_RUN_AI_TESTS=1`.
/// Under plain `make test` the env var is unset, so these tests are skipped
/// (no model download, no inference).
enum AITestGate {
    static var isEnabled: Bool {
        ProcessInfo.processInfo.environment["BISCOTTI_RUN_AI_TESTS"] == "1"
    }
}

// MARK: - Audio duration helper

/// Returns the duration of an audio file in seconds, for the no-hallucination check.
private func audioDuration(_ url: URL) throws -> TimeInterval {
    let file = try AVAudioFile(forReading: url)
    let frames = AVAudioFrameCount(file.length)
    let sampleRate = file.processingFormat.sampleRate
    guard sampleRate > 0 else {
        throw AudioDurationError.invalidSampleRate
    }
    return Double(frames) / sampleRate
}

private enum AudioDurationError: Error, CustomStringConvertible {
    case invalidSampleRate

    var description: String {
        "Audio file has invalid sample rate (0)"
    }
}

// MARK: - AI model tests

/// Each test calls `ensureModelsDownloaded` before `processAudio`: loading is
/// read-only and never downloads, so the models must be in the shared cache
/// (`ModelStorage.downloadBase`) first.
///
/// Serialized: the tests download models into that same cache. The model
/// cache's per-component lock keeps two downloads from writing the same file,
/// and serializing also keeps the heavy model loads from running at once.
@Suite("AI model tests", .serialized)
struct AIModelTestSuite {
    @Test(
        "Diarization + transcript accuracy (3-speaker clip)",
        .tags(.aiModel),
        .enabled(if: AITestGate.isEnabled)
    )
    func diarizationAndAccuracy() async throws {
        let mic = try #require(Bundle.module.url(
            forResource: "mic_fixture", withExtension: "wav", subdirectory: "Fixtures"
        ))
        let sys = try #require(Bundle.module.url(
            forResource: "system_fixture", withExtension: "wav", subdirectory: "Fixtures"
        ))

        let transcriber = Transcriber(backend: .inProcess)
        try await transcriber.ensureModelsDownloaded()
        let result = try await transcriber.processAudio(
            mic: mic, system: sys
        )

        // Diarization structure: 5 chunks, 3 speakers, correct interleaving
        let diarEval = DiarizationGroundTruth.evaluate(result)
        #expect(diarEval.passed, "\(diarEval.detail)")

        // Transcript accuracy (speaker-agnostic): full-text Levenshtein within tolerance
        let accEval = TranscriptAccuracyGroundTruth.evaluate(result)
        #expect(accEval.passed, "\(accEval.detail)")

        // No hallucination: no segment endTime exceeds the actual audio duration
        let duration = try audioDuration(mic)
        let maxEnd = result.segments.map(\.endTime).max() ?? 0
        #expect(
            maxEnd <= duration + 0.001,
            "Hallucination detected: segment endTime \(maxEnd) exceeds audio duration \(duration)"
        )
    }

    /// Apple Speech end-to-end test — transcribes the 3-speaker fixture using
    /// the Apple engine and verifies structure: non-empty words with times,
    /// multiple speakers, correct method id and language.
    /// Requires macOS 26+ (Apple Speech is unavailable on older OS).
    @Test(
        "Apple end-to-end 3-speaker",
        .tags(.aiModel),
        .enabled(if: AITestGate.isEnabled)
    )
    func appleEndToEnd3Speaker() async throws {
        // Skip on macOS < 26 where Apple Speech is unavailable.
        guard case .available = AppleSpeechSupport.availability() else {
            return
        }

        let mic = try #require(Bundle.module.url(
            forResource: "mic_fixture", withExtension: "wav", subdirectory: "Fixtures"
        ))
        let sys = try #require(Bundle.module.url(
            forResource: "system_fixture", withExtension: "wav", subdirectory: "Fixtures"
        ))

        // Apple Speech does the STT; only diarization needs a downloaded model.
        let transcriber = Transcriber(backend: .inProcess)
        try await transcriber.ensureModelsDownloaded([.speakerID])
        let result = try await transcriber.processAudio(
            mic: mic, system: sys,
            config: .apple(locale: "en_US")
        )

        // Method and language
        #expect(result.transcriptionMethodId == "apple-v1")
        #expect(result.language == "en_US" || result.language.hasPrefix("en"))

        // Non-empty transcript with words
        #expect(!result.segments.isEmpty, "Apple transcript should have segments")
        let allText = result.segments.map(\.text).joined(separator: " ")
        #expect(!allText.isEmpty, "Apple transcript should have text")

        // Word timings exist
        let words = result.segments.compactMap(\.words).flatMap(\.self)
        #expect(!words.isEmpty, "Apple transcript should have word timings")
        let hasTimedWords = words.contains(where: { $0.startTime > 0 || $0.endTime > 0 })
        #expect(hasTimedWords, "Apple transcript should have timed words")

        // Multiple speakers from diarization
        let speakerIDs = Set(result.segments.map(\.speakerID))
        #expect(speakerIDs.count >= 2, "Expected at least 2 speakers, got \(speakerIDs.count)")

        // No hallucination: no segment endTime exceeds audio duration
        let duration = try audioDuration(mic)
        let maxEnd = result.segments.map(\.endTime).max() ?? 0
        #expect(
            maxEnd <= duration + 0.001,
            "Hallucination: segment endTime \(maxEnd) exceeds audio duration \(duration)"
        )
    }

    /// Custom-vocab test — verifies promptTokens vocabulary biasing produces a
    /// transcript that contains the expected domain terms. Previously disabled
    /// because WhisperKit's promptTokens blanked the transcript (Gotcha #16);
    /// fixed in argmax-oss-swift v1.1.0 (PR #514).
    @Test(
        "Custom-vocab word match",
        .tags(.aiModel),
        .enabled(if: AITestGate.isEnabled)
    )
    func customVocabWordMatch() async throws {
        let clip = try #require(Bundle.module.url(
            forResource: "custom_vocab_test", withExtension: "aac", subdirectory: "Fixtures"
        ))

        let transcriber = Transcriber(backend: .inProcess)
        try await transcriber.ensureModelsDownloaded()
        let result = try await transcriber.processAudio(
            mic: clip, system: clip, customVocabulary: GroundTruth.vocabTerms
        )

        let eval = VocabGroundTruth.evaluate(result)
        #expect(eval.passed, "\(eval.detail)")
    }
}
