import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation
import Testing
@testable import AudioCapture

/// An `AudioRecorder` on both real capture engines under its route
/// supervisor: the mic engine on `FakeMicGraph`, the system engine on
/// `FakeTapHardware`. The writers, converters, gap fill and AAC files are
/// real. The supervisor runs on a manual clock, and every buffer carries a
/// host time on that clock, so the watchdog and both gap fills read one
/// timeline.
///
/// Each `advance` step delivers 100 ms of audio to every track whose
/// hardware is up (mic at 48 kHz through the 48 → 24 kHz converter, system
/// at the fake tap's rate through its ring), waits until both writers have
/// taken it, then moves the clock and lets the supervisor catch up. A `cut`
/// track delivers nothing until its engine builds new hardware, as a dead
/// device does.
///
/// Timeline seconds count from the mic's first buffer, which is also the
/// start of both files.
final class SupervisedRecorderRig {
    static let step = Duration.milliseconds(100)
    static let micTapRate = 48000.0
    static let fileRate = EncoderSettings.voice.processingFormat.sampleRate
    static let toneHz = 400.0
    static let quietLevel: Float = 0.05
    static let output = DeviceFacts(id: 20, nominalRate: 48000)
    static let tap = TapShape(sampleRate: 48000, channels: 1)
    static let snapshot = RouteSnapshot(input: FakeMicGraph.input, output: output, tapFormat: tap)

    let clock: ManualSupervisorClock
    let reader: FakeSnapshotReader
    let source: FakeEventSource
    let graph: FakeMicGraph
    let tapHardware: FakeTapHardware
    let mic: LiveMicCaptureEngine
    let system: LiveSystemCaptureEngine
    let recorder: AudioRecorder
    let paths: CapturePaths

    /// Signal amplitude by timeline second: a 400 Hz tone at this level,
    /// exact zeros at 0. Quiet by default.
    var level: (Double) -> Float = { _ in SupervisedRecorderRig.quietLevel }

    private let directory: URL
    private var originNanos: UInt64 = 0
    /// Per cut track, its engine's build count when it was cut.
    private var cutAtBuild: [Track: Int] = [:]

    /// `voiceProcessingSettleTimeout` bounds the mic reconnect's wait for a
    /// voice-processing restart, which never comes on the fake graph.
    init(voiceProcessingSettleTimeout: Duration = .milliseconds(100)) throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SupervisedRecorder-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        paths = CapturePaths(
            micAAC: directory.appendingPathComponent("mic.aac"),
            systemAAC: directory.appendingPathComponent("system.aac")
        )

