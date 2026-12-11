/// The testable seam for transcription workers.
///
/// Both the in-process engine and the future XPC-hosted worker implement this
/// protocol. All inputs are transport-friendly (paths/strings) and the output
/// is the Codable `TranscriptResult`, so it can cross a process boundary as JSON.
public protocol TranscriptionEngine: Sendable {
    /// Download models if not already cached, repairing a partial download
    /// left by an interrupted one and letting the SDK fetch upstream model
    /// updates (see `ModelCache`). Run it before processing: the load path
    /// only reads models that are already on disk.
    ///
    /// The `status` callback receives a human-readable message for each
    /// component that really downloads (e.g. "Downloading speech-to-text
    /// model"): at once for a missing or partial model, and for a complete one
    /// only if its update check starts transferring files. An update check
    /// that finds nothing new reports nothing. The `progress` callback
    /// receives an overall mapped fraction in [0, 1] during Fluid model
    /// downloads (Cohere, Parakeet). The fraction is mapped from FluidAudio's
    /// per-call signals into one monotonic 0→1 value per engine download (not
    /// raw byte counts). Whisper and Speaker ID downloads do not report
    /// numeric progress.
    ///
    /// - Parameters:
    ///   - components: Which model components to download. Defaults to all.
    ///   - status: Status callback for download stages.
    ///   - progress: Optional callback receiving overall download fraction in
    ///     [0, 1]. `nil` disables numeric progress reporting.
    /// - Throws: `TranscriptionError.insufficientDisk` or `.downloadFailed`, or
    ///   `CancellationError` if the calling task is cancelled.
    func ensureModelsDownloaded(
        components: Set<ModelComponent>,
        status: @escaping @Sendable (String) -> Void,
        progress: (@Sendable (Double) -> Void)?
    ) async throws

    /// Process audio files and return a diarized transcript.
    ///
    /// At least one path is required; a nil path means that stream was not
    /// recorded. The engine merges any non-nil streams to mono 16 kHz in
    /// memory before running STT + diarization.
    ///
    /// - Parameters:
    ///   - micPath: Path to the mic audio file, or nil if not recorded.
    ///   - systemPath: Path to the system audio file, or nil if not recorded.
    ///   - customVocabulary: Custom vocabulary terms forwarded to engines that
    ///     support boosting. Whisper uses prompt tokens; Parakeet uses CTC
    ///     vocabulary boosting with a two-tier gate
    ///     (specs/projects/parakeet_vocab/).
    ///   - config: Per-call engine and locale. The engine's default when nil.
    /// - Throws: `TranscriptionError.invalidInput` if audio files are
    ///   empty/unreadable or both paths are nil.
    func processAudio(
        micPath: String?,
        systemPath: String?,
        customVocabulary: [String],
        config: TranscriptionConfig
    ) async throws -> TranscriptResult

    /// Explicitly unload all models from memory. The engine remains usable;
    /// models will be re-loaded on the next call.
    func unloadModels() async

    /// Returns `true` when the requested model components are present on disk
    /// and do NOT need to be downloaded.
    ///
    /// This is a **read-only** probe -- it must not download, load, or
    /// otherwise mutate model state.
    func modelsPresent(components: Set<ModelComponent>) async -> Bool

    /// Delete specific model components from disk.
    ///
    /// Unloads first so the worker releases files, then removes the component
    /// directories. Apple assets are system-managed and cannot be deleted here.
    func deleteModels(_ components: Set<ModelComponent>) async throws

    /// The current model lifecycle status.
    func status() async -> ModelStatus
}
