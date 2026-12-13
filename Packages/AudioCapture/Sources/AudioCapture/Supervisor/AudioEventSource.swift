import Foundation

/// The system-object listeners that wake the supervisor.
///
/// Owned and called only by the supervisor actor. Listener callbacks call
/// `poke` and nothing else. `Sendable` so the supervisor's dependencies can be
/// handed to the actor while the owner (or a test) keeps a reference.
protocol AudioEventSource: AnyObject, Sendable {
    /// Registers the listeners; each one calls `poke` when it fires.
    func start(poke: @escaping @Sendable (Poke) -> Void)

    /// Removes every listener (ignoring failures) and adds them again. Also
    /// retries adds that failed earlier.
    func reregister()

    /// Removes every listener.
    func stop()

    /// True while any listener failed to register; the supervisor then calls
    /// `reregister()` at each check.
    var hasMissingListeners: Bool { get }
}
