import CoreAudio
import Foundation
import Synchronization
@testable import AudioCapture

/// A fake `ProcessActivitySource` that lets tests control the process list
/// and push synthetic change notifications.
final class FakeProcessActivitySource: ProcessActivitySource, @unchecked Sendable {
    private struct State {
        var processes: [AudioProcess] = []
        var continuation: AsyncStream<Void>.Continuation?
        var failingRegistrations = 0
    }

    private let state = Mutex<State>(State())

    /// Signals when the continuation is ready (stream has been consumed).
    private let readySignal = Atomic<Bool>(false)

    private let registrations = Atomic<Int>(0)
    private let terminations = Atomic<Int>(0)

    /// How many times `processChanges()` has been called.
    var registrationCount: Int {
        registrations.load(ordering: .acquiring)
    }

    /// How many of the streams `processChanges()` returned have terminated.
    var terminationCount: Int {
        terminations.load(ordering: .acquiring)
    }

    /// Sets the process list that `currentProcesses()` will return.
    func setProcesses(_ processes: [AudioProcess]) {
        state.withLock { $0.processes = processes }
    }

    /// Pushes a change notification into the stream.
    /// Typically called after `setProcesses` to simulate a Core Audio event.
    func sendChange() {
        let cont = state.withLock { $0.continuation }
        cont?.yield()
    }

    /// Finishes the current change stream, as when Core Audio's notifications
    /// stop (e.g. a coreaudiod restart).
    func finish() {
        let cont = state.withLock { state -> AsyncStream<Void>.Continuation? in
            let result = state.continuation
            state.continuation = nil
            return result
        }
        cont?.finish()
    }

    /// Makes the next `count` registrations fail: their streams end at once
    /// without delivering anything, as the live source's do when registering
    /// with Core Audio fails.
    func failNextRegistrations(_ count: Int) {
        state.withLock { $0.failingRegistrations = count }
    }

    /// Waits until the stream has been consumed and the continuation is ready.
    func waitUntilReady(timeout: Duration = .seconds(2)) async throws {
        let deadline = ContinuousClock.now + timeout
        while !readySignal.load(ordering: .acquiring) {
            guard ContinuousClock.now < deadline else {
                throw FakeProviderError.timeout
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    // MARK: - ProcessActivitySource

    func currentProcesses() -> [AudioProcess] {
        state.withLock { $0.processes }
    }

    func processChanges() -> AsyncStream<Void> {
        AsyncStream { continuation in
            continuation.onTermination = { [weak self] _ in
                self?.terminations.add(1, ordering: .releasing)
            }
            let fails = self.state.withLock { state -> Bool in
                guard state.failingRegistrations == 0 else {
                    state.failingRegistrations -= 1
                    return true
                }
                state.continuation = continuation
                return false
            }
            if fails {
                continuation.finish()
            }
            self.readySignal.store(true, ordering: .releasing)
            self.registrations.add(1, ordering: .releasing)
        }
    }

    enum FakeProviderError: Error {
        case timeout
    }
}
