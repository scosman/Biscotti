import AudioToolbox
import CoreAudio
import Foundation
import Testing
@testable import AudioCapture

/// The system engine's writer records buffer flow for the route supervisor.
@Suite("System health probe")
struct SystemHealthProbeTests {
    @Test("each buffer the writer takes updates the last-buffer time; zeros start a run, sound clears it")
    func writerRecordsBufferFlow() {
        let engine = LiveSystemCaptureEngine(tapHardware: FakeTapHardware().operations)
        let first = AudioConvertNanosToHostTime(2_000_000_000)
        let second = AudioConvertNanosToHostTime(2_010_000_000)
        let third = AudioConvertNanosToHostTime(2_020_000_000)

        Self.process(engine, value: 0, hostTime: first)
        #expect(engine.healthProbe.reading() == TrackHealthReading(
            lastBufferHostNanos: AudioConvertHostTimeToNanos(first),
            zeroRunStartHostNanos: AudioConvertHostTimeToNanos(first)
        ))

        Self.process(engine, value: 0, hostTime: second)
        #expect(engine.healthProbe.reading() == TrackHealthReading(
            lastBufferHostNanos: AudioConvertHostTimeToNanos(second),
            zeroRunStartHostNanos: AudioConvertHostTimeToNanos(first)
        ))

        Self.process(engine, value: 0.001, hostTime: third)
        #expect(engine.healthProbe.reading() == TrackHealthReading(
            lastBufferHostNanos: AudioConvertHostTimeToNanos(third),
            zeroRunStartHostNanos: nil
        ))
    }

    /// Feeds one 441-frame mono buffer of `value` through the writer path.
    private static func process(_ engine: LiveSystemCaptureEngine, value: Float, hostTime: UInt64) {
        var samples = [Float](repeating: value, count: 441)
        samples.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            engine.processEntry(AudioRingBuffer.Entry(
                data: base,
                dataByteSize: UInt32(raw.count),
                frameCount: 441,
                channelCount: 1,
                hostTime: hostTime
            ))
        }
    }
}

/// What the system engine records as built for, on `FakeTapHardware`.
@Suite("System build info", .serialized)
struct SystemBuildInfoTests {
    private static let speakers = DeviceFacts(id: 20, nominalRate: 48000)
    private static let headphones = DeviceFacts(id: 21, nominalRate: 44100)

    @Test("set by start, updated by a reconnect, cleared by a failed reconnect and by stop")
    func buildInfoFollowsTheTap() async throws {
        let hardware = FakeTapHardware()
        hardware.outputFacts = Self.speakers
        let engine = LiveSystemCaptureEngine(tapHardware: hardware.operations)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("system-build-info-\(UUID()).aac")
        defer {
            engine.teardown()
            try? FileManager.default.removeItem(at: url)
        }
        #expect(engine.buildInfo == nil)

        try await engine.start(writingTo: url)
        #expect(engine.buildInfo == EngineBuildInfo(
            device: Self.speakers, tap: kAudioObjectUnknown, tapFormat: TapShape(sampleRate: 48000, channels: 1)
        ))

        hardware.outputFacts = Self.headphones
        hardware.rate = 44100
        try await engine.reconnect(.followRoute)
        #expect(engine.buildInfo == EngineBuildInfo(
            device: Self.headphones, tap: kAudioObjectUnknown, tapFormat: TapShape(sampleRate: 44100, channels: 1)
        ))

        hardware.failNextCreates = 1
        await #expect(throws: CaptureError.self) { try await engine.reconnect(.rebuild) }
        #expect(engine.buildInfo == nil)

        try await engine.reconnect(.rebuild)
        #expect(engine.buildInfo?.device == Self.headphones)

        await engine.stop()
        #expect(engine.buildInfo == nil)
    }

    /// A device change while the tap is being built must show up as a
    /// mismatch at the next check (one extra reconnect), never be recorded
    /// as built for (a missed one).
    @Test("the output device is read before the tap is created")
    func outputReadBeforeCreate() async throws {
        let hardware = FakeTapHardware()
        hardware.outputFacts = Self.speakers
        hardware.duringCreate = { [unowned hardware] in hardware.outputFacts = Self.headphones }
        let engine = LiveSystemCaptureEngine(tapHardware: hardware.operations)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("system-build-info-\(UUID()).aac")
        defer {
            engine.teardown()
            try? FileManager.default.removeItem(at: url)
        }

        try await engine.start(writingTo: url)
        #expect(engine.buildInfo?.device == Self.speakers)

        hardware.duringCreate = { [unowned hardware] in hardware.outputFacts = Self.speakers }
        try await engine.reconnect(.followRoute)
        #expect(engine.buildInfo?.device == Self.headphones)
        await engine.stop()
    }

    @Test("an unreadable output device is recorded as device 0, which the next check follows")
    func unreadableOutputDevice() async throws {
        let hardware = FakeTapHardware()
        hardware.outputFacts = nil
        let engine = LiveSystemCaptureEngine(tapHardware: hardware.operations)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("system-build-info-\(UUID()).aac")
        defer {
            engine.teardown()
            try? FileManager.default.removeItem(at: url)
        }

        try await engine.start(writingTo: url)
        #expect(engine.buildInfo?.device == DeviceFacts(id: kAudioObjectUnknown, nominalRate: nil))
        await engine.stop()
    }

    @Test("start resets the health probe")
    func startResetsHealth() async throws {
        let engine = LiveSystemCaptureEngine(tapHardware: FakeTapHardware().operations)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("system-build-info-\(UUID()).aac")
        defer {
            engine.teardown()
            try? FileManager.default.removeItem(at: url)
        }
        let samples = [Float](repeating: 0.1, count: 16)
        samples.withUnsafeBufferPointer { engine.healthProbe.record(hostNanos: 5, samples: $0) }

        try await engine.start(writingTo: url)
        #expect(engine.healthProbe.reading() == TrackHealthReading())
        await engine.stop()
    }
}
