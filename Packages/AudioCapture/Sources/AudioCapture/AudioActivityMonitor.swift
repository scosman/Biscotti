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
    private var pollTask: Task<Void, Never>?
    private var lastSnapshot: [AudioProcess] = []

    /// How often the process list is re-read regardless of
    /// Core Audio's notifications, and how long to wait before registering
    /// them again after they failed or stopped.
    private let pollInterval: Duration
    private let retryDelay: Duration

    // MARK: - Init

    /// Creates a monitor with an injected activity source.
    ///
    /// For production use, prefer `AudioActivityMonitor.live()` which
    /// wires the real Core Audio implementation.
    public init(
        source: some ProcessActivitySource,
        pollInterval: Duration = .seconds(5),
        retryDelay: Duration = .seconds(10)
    ) {
        self.source = source
        self.pollInterval = pollInterval
        self.retryDelay = retryDelay
    }

    /// Stops the notification and timer loops when the monitor goes away;
    /// cancelling ends the notification stream, which removes its
    /// listeners without waiting for another event.
    deinit {
        monitoringTask?.cancel()
        pollTask?.cancel()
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

    // MARK: - Internal

    /// Core Audio's notifications are the fast path, but they can stop for
    /// good: registering them fails when the app starts before coreaudiod is
    /// ready (launch at login, right after boot), and a coreaudiod restart
    /// drops them. Either way no meeting was detected until the app was
    /// relaunched. So the notifications are registered again whenever their
    /// stream ends, and the process list is also re-read on a timer;
    /// unchanged snapshots are not emitted.
    private func startMonitoring() {
        let source = source
        let retryDelay = retryDelay
        monitoringTask = Task { [weak self] in
            while !Task.isCancelled {
                for await _ in source.processChanges() {
                    guard !Task.isCancelled, let self else { return }
                    await handleChange()
                }
                guard !Task.isCancelled, self != nil else { return }
                logger.error("Audio process notifications stopped; registering them again")
                try? await Task.sleep(for: retryDelay)
            }
        }
        let pollInterval = pollInterval
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: pollInterval)
                guard !Task.isCancelled, let self else { return }
                await handleChange()
            }
        }
    }

    private func handleChange() {
        let snapshot = source.currentProcesses()
        guard snapshot != lastSnapshot else { return }
        lastSnapshot = snapshot
        for (_, continuation) in continuations {
            continuation.yield(snapshot)
        }
    }

    private func removeContinuation(id: UUID) {
        continuations.removeValue(forKey: id)
        if continuations.isEmpty {
            monitoringTask?.cancel()
            monitoringTask = nil
            pollTask?.cancel()
            pollTask = nil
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