        let clock = ManualSupervisorClock()
        let reader = FakeSnapshotReader(snapshot: Self.snapshot)
        let source = FakeEventSource()
        let graph = FakeMicGraph()
        let tapHardware = FakeTapHardware()
        tapHardware.outputFacts = Self.output
        let mic = LiveMicCaptureEngine(
            encoder: .voice,
            buildGraph: { try graph.build($0) },
            voiceProcessingSettleTimeout: voiceProcessingSettleTimeout
        )
        let system = LiveSystemCaptureEngine(tapHardware: tapHardware.operations)
        self.clock = clock
        self.reader = reader
        self.source = source
        self.graph = graph
        self.tapHardware = tapHardware
        self.mic = mic
        self.system = system
        recorder = AudioRecorder(
            systemEngine: system,
            micEngine: mic,
            permissionChecker: FakeSystemPermissionChecker(),
            micPermissionChecker: FakeMicPermissionChecker(),
            supervisor: SupervisorDependencies(reader: reader, source: source, clock: clock)
        )
    }

    /// Seconds from the mic's first buffer to now.
    var timelineSeconds: Double {
        Double(clock.nowNanos() - originNanos) / 1e9
    }

    /// Starts the recorder. The mic's first buffer (the alignment anchor)
    /// covers the 100 ms before the clock's now; the system track starts
    /// at now, after 100 ms of leading silence.
    func start() async throws {
        let recorder = recorder
        let paths = paths
        let starting = Task { try await recorder.start(paths: paths) }
        let graph = graph
        try await waitUntil { graph.hasTap }
        originNanos = clock.nowNanos() - Self.step.wholeNanoseconds
        try await deliverMic(at: originNanos)
        try await starting.value
        await settle()
    }

    /// Moves time forward in 100 ms steps, delivering audio to every live
    /// track before each step.
    func advance(_ duration: Duration) async throws {
        var remaining = duration
        while remaining > .zero {
            let now = clock.nowNanos()
            if isLive(.mic) { try await deliverMic(at: now) }
            if isLive(.system) { try await deliverSystem(at: now) }
            await clock.advance(by: Self.step) { await self.settle() }
            remaining -= Self.step
        }
    }

    /// Stops `track`'s buffers until its engine builds new hardware.
    func cut(_ track: Track) {
        cutAtBuild[track] = buildCount(track)
    }

    /// Fires a poke the way a listener does and lets the supervisor take it.
    func fire(_ poke: Poke) async {
        source.fire(poke)
        await settle()
    }

    /// Waits until the supervisor has handled every event so far.
    func settle() async {
        let deadline = ContinuousClock.now + .seconds(5)
        var quietChecks = 0
        while quietChecks < 3, ContinuousClock.now < deadline {
            await Task.yield()
            let pending = await recorder.pendingSupervisorEvents
            quietChecks = pending == 0 ? quietChecks + 1 : 0
        }
        if quietChecks < 3 {
            Issue.record("The recorder's supervisor did not settle within 5 s")
        }
    }

    /// The recorder's current state, as its next stream subscriber sees it.
    func currentState() async -> CaptureState? {
        for await state in await recorder.stateStream() {
            return state
        }
        return nil
    }

    /// Stops the recorder and decodes both files.
    func stop() async throws -> (mic: [Float], system: [Float]) {
        await recorder.stop()
        return try (
            MicCaptureTestHelpers.decodedSamples(paths.micAAC),
            MicCaptureTestHelpers.decodedSamples(paths.systemAAC)
        )
    }

    func dispose() {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - Delivery

    private func buildCount(_ track: Track) -> Int {
        track == .mic ? graph.builds : tapHardware.createCount
    }

    /// Hardware is up when the engine has a build and, if cut, has built
    /// again since.
    private func isLive(_ track: Track) -> Bool {
        let built = if track == .mic { mic.buildInfo != nil } else { system.buildInfo != nil }
        guard let cut = cutAtBuild[track] else { return built }
        return built && buildCount(track) > cut
    }

    private func deliverMic(at hostNanos: UInt64) async throws {
        let samples = signal(rate: Self.micTapRate, from: hostNanos)
        let format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: Self.micTapRate, channels: 1, interleaved: false
        ))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)))
        buffer.frameLength = AVAudioFrameCount(samples.count)
        let channel = try #require(buffer.floatChannelData?[0])
        channel.update(from: samples, count: samples.count)
        graph.deliver(buffer, hostNanos: hostNanos)
        try await waitForWriter(mic.healthProbe, hostNanos)
    }

    private func deliverSystem(at hostNanos: UInt64) async throws {
        let ring = try #require(tapHardware.ring)
        let rate = try #require(tapHardware.rate)
        var samples = signal(rate: rate, from: hostNanos)
        let count = samples.count
        let enqueued = samples.withUnsafeMutableBytes { raw in
            var list = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress)
            )
            return ring.enqueue(bufferList: &list, frameCount: UInt32(count), hostTime: AudioConvertNanosToHostTime(hostNanos))
        }
        #expect(enqueued, "The system ring refused a buffer")
        try await waitForWriter(system.healthProbe, hostNanos)
    }

    /// One step of the signal at `rate`, phase-continuous on the timeline.
    private func signal(rate: Double, from hostNanos: UInt64) -> [Float] {
        let start = Double(hostNanos - originNanos) / 1e9
        let count = Int((rate * Double(Self.step.wholeNanoseconds) / 1e9).rounded())
        return (0 ..< count).map { index in
            let seconds = start + Double(index) / rate
            let amplitude = level(seconds)
            return amplitude == 0 ? 0 : amplitude * Float(sin(2 * Double.pi * Self.toneHz * seconds))
        }
    }

    /// Waits until the writer has taken the buffer stamped `hostNanos`: its
    /// health probe records each buffer before writing it.
    private func waitForWriter(_ probe: TrackHealthProbe, _ hostNanos: UInt64) async throws {
        let recorded = AudioConvertHostTimeToNanos(AudioConvertNanosToHostTime(hostNanos))
        let deadline = ContinuousClock.now + .seconds(2)
        while probe.reading().lastBufferHostNanos != recorded {
            guard ContinuousClock.now < deadline else {
                Issue.record("A writer did not take the buffer at \(Double(hostNanos - originNanos) / 1e9) s")
                throw WaitTimeout()
            }
            try await Task.sleep(for: .milliseconds(1))
        }
    }
}

// MARK: - Measuring decoded files

extension SupervisedRecorderRig {
    static func seconds(_ samples: [Float]) -> Double {
        Double(samples.count) / fileRate
    }

    /// Seconds to the first sample louder than `threshold`, if any.
    static func onset(_ samples: [Float], above threshold: Float = 0.25) -> Double? {
        samples.firstIndex { abs($0) > threshold }.map { Double($0) / fileRate }
    }

    /// The loudest sample between `start` and `end` seconds.
    static func peak(_ samples: [Float], from start: Double, to end: Double) -> Float {
        let range = sampleRange(samples, from: start, to: end)
        return samples[range].map { abs($0) }.max() ?? 0
    }

    /// The worst 100 ms window's share of energy in the 400 Hz tone between
    /// `start` and `end` seconds. Silence and a tone at the wrong speed
    /// both score low.
    static func worstToneRatio(_ samples: [Float], from start: Double, to end: Double) -> Double {
        let window = Int(fileRate / 10)
        let range = sampleRange(samples, from: start, to: end)
        guard range.count >= window else { return 0 }
        var worst = 1.0
        var offset = range.lowerBound
        while offset + window <= range.upperBound {
            let ratio = MicCaptureTestHelpers.toneEnergyRatio(
                samples[offset ..< offset + window], toneHz: toneHz, sampleRate: fileRate
            )
            worst = min(worst, ratio)
            offset += window
        }
        return worst
    }

    private static func sampleRange(_ samples: [Float], from start: Double, to end: Double) -> Range<Int> {
        let lower = min(Int(start * fileRate), samples.count)
        let upper = min(max(Int(end * fileRate), lower), samples.count)
        return lower ..< upper
    }
}
