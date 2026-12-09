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
/// be tested with synthetic inputs (no live Core Audio required).
public actor AudioActivityMonitor {
    // MARK: - Dependencies

    private let source: any ProcessActivitySource

    // MARK: - State

    private var continuations: [UUID: AsyncStream<[AudioProcess]>.Continuation] = [:]
    private var monitoringTask: Task<Void, Never>?
    private var lastSnapshot: [AudioProcess] = []

    /// How long to wait before registering Core Audio's notifications again
    /// after they failed or stopped. Doubles after each registration that
    /// fails, up to `maxRetryDelay`; a registration that works resets it.
    private let retryDelay: Duration
    private let maxRetryDelay: Duration

    // MARK: - Init

    /// Creates a monitor with an injected activity source.
    ///
    /// For production use, prefer `AudioActivityMonitor.live()` which
    /// wires the real Core Audio implementation.
    public init(
        source: some ProcessActivitySource,
        retryDelay: Duration = .seconds(15),
        maxRetryDelay: Duration = .seconds(600)
    ) {
        self.source = source
        self.retryDelay = retryDelay
        self.maxRetryDelay = maxRetryDelay
    }

    /// Stops the notification loop when the monitor goes away; cancelling
    /// ends the notification stream, which removes its listeners without
    /// waiting for another event.
    deinit {
        monitoringTask?.cancel()
    }

    // MARK: - Public API

    /// Returns an async stream of `[AudioProcess]` snapshots.
    ///
    /// The stream emits the current snapshot immediately, then emits
    /// updated snapshots whenever the process list or running state
    /// changes. Multiple consumers can call this; each gets its own stream.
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

    /// Core Audio's notifications can stop for good: registering
    /// them fails when the app starts before coreaudiod is ready (launch at
    /// login, right after boot), and a coreaudiod restart drops them (the
    /// source then ends its stream). Either way no meeting was detected until
    /// the app was relaunched. So whenever the stream ends, the notifications
    /// are registered again after `retryDelay`, backing off while they keep
    /// failing. There is no polling: if coreaudiod stays down, detection waits.
    private func startMonitoring() {
        let source = source
        let first = retryDelay
        let maximum = maxRetryDelay
        monitoringTask = Task { [weak self] in
            var delay = first
            while !Task.isCancelled {
                var delivered = false
                for await _ in source.processChanges() {
                    guard !Task.isCancelled, let self else { return }
                    delivered = true
                    await handleChange()
                }
                guard !Task.isCancelled, self != nil else { return }
                delay = Self.nextRetryDelay(after: delay, delivered: delivered, first: first, maximum: maximum)
                logger.error("Audio process notifications stopped; registering them again in \(delay, privacy: .public)")
                try? await Task.sleep(for: delay)
            }
        }
    }

    /// The wait before the next registration. A registration that delivered
    /// anything worked, so the wait starts over; one that ended without
    /// delivering anything failed, so the wait doubles (up to `maximum`).
    /// The first retry waits `first`.
    static func nextRetryDelay(after previous: Duration, delivered: Bool, first: Duration, maximum: Duration) -> Duration {
        guard !delivered, previous >= first else { return first }
        return min(previous * 2, maximum)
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
