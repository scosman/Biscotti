import Accelerate
import Foundation
import Synchronization

/// Buffer-flow facts for one engine.
struct TrackHealthReading: Equatable {
    /// Host time of the last buffer; nil until the first one.
    var lastBufferHostNanos: UInt64?
    /// Host time of the first buffer of the current all-zero run; nil when the
    /// last buffer had any non-zero sample.
    var zeroRunStartHostNanos: UInt64?
}

/// Records buffer flow for the stall watchdog and the silence warnings.
/// Written by an engine's writer thread once per buffer (never the real-time
/// thread) and read by the supervisor.
final class TrackHealthProbe: Sendable {
    private let state = Mutex(TrackHealthReading())

    /// Records one buffer. Empty buffers are ignored. "Zero" means exact
    /// digital zeros: any non-zero sample, however quiet, ends a zero run.
    func record(hostNanos: UInt64, samples: UnsafeBufferPointer<Float>) {
        guard let base = samples.baseAddress, !samples.isEmpty else { return }
        var peak: Float = 0
        vDSP_maxmgv(base, 1, &peak, vDSP_Length(samples.count))
        let isZero = peak == 0
        state.withLock { reading in
            reading.lastBufferHostNanos = hostNanos
            reading.zeroRunStartHostNanos = isZero ? (reading.zeroRunStartHostNanos ?? hostNanos) : nil
        }
    }

    func reading() -> TrackHealthReading {
        state.withLock { $0 }
    }

    /// Clears all facts; called when a new recording starts.
    func reset() {
        state.withLock { $0 = TrackHealthReading() }
    }
}

// Declared explicitly (not left to inference) so the test target, which sees
// these through `@testable import`, can rely on the conformances.

extension TrackHealthReading: Sendable {}
