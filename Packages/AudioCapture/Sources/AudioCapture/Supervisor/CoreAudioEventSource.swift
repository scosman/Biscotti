import CoreAudio
import Foundation
import os
import Synchronization

private let logger = Logger(subsystem: "net.scosman.biscotti.audiocapture", category: "Supervisor")

/// The three system-object listeners that wake the supervisor. Everything
/// else that can break capture is caught by the supervisor's check and its
/// stall watchdog, not by a listener of its own.
///
/// Listener blocks only call `poke`. The lock guards bookkeeping only: no
/// Core Audio call is made while it is held (#151).
final class CoreAudioEventSource: AudioEventSource {
    /// A listener and the poke it sends.
    struct Registration {
        var selector: AudioObjectPropertySelector
        var name: String
        var poke: Poke
    }

    static let registrations: [Registration] = [
        Registration(
            selector: kAudioHardwarePropertyDefaultOutputDevice,
            name: "default output device",
            poke: Poke(reason: "default output changed", structural: [.system], mode: .followRoute)
        ),
        Registration(
            selector: kAudioHardwarePropertyDefaultInputDevice,
            name: "default input device",
            poke: Poke(reason: "default input changed", structural: [.mic], mode: .followRoute)
        ),
        Registration(
            selector: kAudioHardwarePropertyServiceRestarted,
            name: "coreaudiod restarted",
            poke: Poke(reason: "coreaudiod restarted", structural: [.mic, .system], mode: .rebuild, reregistersListeners: true)
        )
    ]

    private struct State {
        var poke: (@Sendable (Poke) -> Void)?
        var listeners: [CoreAudioHelpers.SystemPropertyListener] = []
        /// Selectors whose last add failed.
        var failed: Set<AudioObjectPropertySelector> = []
        /// Selectors registered at least once since `start`, so a routine
        /// re-registration is not logged again.
        var announced: Set<AudioObjectPropertySelector> = []
    }

    private let state = Mutex(State())
    private let queue = DispatchQueue(label: "net.scosman.biscotti.supervisor.listeners", qos: .userInitiated)

    var hasMissingListeners: Bool {
        state.withLock { !$0.failed.isEmpty }
    }

    deinit {
        removeAll()
    }

    func start(poke: @escaping @Sendable (Poke) -> Void) {
        state.withLock { $0.poke = poke }
        addAll()
    }

    func reregister() {
        removeAll()
        addAll()
    }

    func stop() {
        removeAll()
        state.withLock { $0 = State() }
    }

    /// Adds every listener. Logs only changes: a first registration, a first
    /// failure, and a recovery. The supervisor retries at each check while
    /// any add fails, and would otherwise log several lines a second.
    private func addAll() {
        guard let poke = state.withLock({ $0.poke }) else { return }
        var added: [CoreAudioHelpers.SystemPropertyListener] = []
        var outcomes: [(registration: Registration, succeeded: Bool)] = []
        for registration in Self.registrations {
            let registrationPoke = registration.poke
            let listener = CoreAudioHelpers.addSystemPropertyListener(
                property: registration.selector,
                queue: queue,
                handler: { poke(registrationPoke) }
            )
            if let listener { added.append(listener) }
            outcomes.append((registration, listener != nil))
        }
        let (failed, announced) = state.withLock { locked -> (Set<AudioObjectPropertySelector>, Set<AudioObjectPropertySelector>) in
            let before = (locked.failed, locked.announced)
            locked.listeners = added
            for outcome in outcomes {
                if outcome.succeeded {
                    locked.failed.remove(outcome.registration.selector)
                    locked.announced.insert(outcome.registration.selector)
                } else {
                    locked.failed.insert(outcome.registration.selector)
                }
            }
            return before
        }
        for (registration, succeeded) in outcomes {
            let selector = registration.selector
            if succeeded, failed.contains(selector) {
                logger.notice("Listener recovered: \(registration.name, privacy: .public)")
            } else if succeeded, !announced.contains(selector) {
                logger.notice("Listener registered: \(registration.name, privacy: .public)")
            } else if !succeeded, !failed.contains(selector) {
                logger.error("Listener failed: \(registration.name, privacy: .public); retrying at each check")
            }
        }
    }

    /// Removes every registered listener. Failure bookkeeping is kept, so the
    /// next add logs only what changed.
    private func removeAll() {
        let listeners = state.withLock { locked in
            defer { locked.listeners = [] }
            return locked.listeners
        }
        for listener in listeners {
            CoreAudioHelpers.removeSystemPropertyListener(listener)
        }
    }
}

// Declared explicitly (not left to inference) so the test target, which sees
// these through `@testable import`, can rely on the conformances.

extension CoreAudioEventSource.Registration: Sendable {}
