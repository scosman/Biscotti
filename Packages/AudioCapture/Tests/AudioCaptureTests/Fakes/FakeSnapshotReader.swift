import CoreAudio
import Synchronization
@testable import AudioCapture

/// A `RouteSnapshotReader` returning a settable snapshot and counting reads.
final class FakeSnapshotReader: RouteSnapshotReader {
    private struct State {
        var snapshot: RouteSnapshot
        var readCount = 0
        var lastTap: AudioObjectID?
    }

    private let state: Mutex<State>

    init(snapshot: RouteSnapshot) {
        state = Mutex(State(snapshot: snapshot))
    }

    var snapshot: RouteSnapshot {
        get { state.withLock { $0.snapshot } }
        set { state.withLock { $0.snapshot = newValue } }
    }

    var readCount: Int {
        state.withLock { $0.readCount }
    }

    /// The tap passed to the last read.
    var lastTap: AudioObjectID? {
        state.withLock { $0.lastTap }
    }

    func read(tap: AudioObjectID?) -> RouteSnapshot {
        state.withLock { locked in
            locked.readCount += 1
            locked.lastTap = tap
            return locked.snapshot
        }
    }
}
