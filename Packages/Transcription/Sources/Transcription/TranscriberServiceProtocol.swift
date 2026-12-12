import Foundation

/// The `@objc` XPC protocol for the transcription worker service.
///
/// All parameters and return values are `@objc`-compatible Foundation types.
/// `TranscriptResult` crosses the boundary as JSON-encoded `Data` (per research section 7).
///
/// The **real** XPC service bundle that conforms to this protocol is built in Stage 4
/// (Phase 4.3). This phase defines the protocol and the client-side adapter.
@objc public protocol TranscriberServiceProtocol {
    /// Process audio files and return a diarized transcript.
    ///
    /// Audio paths, vocabulary, and engine config are bundled into a single
    /// JSON-encoded `Data` parameter (`requestData`) to keep the `@objc`
    /// parameter count manageable. The request shape is defined by
    /// `XPCProcessRequest` (internal to the Transcription package).
    ///
    /// - Parameters:
    ///   - requestData: JSON-encoded `XPCProcessRequest` containing audio
    ///     paths, custom vocabulary, and transcription config.
    ///   - reply: Callback with JSON-encoded `TranscriptResult` data or an error.
    func processAudio(
        requestData: Data,
        reply: @escaping @Sendable (Data?, Error?) -> Void
    )

    /// Download model components if not already cached.
    ///
    /// - Parameters:
    ///   - requestData: JSON-encoded `XPCDownloadRequest` containing the
    ///     components to download. Empty data or decode failure = all components.
    ///   - reply: Callback with nil on success, or an error on failure.
    func ensureModelsDownloaded(
        requestData: Data,
        reply: @escaping @Sendable (Error?) -> Void
    )

    /// Explicitly unload all models from memory.
    func unloadModels(
        reply: @escaping @Sendable () -> Void
    )

    /// Check if the worker is responsive.
    func healthCheck(
        reply: @escaping @Sendable (Bool) -> Void
    )
}

/// The reverse `@objc` XPC protocol: the **client** exports an object conforming
/// to this so the worker can stream download status messages back during
/// `ensureModelsDownloaded`. Without it the worker's status would have nowhere
/// to go (a one-shot reply handler cannot carry intermediate updates).
///
/// The call is fire-and-forget (no reply), so a dropped update during teardown
/// is harmless.
@objc public protocol TranscriberStatusReporting {
    /// Report a human-readable download status message for the current stage.
    func reportDownloadStatus(_ status: String)

    /// Report overall download progress as a mapped fraction in [0, 1].
    ///
    /// Sent alongside `reportDownloadStatus` during Fluid model downloads.
    /// The fraction is an overall estimate (mapped from FluidAudio's per-call
    /// signals, not raw byte counts). The worker throttles calls (>= 1 %
    /// change, monotonic) so the XPC channel is not flooded.
    func reportDownloadProgress(_ fraction: Double)
}
