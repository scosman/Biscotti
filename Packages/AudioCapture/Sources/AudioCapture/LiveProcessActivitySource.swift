import CoreAudio
import Foundation
import os
import Synchronization

private let logger = Logger(subsystem: "net.scosman.biscotti.audiocapture", category: "ProcessActivity")

/// Live process-activity source using Core Audio property listeners.
///
/// Each `processChanges()` call registers its own listeners on the system
/// object (`kAudioHardwarePropertyProcessObjectList` and
/// `kAudioHardwarePropertyServiceRestarted`) and per-process
/// `kAudioProcessPropertyIsRunning`, `IsRunningInput`, and `IsRunningOutput`
/// listeners. Fires yield into that call's `AsyncStream<Void>` so the monitor
/// can re-snapshot.
///
/// Per-process listeners are reconciled whenever the process list changes.
/// The stream ends when registering fails or coreaudiod restarts (which drops
/// every listener); the monitor then calls `processChanges()` again. All of a
/// stream's listeners are removed when it terminates.
final class LiveProcessActivitySource: ProcessActivitySource, @unchecked Sendable {
    /// Every listener one `processChanges()` stream registered.
    ///
    /// Only bookkeeping happens under its lock; every Core Audio add/remove
    /// call is made outside it. The process-list listener's callback takes
    /// the lock, so removing that listener while holding it could deadlock if
    /// the HAL waits for in-flight callbacks, and these calls may do IPC with
    /// coreaudiod.
    private struct Registration {
        private var isTerminated = false
        private var processListeners: [AudioObjectID: [CoreAudioHelpers.ProcessPropertyListener]] = [:]
        private var systemListeners: [CoreAudioHelpers.SystemPropertyListener] = []

        /// Keeps `listener` for removal at termination. Returns false if the
        /// stream has already terminated; the caller must then remove it.
        mutating func keep(_ listener: CoreAudioHelpers.SystemPropertyListener) -> Bool {
            guard !isTerminated else { return false }
            systemListeners.append(listener)
            return true
        }

        /// Keeps newly registered per-process listeners. Returns the number
        /// of tracked processes, or nil if the stream has already terminated;
        /// the caller must then remove them.
        mutating func keep(_ listeners: [AudioObjectID: [CoreAudioHelpers.ProcessPropertyListener]]) -> Int? {
            guard !isTerminated else { return nil }
            processListeners.merge(listeners) { _, new in new }
            return processListeners.count
        }

        /// Compares the tracked processes with `currentIDs` and stops tracking
        /// departed ones, whose listeners the caller must remove. Nil if the
        /// stream has already terminated.
        mutating func diff(against currentIDs: Set<AudioObjectID>) -> ProcessDiff? {
            guard !isTerminated else { return nil }
            let trackedIDs = Set(processListeners.keys)
            let removedIDs = trackedIDs.subtracting(currentIDs)
            let departed = removedIDs.flatMap { processListeners.removeValue(forKey: $0) ?? [] }
            return ProcessDiff(
                added: currentIDs.subtracting(trackedIDs), removed: removedIDs, departedListeners: departed
            )
        }

        /// Marks the stream terminated, so later reconciles do nothing (a
        /// callback already queued must not register new listeners), and
        /// returns every listener for the caller to remove.
        mutating func terminate() -> Removal {
            isTerminated = true
            let removal = Removal(system: systemListeners, process: Array(processListeners.values.joined()))
            systemListeners.removeAll()
            processListeners.removeAll()
            return removal
        }
    }

    /// What a reconcile found under the `Registration` lock.
    private struct ProcessDiff {
        let added: Set<AudioObjectID>
        let removed: Set<AudioObjectID>
        let departedListeners: [CoreAudioHelpers.ProcessPropertyListener]
    }

    /// Listeners taken out of a `Registration`, to remove outside its lock.
    private struct Removal {
        let system: [CoreAudioHelpers.SystemPropertyListener]
        let process: [CoreAudioHelpers.ProcessPropertyListener]

        func perform() {
            for listener in system {
                CoreAudioHelpers.removeSystemPropertyListener(listener)
            }
            for listener in process {
                CoreAudioHelpers.removeProcessPropertyListener(listener)
            }
        }
    }

