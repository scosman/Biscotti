import CoreAudio
import Foundation
import os
import Synchronization

private let logger = Logger(subsystem: "net.scosman.biscotti.audiocapture", category: "ProcessActivity")

/// Live process-activity source using Core Audio property listeners.
///
/// Registers a system-level `kAudioHardwarePropertyProcessObjectList` listener
/// and per-process `kAudioProcessPropertyIsRunning`, `IsRunningInput`, and
/// `IsRunningOutput` listeners. All fires yield into a single
/// `AsyncStream<Void>` so the monitor can re-snapshot.
///
/// Per-process listeners are reconciled whenever the process list changes.
/// All listeners are removed on stream termination.
final class LiveProcessActivitySource: ProcessActivitySource, @unchecked Sendable {
    func currentProcesses() -> [AudioProcess] {
        CoreAudioHelpers.allAudioProcesses()
    }

    func processChanges() -> AsyncStream<Void> {
        AsyncStream { continuation in
            let listenerQueue = DispatchQueue(
                label: "net.scosman.biscotti.process-activity",
                qos: .userInitiated
            )

            // Mutable state for per-process listeners, protected by Mutex
            // for Sendable closure capture. Each process has multiple
            // listeners (IsRunning, IsRunningInput, IsRunningOutput).
            let processListeners = Mutex<[AudioObjectID: [CoreAudioHelpers.ProcessPropertyListener]]>([:])

            // Reconcile per-process listeners against the current process list.
            let reconcile: @Sendable (_ trigger: String) -> Void = { trigger in
                Self.reconcileListeners(
                    trigger: trigger,
                    processListeners: processListeners,
                    queue: listenerQueue,
                    continuation: continuation
                )
            }

            // Register the system process list listener.
            let systemListener = CoreAudioHelpers.addProcessListListener(queue: listenerQueue) {
                reconcile("process-list listener")
            }

            guard let systemListener else {
                logger.error("Failed to register process list listener — stream will be empty")
                continuation.finish()
                return
            }

            // A coreaudiod restart drops every listener registered here.
            // Ending the stream lets the monitor register them again.
            let restartListener = CoreAudioHelpers.addSystemListener(
                kAudioHardwarePropertyServiceRestarted, queue: listenerQueue
            ) {
                logger.notice("coreaudiod restarted — ending the stream so listeners are registered again")
                continuation.finish()
            }

            // Initial reconcile to register per-process listeners for existing processes.
            listenerQueue.async {
                reconcile("initial")
            }

            // Cleanup on termination.
            continuation.onTermination = { @Sendable _ in
                processListeners.withLock { listeners in
                    for (_, perProcessListeners) in listeners {
                        for listener in perProcessListeners {
                            CoreAudioHelpers.removeProcessPropertyListener(listener)
                        }
                    }
                    listeners.removeAll()
                }
                CoreAudioHelpers.removeProcessListListener(systemListener)
                if let restartListener {
                    CoreAudioHelpers.removeSystemListener(kAudioHardwarePropertyServiceRestarted, restartListener)
                }
            }
        }
    }

    /// Properties to monitor per process. `IsRunning` fires on any IO
    /// toggle; `IsRunningInput`/`IsRunningOutput` fire specifically when
    /// mic or speaker usage changes (needed because a process already
    /// doing output won't flip `IsRunning` when mic-only toggles).
    private static let monitoredProperties: [AudioObjectPropertySelector] = [
        kAudioProcessPropertyIsRunning,
        kAudioProcessPropertyIsRunningInput,
        kAudioProcessPropertyIsRunningOutput
    ]

    /// Log name for a monitored property selector.
    static func propertyName(_ selector: AudioObjectPropertySelector) -> String {
        switch selector {
        case kAudioProcessPropertyIsRunning: "IsRunning"
        case kAudioProcessPropertyIsRunningInput: "IsRunningInput"
        case kAudioProcessPropertyIsRunningOutput: "IsRunningOutput"
        default: "selector \(selector)"
        }
    }

