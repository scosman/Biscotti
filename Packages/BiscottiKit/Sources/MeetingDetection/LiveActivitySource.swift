import AudioCapture

/// Production `ActivitySource` wrapping `AudioActivityMonitor.live()`.
///
/// The monitor is an actor, so `activityStream()` requires `await`.
/// This adapter bridges the async actor call into a synchronous
/// `AsyncStream` return by spawning a relay task internally.
public struct LiveActivitySource: ActivitySource, Sendable {
    private let monitor = AudioActivityMonitor.live()

    public init() {}

    public func activityStream() -> AsyncStream<[AudioProcess]> {
        let monitor = monitor
        return AsyncStream { continuation in
            let task = Task {
                let stream = await monitor.activityStream()
                for await snapshot in stream {
                    guard !Task.isCancelled else { break }
                    continuation.yield(snapshot)
                }
                continuation.finish()
            }

            continuation.onTermination = { @Sendable _ in
                task.cancel()
            }
        }
    }

    public func currentSnapshot() async -> [AudioProcess] {
        await monitor.currentSnapshot()
    }
}