    func currentProcesses() -> [AudioProcess] {
        CoreAudioHelpers.allAudioProcesses()
    }

    func processChanges() -> AsyncStream<Void> {
        AsyncStream { continuation in
            let listenerQueue = DispatchQueue(
                label: "net.scosman.biscotti.process-activity",
                qos: .userInitiated
            )

            // Protected by a Mutex: listener callbacks run on `listenerQueue`,
            // termination runs on whichever thread ends the stream.
            let registration = Mutex(Registration())

            // Set before anything is registered, so every listener is removed
            // however early the stream ends.
            continuation.onTermination = { @Sendable _ in
                registration.withLock { $0.terminate() }.perform()
            }

            // Reconcile per-process listeners against the current process list.
            let reconcile: @Sendable (_ trigger: String) -> Void = { trigger in
                Self.reconcileListeners(
                    trigger: trigger,
                    registration: registration,
                    queue: listenerQueue,
                    continuation: continuation
                )
            }

            guard let processListListener = CoreAudioHelpers.addSystemPropertyListener(
                property: kAudioHardwarePropertyProcessObjectList,
                queue: listenerQueue,
                handler: { reconcile("process-list listener") }
            ) else {
                logger.error("Failed to register process list listener — ending the stream; the monitor will retry")
                continuation.finish()
                return
            }
            Self.keepOrRemove(processListListener, in: registration)

            // After a coreaudiod restart, listeners and process object IDs must be
            // re-established; this notification ends the stream so the monitor registers again.
            let restartListener = CoreAudioHelpers.addSystemPropertyListener(
                property: kAudioHardwarePropertyServiceRestarted,
                queue: listenerQueue,
                handler: {
                    logger.notice("coreaudiod restarted — ending the stream so listeners are registered again")
                    // Finishing removes this listener; do it after its callback
                    // returns rather than from inside it.
                    listenerQueue.async { continuation.finish() }
                }
            )
            if let restartListener {
                Self.keepOrRemove(restartListener, in: registration)
            } else {
                logger.error("Failed to register coreaudiod restart listener — a coreaudiod restart will not be detected")
            }

            // Initial reconcile to register per-process listeners for existing processes.
            listenerQueue.async {
                reconcile("initial")
            }
        }
    }

    /// Keeps `listener` in `registration`, or removes it if the stream has
    /// already terminated (outside the lock; see `Registration`).
    private static func keepOrRemove(
        _ listener: CoreAudioHelpers.SystemPropertyListener,
        in registration: borrowing Mutex<Registration>
    ) {
        let kept = registration.withLock { $0.keep(listener) }
        if !kept {
            CoreAudioHelpers.removeSystemPropertyListener(listener)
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
    /// continuation so the monitor re-snapshots. Does nothing once the
    /// stream has terminated.
    ///
    /// Reconciles run one at a time on the listener queue, so only
    /// termination can change `registration` between the two locked steps.
    private static func reconcileListeners(
        trigger: String,
        registration: borrowing Mutex<Registration>,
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

        guard let diff = registration.withLock({ $0.diff(against: currentIDs) }) else { return }

        // Remove departed — remove ALL listeners for each process
        for listener in diff.departedListeners {
            CoreAudioHelpers.removeProcessPropertyListener(listener)
        }

        // Add new — register a listener for each monitored property
        var registered: [AudioObjectID: [CoreAudioHelpers.ProcessPropertyListener]] = [:]
        for newID in diff.added {
            let listeners = registerListeners(processID: newID, queue: queue, continuation: continuation)
            if !listeners.isEmpty {
                registered[newID] = listeners
            }
        }
        guard let tracked = registration.withLock({ $0.keep(registered) }) else {
            // The stream terminated while these were being registered.
            for listener in registered.values.joined() {
                CoreAudioHelpers.removeProcessPropertyListener(listener)
            }
            return
        }

        logReconcile(trigger: trigger, added: diff.added, removed: diff.removed, tracked: tracked)

        // Intentional trailing yield: triggers a re-snapshot in the monitor
        // after listener reconciliation. Per-process listeners above also yield
        // on state changes, so a newly-added process that fires immediately may
        // cause a double-emit — this is harmless because the monitor dedups via
        // snapshot comparison and suppresses unchanged emissions.
        continuation.yield()
    }
}
