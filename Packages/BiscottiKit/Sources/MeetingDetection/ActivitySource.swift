import AudioCapture

/// Seam over `AudioCapture.AudioActivityMonitor` that provides a stream
/// of audio-process snapshots.
///
/// Production code uses `LiveActivitySource`; tests inject a fake that
/// yields scripted snapshots on demand.
public protocol ActivitySource: Sendable {
    /// Returns an async stream of audio-process snapshots. Each element is
    /// the complete set of currently-active audio processes.
    func activityStream() -> AsyncStream<[AudioProcess]>

    /// Reads the current set of audio processes now, without waiting for
    /// a change notification. Used to actively confirm state that the
    /// notification stream can miss.
    func currentSnapshot() async -> [AudioProcess]
}
