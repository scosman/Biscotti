import Foundation
import Transcription

/// Seam over `Transcription.Transcriber` so `TranscriptionService` can be
/// tested with a fake engine (no real CoreML, no XPC, no hardware).
///
/// The protocol consumes `TranscriptResult` directly -- it is a lightweight
/// `Sendable` value type already designed for cross-module use.
public protocol Transcribing: Sendable {
    /// Download models if not already cached. The `status` callback receives
    /// human-readable messages (e.g. "Downloading speech-to-text model").
    /// The `progress` callback receives a mapped download fraction
    /// in [0, 1] (phase-weighted across FluidAudio's multi-call
    /// download/compile sequence, not a raw byte count) during Fluid
    /// model downloads (Cohere, Parakeet).
    func ensureModelsDownloaded(
        _ components: Set<ModelComponent>,
        status: (@Sendable (String) -> Void)?,
        progress: (@Sendable (Double) -> Void)?
    ) async throws

    /// Run STT + diarization on audio files. At least one of mic/system
    /// must be non-nil.
    func processAudio(
        mic: URL?,
        system: URL?,
        customVocabulary: [String],
        config: TranscriptionConfig
    ) async throws -> TranscriptResult

    /// Returns `true` when the given model components are already present on
    /// disk (no download needed). This is a read-only probe -- it must not
    /// download, load, or mutate any engine state.
    func modelsPresent(_ components: Set<ModelComponent>) async -> Bool

    /// Delete the specified model components from disk.
    func deleteModels(_ components: Set<ModelComponent>) async throws

    /// Release the transcription worker and its resources. For XPC-backed
    /// implementations this tears down the connection so the heavyweight
    /// worker process can exit. The engine remains usable; subsequent calls
    /// will transparently reconnect.
    func shutdown() async
}

public extension Transcribing {
    /// Convenience overload that omits the progress callback.
    func ensureModelsDownloaded(
        _ components: Set<ModelComponent>,
        status: (@Sendable (String) -> Void)?
    ) async throws {
        try await ensureModelsDownloaded(components, status: status, progress: nil)
    }
}

@_exported import enum Transcription.AppleSpeechAvailability
@_exported import enum Transcription.ModelComponent
@_exported import enum Transcription.SpeechEngine
@_exported import struct Transcription.TranscriptionConfig
@_exported import struct Transcription.TranscriptionMethod

// Re-export Transcription types so downstream modules (AppCore, UI) can use
// them without importing Transcription directly.
@_exported import struct Transcription.TranscriptResult
@_exported import struct Transcription.TranscriptSegment
@_exported import struct Transcription.TranscriptWord
