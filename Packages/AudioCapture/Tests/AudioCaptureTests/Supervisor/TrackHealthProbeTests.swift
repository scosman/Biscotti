import Testing
@testable import AudioCapture

@Suite("TrackHealthProbe")
struct TrackHealthProbeTests {
    private func record(_ probe: TrackHealthProbe, at nanos: UInt64, _ samples: [Float]) {
        samples.withUnsafeBufferPointer { probe.record(hostNanos: nanos, samples: $0) }
    }

    @Test("starts empty")
    func startsEmpty() {
        #expect(TrackHealthProbe().reading() == TrackHealthReading())
    }

    @Test("records the last buffer time")
    func lastBufferTime() {
        let probe = TrackHealthProbe()
        record(probe, at: 100, [0.2, -0.1])
        record(probe, at: 250, [0.3])
        #expect(probe.reading() == TrackHealthReading(lastBufferHostNanos: 250, zeroRunStartHostNanos: nil))
    }

    @Test("a zero run starts at its first all-zero buffer and survives more zeros")
    func zeroRunStarts() {
        let probe = TrackHealthProbe()
        record(probe, at: 100, [0.2])
        record(probe, at: 200, [0, 0, 0])
        record(probe, at: 300, [0, 0])
        #expect(probe.reading() == TrackHealthReading(lastBufferHostNanos: 300, zeroRunStartHostNanos: 200))
    }

    @Test("any non-zero sample, however quiet, ends a zero run")
    func soundClearsZeroRun() {
        let probe = TrackHealthProbe()
        record(probe, at: 100, [0, 0])
        record(probe, at: 200, [0, 1e-7, 0])
        #expect(probe.reading().zeroRunStartHostNanos == nil)
        record(probe, at: 300, [0, -1e-7])
        #expect(probe.reading().zeroRunStartHostNanos == nil)
        record(probe, at: 400, [0])
        #expect(probe.reading().zeroRunStartHostNanos == 400)
    }

    @Test("empty buffers are ignored")
    func emptyBuffersIgnored() {
        let probe = TrackHealthProbe()
        record(probe, at: 100, [0])
        record(probe, at: 200, [])
        #expect(probe.reading() == TrackHealthReading(lastBufferHostNanos: 100, zeroRunStartHostNanos: 100))
    }

    @Test("reset clears everything")
    func resetClears() {
        let probe = TrackHealthProbe()
        record(probe, at: 100, [0])
        probe.reset()
        #expect(probe.reading() == TrackHealthReading())
    }
}
