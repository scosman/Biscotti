import Foundation
import os.log
import SpeakerKit

/// Runs speaker diarization without speech-to-text, for voiceprint backfill.
///
/// Used only by `voiceprint-cli backfill`. The app's transcription path goes
/// through ``InProcessTranscriptionEngine`` (which runs STT + diarization)
/// or ``XPCEngineAdapter``, so this actor is not wired into the XPC protocol.
///
/// Unlike the engine, it does not serialize ``ensureModelsDownloaded()``
/// against ``analyze(micPath:systemPath:)``: its one caller runs them one
/// after the other. Downloads still hold ``ModelCache``'s cross-process lock.
public actor SpeakerAnalyzer {
    private static let log = Logger(
        subsystem: "net.scosman.biscotti",
        category: "SpeakerAnalyzer"
    )

    private let modelCache: ModelCache
    private var speakerKit: SpeakerKit?

    /// Set when a download replaced the model files; the next ``analyze``
    /// loads again. Not unloaded at download time, so an analysis in
    /// progress keeps its instance.
    private(set) var isStale = false

    public init() {
        self.init(modelCache: .live())
    }

    /// Internal init for testing with an injected model cache (file listing
    /// + SDK download seams).
    init(modelCache: ModelCache) {
        self.modelCache = modelCache
    }

    /// Downloads SpeakerKit models into ``ModelStorage`` if missing, repairing
    /// a partial download the same way the transcription engine does (see
    /// ``ModelCache``). The only place this actor downloads: ``analyze``
    /// loads read-only.
    ///
    /// - Throws: ``TranscriptionError``, or `CancellationError` if cancelled.
    public func ensureModelsDownloaded() async throws {
        Self.log.info("SpeakerAnalyzer: ensuring SpeakerKit models")
        do {
            if try await modelCache.ensureDownloaded(.speakerID).replacedFiles {
                isStale = true
            }
        } catch {
            throw ModelCache.DownloadFailure(error, source: .speakerID).error
        }
        Self.log.info("SpeakerAnalyzer: models ready")
    }

    /// Run diarization on audio and return embedding sets and speech
    /// durations without running STT. At least one path must be non-nil.
    /// Call ``ensureModelsDownloaded()`` first.
    public func analyze(micPath: String?, systemPath: String?) async throws -> SpeakerAnalysis {
        let mergeResult = try AudioLoading.loadAndMerge(
            micPath: micPath, systemPath: systemPath
        )

        if isStale {
            isStale = false
            await unload()
        }
        if speakerKit == nil {
            // Read-only: loads the models now, with no download, network or cache writes.
            speakerKit = try await SpeakerKit(SpeakerKitConfigFactory.forLoading(
                modelFolder: modelCache.componentDirectory(.speakerID),
                downloadBase: modelCache.downloadBase
            ))
        } else {
            try await speakerKit?.ensureModelsLoaded()
        }

        guard let speaker = speakerKit else {
            throw TranscriptionError.modelLoadFailed("SpeakerKit is nil after loading")
        }

        let diarization = try await speaker.diarize(
            audioArray: mergeResult.samples,
            options: DiarizationSettings.options
        )

        let spans = SpeakerDurations.spans(from: diarization)

        return SpeakerAnalysis(
            embeddingSets: EmbeddingSetBuilder.build(from: diarization),
            speakerSpeechDurations: SpeakerDurations.compute(spans),
            spans: spans
        )
    }

    /// Unload SpeakerKit models to free memory.
    public func unload() async {
        await speakerKit?.unloadModels()
        speakerKit = nil
    }
}

/// The result of a diarization-only analysis.
public struct SpeakerAnalysis: Sendable, Equatable {
    /// Per-kind centroid embedding sets.
    public let embeddingSets: [SpeakerEmbeddingSet]

    /// Total speaking time per diarization speaker.
    public let speakerSpeechDurations: [Int: TimeInterval]

    /// Individual diarized time spans, for speaker-mapping in backfill.
    public let spans: [DiarizedSpan]

    public init(
        embeddingSets: [SpeakerEmbeddingSet],
        speakerSpeechDurations: [Int: TimeInterval],
        spans: [DiarizedSpan]
    ) {
        self.embeddingSets = embeddingSets
        self.speakerSpeechDurations = speakerSpeechDurations
        self.spans = spans
    }
}
