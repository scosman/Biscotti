import AVFoundation
import Foundation
import Synchronization
import Testing
@testable import AudioCapture

/// A graph builder without voice processing, for `LiveMicCaptureEngine`'s
/// `buildGraph` seam: it installs the session's tap (kept so a test can
/// deliver buffers into it) and records the graph as started for the
/// current input, or throws when told to.
final class FakeMicGraph: Sendable {
    static let input = DeviceFacts(id: 10, nominalRate: 48000)

    private struct State {
        var builds = 0
        var failuresRemaining = 0
        var holdsNextBuild = false
        var isHoldingBuild = false
        var input = FakeMicGraph.input
        var tap: (@Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void)?
    }

    private let state = Mutex(State())
    private let heldBuild = DispatchSemaphore(value: 0)

    /// Build attempts so far, including the ones that failed.
    var builds: Int {
        state.withLock { $0.builds }
    }

    /// True once a build has installed a tap.
    var hasTap: Bool {
        state.withLock { $0.tap != nil }
    }

    /// True while a held build blocks the engine's queue.
    var isHoldingBuild: Bool {
        state.withLock { $0.isHoldingBuild }
    }

    func failNextBuilds(_ count: Int) {
        state.withLock { $0.failuresRemaining = count }
    }

    /// Makes the next build block the engine's queue until
    /// `releaseHeldBuild()`, then go on as it would have.
    func holdNextBuild() {
        state.withLock { $0.holdsNextBuild = true }
    }

    func releaseHeldBuild() {
        heldBuild.signal()
    }

    /// The default input the next successful build records, as a device
    /// switch makes it.
    func setInput(_ input: DeviceFacts) {
        state.withLock { $0.input = input }
    }

    /// The `buildGraph` closure body. Runs on the engine's queue.
    func build(_ engine: LiveMicCaptureEngine) throws {
        let holds = state.withLock { locked -> Bool in
            locked.builds += 1
            locked.isHoldingBuild = locked.holdsNextBuild
            locked.holdsNextBuild = false
            return locked.isHoldingBuild
        }
        if holds {
            heldBuild.wait()
            state.withLock { $0.isHoldingBuild = false }
        }
        let fails = state.withLock { locked -> Bool in
            guard locked.failuresRemaining > 0 else { return false }
            locked.failuresRemaining -= 1
            return true
        }
        if fails { throw CaptureError.micEngineFailed("fake graph build failed") }
        let tap = try engine.makeSessionTapHandler()
        let input = state.withLock { locked -> DeviceFacts in
            locked.tap = tap
            return locked.input
        }
        engine.recordGraphStarted(input: input, route: nil)
    }

    /// Delivers one tone buffer into the current tap at host time `seconds`.
    func deliver(atSeconds seconds: UInt64) throws {
        try deliver(MicCaptureTestHelpers.toneBuffer(), hostNanos: seconds * 1_000_000_000)
    }

    /// Delivers `buffer` into the current tap at `hostNanos`, as the input
    /// node does. A tap retired by a teardown drops it.
    func deliver(_ buffer: AVAudioPCMBuffer, hostNanos: UInt64) {
        guard let tap = state.withLock({ $0.tap }) else {
            Issue.record("No graph has installed a tap")
            return
        }
        tap(buffer, MicCaptureTestHelpers.timestampNanos(hostNanos))
    }
}