    /// `[12, 45]` — sorted object IDs for log lines.
    static func idList(_ ids: Set<AudioObjectID>) -> String {
        "[" + ids.sorted().map { String($0) }.joined(separator: ", ") + "]"
    }

    /// Registers one listener per monitored property on `processID`; each
    /// fire yields into `continuation` so the monitor re-snapshots.
    private static func registerListeners(
        processID: AudioObjectID,
        queue: DispatchQueue,
        continuation: AsyncStream<Void>.Continuation
    ) -> [CoreAudioHelpers.ProcessPropertyListener] {
        monitoredProperties.compactMap { property in
            let name = propertyName(property)
            return CoreAudioHelpers.addProcessPropertyListener(
                processID: processID,
                property: property,
                queue: queue,
                handler: {
                    // Per-fire noise: .info (persisted only with `log config`).
                    logger.info("Listener fired: obj=\(processID, privacy: .public) \(name, privacy: .public)")
                    continuation.yield()
                }
            )
        }
    }

    /// Process-list changes are `.notice` (the evidence for a process
    /// being replaced, e.g. on a tab reload); no-op reconciles are `.info`.
    private static func logReconcile(
        trigger: String,
        added: Set<AudioObjectID>,
        removed: Set<AudioObjectID>,
        tracked: Int
    ) {
        if added.isEmpty, removed.isEmpty {
            logger.info("Reconcile (\(trigger, privacy: .public)): no process changes, tracked=\(tracked, privacy: .public)")
        } else {
            logger.notice(
                "Reconcile (\(trigger, privacy: .public)): added=\(idList(added), privacy: .public) removed=\(idList(removed), privacy: .public) tracked=\(tracked, privacy: .public)"
            )
        }
    }

    /// Reconciles per-process property listeners against the current
    /// system process list. Adds listeners for new processes, removes
    /// all listeners for departed ones, then yields into the
    /// continuation so the monitor re-snapshots.
    private static func reconcileListeners(
        trigger: String,
        processListeners: borrowing Mutex<[AudioObjectID: [CoreAudioHelpers.ProcessPropertyListener]]>,
        queue: DispatchQueue,
        continuation: AsyncStream<Void>.Continuation
    ) {
        let currentIDs = Set(
            CoreAudioHelpers.getPropertyArray(
                objectID: AudioObjectID(kAudioObjectSystemObject),
                address: AudioObjectPropertyAddress(
                    mSelector: kAudioHardwarePropertyProcessObjectList,
                    mScope: kAudioObjectPropertyScopeGlobal,
                    mElement: kAudioObjectPropertyElementMain
                ),
                type: AudioObjectID.self
            )
        )

        processListeners.withLock { listeners in
            let trackedIDs = Set(listeners.keys)
            let removedIDs = trackedIDs.subtracting(currentIDs)
            let addedIDs = currentIDs.subtracting(trackedIDs)

            // Remove departed — remove ALL listeners for each process
            for removedID in removedIDs {
                if let removed = listeners.removeValue(forKey: removedID) {
                    for listener in removed {
                        CoreAudioHelpers.removeProcessPropertyListener(listener)
                    }
                }
            }

            // Add new — register a listener for each monitored property
            for newID in addedIDs {
                let registered = registerListeners(processID: newID, queue: queue, continuation: continuation)
                if !registered.isEmpty {
                    listeners[newID] = registered
                }
            }

            logReconcile(trigger: trigger, added: addedIDs, removed: removedIDs, tracked: listeners.count)
        }

        // Intentional trailing yield: triggers a re-snapshot in the monitor
        // after listener reconciliation. Per-process listeners above also yield
        // on state changes, so a newly-added process that fires immediately may
        // cause a double-emit — this is harmless because the monitor dedups via
        // snapshot comparison and suppresses unchanged emissions.
        continuation.yield()
    }
}
