import Synchronization
@testable import AudioCapture

/// An `AudioEventSource` that records calls and lets a test fire pokes the
/// way a listener would.
final class FakeEventSource: AudioEventSource {
    private struct State {
        var startCount = 0
        var reregisterCount = 0
        var stopCount = 0
        var missingListeners = false
        var poke: (@Sendable (Poke) -> Void)?
    }

    private let state = Mutex(State())

    var startCount: Int {
        state.withLock { $0.startCount }
    }

    var reregisterCount: Int {
        state.withLock { $0.reregisterCount }
    }

    var stopCount: Int {
        state.withLock { $0.stopCount }
    }

    var hasMissingListeners: Bool {
        get { state.withLock { $0.missingListeners } }
        set { state.withLock { $0.missingListeners = newValue } }
    }

    func start(poke: @escaping @Sendable (Poke) -> Void) {
        state.withLock {
            $0.startCount += 1
            $0.poke = poke
        }
    }

    func reregister() {
        state.withLock { $0.reregisterCount += 1 }
    }

    func stop() {
        state.withLock { $0.stopCount += 1 }
    }

    /// Calls the registered poke, as a listener block would. No-op before
    /// `start(poke:)`.
    func fire(_ poke: Poke) {
        let handler = state.withLock { $0.poke }
        handler?(poke)
    }
}
