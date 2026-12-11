import CoreAudio
import Foundation
import os

private let logger = Logger(subsystem: "net.scosman.biscotti.audiocapture", category: "AudioActivityMonitor")

/// Monitors audio process activity and emits snapshots via `AsyncStream`.
///
/// Each call to `activityStream()` returns an independent stream that
/// receives `[AudioProcess]` snapshots whenever the set of audio-using
/// processes or their running state changes. The initial snapshot is
/// emitted immediately on subscription.
///
/// Built on a `ProcessActivitySource` seam so the monitoring logic can
/// be tested with synthetic inputs (no live Core Audio required). When the
/// source's notifications stop, the monitor registers them again, so the
/// consumer streams keep going.
public actor AudioActivityMonitor {
    /// The wait before registering again after a registration that worked
    /// (delivered changes) stopped, e.g. because coreaudiod restarted.
    private static let initialRetryDelay: Duration = .seconds(15)

    /// The longest wait between registrations while they keep failing.
    private static let maxRetryDelay: Duration = .seconds(600)

    // MARK: - Dependencies

    private let source: any ProcessActivitySource
    private let sleepBeforeRetry: @Sendable (Duration) async throws -> Void

    // MARK: - State

    private var continuations: [UUID: AsyncStream<[AudioProcess]>.Continuation] = [:]
    private var monitoringTask: Task<Void, Never>?
    private var lastSnapshot: [AudioProcess] = []

    // MARK: - Init

    /// Creates a monitor with an injected activity source.
    ///
    /// For production use, prefer `AudioActivityMonitor.live()` which
    /// wires the real Core Audio implementation.
    public init(source: some ProcessActivitySource) {
        self.init(source: source, sleepBeforeRetry: { try await Task.sleep(for: $0) })
    }

    /// Test seam: `sleepBeforeRetry` stands in for `Task.sleep` in the waits
    /// between registrations. It must throw when its task is cancelled.
    init(
        source: some ProcessActivitySource,
        sleepBeforeRetry: @escaping @Sendable (Duration) async throws -> Void
    ) {
        self.source = source
        self.sleepBeforeRetry = sleepBeforeRetry
    }

    /// Releasing the monitor stops the notification loop, which ends the
    /// source's stream and so removes its listeners, and ends every
    /// consumer's stream.
    deinit {
        monitoringTask?.cancel()
        for continuation in continuations.values {
            continuation.finish()
        }
    }

    // MARK: - Public API

    /// Returns an async stream of `[AudioProcess]` snapshots.
    ///
    /// The stream emits the current snapshot immediately, then emits
    /// updated snapshots whenever the process list or running state
    /// changes. Multiple consumers can call this; each gets its own stream.
    ///
    /// The stream does not end when Core Audio's notifications stop: the
    /// monitor registers them again and the stream carries on. It ends only
    /// when the consumer stops iterating or the monitor is released.
    public func activityStream() -> AsyncStream<[AudioProcess]> {
        let id = UUID()
        return AsyncStream { continuation in
            self.continuations[id] = continuation

            // Emit current snapshot immediately.
            let snapshot = self.source.currentProcesses()
            self.lastSnapshot = snapshot
            continuation.yield(snapshot)

            // Start monitoring if this is the first consumer.
            if self.monitoringTask == nil {
                self.startMonitoring()
            }

            continuation.onTermination = { @Sendable [weak self] _ in
                Task { [weak self] in
                    await self?.removeContinuation(id: id)
                }
            }
        }
    }

    /// Reads the current audio processes now, without waiting for a
    /// change notification. Core Audio does not notify every change
    /// (e.g. a process that starts input while its IO already runs), so
    /// consumers that must not miss one call this to check actively.
    /// Does not yield to the streams.
    public func currentSnapshot() -> [AudioProcess] {
        source.currentProcesses()
    }

    // MARK: - Internal

    /// Core Audio's notifications can stop for good. A coreaudiod restart
    /// drops every listener (the source then ends its stream). Registering
    /// can also fail; we suspect this happens at launch at login, right after
    /// boot, but no log has confirmed it. Either way meeting detection used
    /// to stay dead until the app was relaunched. So whenever the stream ends,
    /// the notifications are registered again after a wait, which backs off
    /// while registrations keep failing. There is no polling: if coreaudiod
    /// stays down, detection waits.
    private func startMonitoring() {
        let source = source
        let sleepBeforeRetry = sleepBeforeRetry
        monitoringTask = Task { [weak self] in
            var registration = 0
            var retryDelay = Self.initialRetryDelay
            while true {
                registration += 1
                var delivered = false
                for await _ in source.processChanges() {
                    guard !Task.isCancelled, let self else { return }
                    if !delivered, registration > 1 {
                        logger.notice("Audio process notifications working again (registration \(registration, privacy: .public))")
                    }
                    delivered = true
                    await handleChange()
                }
                guard !Task.isCancelled, self != nil else { return }
                retryDelay = Self.nextRetryDelay(after: retryDelay, delivered: delivered)
                logger.error("Audio process notifications stopped; registering them again in \(retryDelay.components.seconds, privacy: .public) s")
                do {
                    try await sleepBeforeRetry(retryDelay)
                } catch {
                    return
                }
            }
        }
    }

    /// A registration that delivered changes worked, so the wait starts over
    /// at `initialRetryDelay`. One that delivered nothing failed, so the
    /// previous wait doubles, up to `maxRetryDelay`. A registration that fails
    /// from the start is therefore first retried after twice
    /// `initialRetryDelay`.
    private static func nextRetryDelay(after previous: Duration, delivered: Bool) -> Duration {
        delivered ? initialRetryDelay : min(previous * 2, maxRetryDelay)
    }

    private func handleChange() {
        let snapshot = source.currentProcesses()
        guard snapshot != lastSnapshot else { return }
        lastSnapshot = snapshot
        logger.info(
            "Snapshot changed: \(snapshot.count, privacy: .public) processes; mic=\(Self.micSummary(snapshot), privacy: .public)"
        )
        for (_, continuation) in continuations {
            continuation.yield(snapshot)
        }
    }

    /// `[com.google.Chrome pid=123 obj=45]` — the input-running
    /// processes of a snapshot, for log lines.
    static func micSummary(_ snapshot: [AudioProcess]) -> String {
        let entries = snapshot
            .filter(\.isRunningInput)
            .map { "\($0.bundleID ?? "<no bundle ID>") pid=\($0.pid) obj=\($0.id)" }
        return "[" + entries.joined(separator: ", ") + "]"
    }

    private func removeContinuation(id: UUID) {
        continuations.removeValue(forKey: id)
        if continuations.isEmpty {
            monitoringTask?.cancel()
            monitoringTask = nil
        }
    }
}

// MARK: - Live factory

public extension AudioActivityMonitor {
    /// Creates a monitor wired to real Core Audio property listeners.
    ///
    /// Use this for production; use the main `init` with fakes for tests.
    static func live() -> AudioActivityMonitor {
        AudioActivityMonitor(source: LiveProcessActivitySource())
    }
}
