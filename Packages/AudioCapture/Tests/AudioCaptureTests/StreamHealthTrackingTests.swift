import AudioToolbox
import AVFoundation
import Foundation
import Testing
@testable import AudioCapture

/// The buffer-flow timestamps the stall watchdog reads, recorded through the
/// real mic session and system writer paths.
@Suite("StreamHealthTrackingTests")
struct StreamHealthTrackingTests {
    private static let second: UInt64 = 1_000_000_000

    /// Host-clock conversion can round by a tick.
    private func expectNear(_ actual: UInt64, _ expected: UInt64, _ what: String) {
        let difference = actual > expected ? actual - expected : expected - actual
        #expect(difference < 1000, "\(what): \(actual) ns, expected \(expected) ns")
    }

    private func silentBuffer() throws -> AVAudioPCMBuffer {
        let buffer = try MicCaptureTestHelpers.toneBuffer()
        let samples = try #require(buffer.floatChannelData?[0])
        samples.update(repeating: 0, count: Int(buffer.frameLength))
        return buffer
    }

    /// The mic engine restarts in place after a device change: the session
    /// invalidates its tap and installs a new one. The watchdog's mic gate
    /// must keep working through the new tap, and ignore the retired one.
    @Test("Mic liveness survives a tap replacement and ignores the retired tap")
    func micHealthSurvivesTapReplacement() throws {
        let url = MicCaptureTestHelpers.temporaryRecording()
        defer { try? FileManager.default.removeItem(at: url) }
        let tracker = StreamHealthTracker()
        let session = try MicCaptureSession(url: url, encoder: .voice, onFirstBuffer: nil, healthTracker: tracker)
        defer { session.close() }
        let tone = try MicCaptureTestHelpers.toneBuffer()

        let firstTap = session.makeTapHandler()
        firstTap(tone, MicCaptureTestHelpers.timestamp(seconds: 1))
        session.flushWriter()
        expectNear(tracker.snapshot.lastBufferHostNanos, Self.second, "first tap buffer")
        expectNear(tracker.snapshot.lastNonZeroHostNanos, Self.second, "first tap audio")

        session.invalidateTap()
        let nextTap = session.makeTapHandler()
        firstTap(tone, MicCaptureTestHelpers.timestamp(seconds: 2))
        session.flushWriter()
        expectNear(tracker.snapshot.lastBufferHostNanos, Self.second, "retired tap must not stamp")

        nextTap(tone, MicCaptureTestHelpers.timestamp(seconds: 3))
        session.flushWriter()
        expectNear(tracker.snapshot.lastBufferHostNanos, 3 * Self.second, "new tap buffer")
        expectNear(tracker.snapshot.lastNonZeroHostNanos, 3 * Self.second, "new tap audio")

        try nextTap(silentBuffer(), MicCaptureTestHelpers.timestamp(seconds: 4))
        session.flushWriter()
        expectNear(tracker.snapshot.lastBufferHostNanos, 4 * Self.second, "silent buffer still counts as delivered")
        expectNear(tracker.snapshot.lastNonZeroHostNanos, 3 * Self.second, "silent buffer is not audio")
    }

    @Test("The system writer stamps non-zero tap buffers only")
    func systemWriterStampsAudibleBuffers() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("system-health-\(UUID()).aac")
        defer { try? FileManager.default.removeItem(at: url) }
        let engine = LiveSystemCaptureEngine()
        try engine.openAudioFile(url: url, tapSampleRate: 48000)
        defer { engine.teardown() }

        func deliver(_ value: Float, atSecond seconds: UInt64) {
            var samples = [Float](repeating: value, count: 480)
            samples.withUnsafeMutableBytes { raw in
                guard let base = raw.baseAddress else { return }
                engine.processEntry(AudioRingBuffer.Entry(
                    data: base,
                    dataByteSize: UInt32(raw.count),
                    frameCount: 480,
                    channelCount: 1,
                    hostTime: AudioConvertNanosToHostTime(seconds * Self.second)
                ))
            }
        }

        #expect(engine.streamHealth == .unknown)
        deliver(0.25, atSecond: 1)
        expectNear(engine.streamHealth.lastNonZeroHostNanos, Self.second, "audible system buffer")
        deliver(0, atSecond: 2)
        expectNear(engine.streamHealth.lastNonZeroHostNanos, Self.second, "a zero-filled system buffer is not audio")
    }

    @Test("A zero-filled buffer has no audio; one non-zero sample is enough")
    func containsNonZero() {
        var samples = [Float](repeating: 0, count: 256)
        samples.withUnsafeBufferPointer { #expect(StreamHealthTracker.containsNonZero($0) == false) }
        samples[255] = -0.0001
        samples.withUnsafeBufferPointer { #expect(StreamHealthTracker.containsNonZero($0)) }
    }
}
