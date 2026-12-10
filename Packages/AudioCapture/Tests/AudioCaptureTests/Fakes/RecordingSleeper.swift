import Synchronization

/// Stands in for `Task.sleep` in `AudioActivityMonitor`'s waits between
/// registrations. Records each requested wait, then returns at once or, when
/// `blocks`, waits until its task is cancelled.
final class RecordingSleeper: Sendable {
    private struct State {
        var requested: [Duration] = []
        var cancelledCount = 0
    }

    private let blocks: Bool
    private let state = Mutex(State())

    init(blocks: Bool = false) {
        self.blocks = blocks
    }

    /// Every wait requested so far, in order.
    var requested: [Duration] {
        state.withLock { $0.requested }
    }

    /// How many blocking waits ended because their task was cancelled.
    var cancelledCount: Int {
        state.withLock { $0.cancelledCount }
    }

    func sleep(for duration: Duration) async throws {
        state.withLock { $0.requested.append(duration) }
        guard blocks else { return }
        do {
            try await Task.sleep(for: .seconds(3600))
        } catch {
            state.withLock { $0.cancelledCount += 1 }
            throw error
        }
    }
}
