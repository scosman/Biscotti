import AVFoundation
import Foundation
import Synchronization
import Testing
@testable import AudioCapture

/// `LiveMicCaptureEngine`'s reconnect modes and failure handling, with the
/// voice-processing graph replaced by `FakeMicGraph`. The recording session,
/// its writer thread and the AAC file are real.
@Suite("Mic engine failure keeps the recording", .serialized)
struct LiveMicEngineFailureTests {
    private static let settle = Duration.seconds(2)

    @Test("a failed rebuild releases the hardware but keeps the file; the next reconnect builds at once and records into it")
    func failedRebuildKeepsRecording() async throws {
        let rig = MicFailureRig(settleTimeout: Self.settle)
        defer { rig.dispose() }
        try await rig.engine.start(writingTo: rig.url)
        #expect(rig.engine.buildInfo == EngineBuildInfo(device: FakeMicGraph.input))
        try rig.graph.deliver(atSeconds: 1)

        rig.graph.failNextBuilds(1)
        await #expect(throws: CaptureError.self) { try await rig.engine.reconnect(.rebuild) }
        #expect(rig.graph.builds == 2)
        #expect(rig.engine.buildInfo == nil)

        let started = ContinuousClock.now
        try await rig.engine.reconnect(.followRoute)
        #expect(ContinuousClock.now - started < .seconds(1), "with no graph built there is no voice processing to wait for")
        #expect(rig.graph.builds == 3, "the capture flag survived the failure, so the reconnect rebuilt")
        #expect(rig.engine.buildInfo == EngineBuildInfo(device: FakeMicGraph.input))

        try rig.graph.deliver(atSeconds: 3)
        await rig.engine.stop()
        try rig.expectBothBuffers(lastAt: 3)
    }

    @Test(".rebuild never keeps the engine after its wait; .followRoute keeps one the policy keeps")
    func keepDecisionAfterWait() {
        #expect(!LiveMicCaptureEngine.keepsEngineAfterWait(force: true, decision: .keepEngine))
        #expect(LiveMicCaptureEngine.keepsEngineAfterWait(force: false, decision: .keepEngine))
        for decision in [MicReconnectDecision.awaitFirstBuffer, .rebuild] {
            #expect(!LiveMicCaptureEngine.keepsEngineAfterWait(force: true, decision: decision))
            #expect(!LiveMicCaptureEngine.keepsEngineAfterWait(force: false, decision: decision))
        }
    }

    @Test("a hardware release during the wait ends it, and the reconnect builds at once")
    func releaseDuringWaitBuildsAtOnce() async throws {
        let rig = MicFailureRig(settleTimeout: .seconds(5))
        defer { rig.dispose() }
        try await rig.engine.start(writingTo: rig.url)

        let engine = rig.engine
        let started = ContinuousClock.now
        let reconnect = Task { try await engine.reconnect(.rebuild) }
        try await Task.sleep(for: .milliseconds(300))
        await engine.simulateRecoveryFailure(CaptureError.micEngineFailed("restart failed"))
        try await reconnect.value

        #expect(ContinuousClock.now - started < .seconds(4), "no restart can follow a release, so the wait ends")
        #expect(rig.graph.builds == 2)
        #expect(rig.engine.buildInfo == EngineBuildInfo(device: FakeMicGraph.input))
        await rig.engine.stop()
    }

    @Test(".rebuild rebuilds a working graph after the settle wait")
    func rebuildModeRebuilds() async throws {
        let rig = MicFailureRig(settleTimeout: .milliseconds(200))
        defer { rig.dispose() }
        try await rig.engine.start(writingTo: rig.url)

        try await rig.engine.reconnect(.rebuild)
        #expect(rig.graph.builds == 2)
        await rig.engine.stop()
    }

    @Test("a configuration-change restart during the .rebuild wait means no extra rebuild")
    func restartDuringRebuildWait() async throws {
        let rig = MicFailureRig(settleTimeout: .seconds(5))
        defer { rig.dispose() }
        try await rig.engine.start(writingTo: rig.url)

        let engine = rig.engine
        let started = ContinuousClock.now
        let reconnect = Task { try await engine.reconnect(.rebuild) }
        try await Task.sleep(for: .milliseconds(300))
        await engine.simulateConfigurationRestart()
        try await reconnect.value

        #expect(ContinuousClock.now - started < .seconds(4), "the wait ends when the graph restarts")
        #expect(rig.graph.builds == 1)
        await rig.engine.stop()
    }

    @Test("a failed configuration recovery keeps the file and asks for a reconnect, which records into it")
    func recoveryFailureAsksForReconnect() async throws {
        let rig = MicFailureRig(settleTimeout: Self.settle)
        defer { rig.dispose() }
        let reasons = ReasonLog()
        rig.engine.setOnNeedsReconnect { reasons.append($0) }
        try await rig.engine.start(writingTo: rig.url)
        try rig.graph.deliver(atSeconds: 1)

        await rig.engine.simulateRecoveryFailure(CaptureError.micEngineFailed("restart failed"))
        try await waitUntil { !reasons.all.isEmpty }
        #expect(reasons.all.count == 1)
        #expect(reasons.all.first?.hasPrefix("mic recovery failed") == true)
        #expect(rig.engine.buildInfo == nil)

        try await rig.engine.reconnect(.followRoute)
        #expect(rig.graph.builds == 2)
        try rig.graph.deliver(atSeconds: 3)
        await rig.engine.stop()
        try rig.expectBothBuffers(lastAt: 3)
    }

    @Test("stop() closes the file once, also after a failure released the hardware")
    func stopClosesOnce() async throws {
        let rig = MicFailureRig(settleTimeout: Self.settle)
        defer { rig.dispose() }
        try await rig.engine.start(writingTo: rig.url)
        try rig.graph.deliver(atSeconds: 1)
        await rig.engine.simulateRecoveryFailure(CaptureError.micEngineFailed("restart failed"))

        await rig.engine.stop()
        let closed = try Data(contentsOf: rig.url)
        await rig.engine.stop()
        #expect(try Data(contentsOf: rig.url) == closed)
        #expect(rig.engine.writeError == nil)
        #expect(try !MicCaptureTestHelpers.decodedSamples(rig.url).isEmpty)

        // A reconnect after stop does nothing.
        try await rig.engine.reconnect(.rebuild)
        #expect(rig.graph.builds == 1)
    }
}

// MARK: - Rig

/// A graph builder without voice processing: it installs the session's tap
/// (kept so a test can deliver buffers into it) and records the graph as
/// started, or throws when told to.
final class FakeMicGraph: Sendable {
    static let input = DeviceFacts(id: 10, nominalRate: 48000)

    private struct State {
        var builds = 0
        var failuresRemaining = 0
        var tap: (@Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void)?
    }

    private let state = Mutex(State())

    var builds: Int {
        state.withLock { $0.builds }
    }

    func failNextBuilds(_ count: Int) {
        state.withLock { $0.failuresRemaining = count }
    }

    /// The `buildGraph` closure body. Runs on the engine's queue.
    func build(_ engine: LiveMicCaptureEngine) throws {
        let fails = state.withLock { locked -> Bool in
            locked.builds += 1
            guard locked.failuresRemaining > 0 else { return false }
            locked.failuresRemaining -= 1
            return true
        }
        if fails { throw CaptureError.micEngineFailed("fake graph build failed") }
        let tap = try engine.makeSessionTapHandler()
        state.withLock { $0.tap = tap }
        engine.recordGraphStarted(input: Self.input, route: nil)
    }

    /// Delivers one tone buffer into the current tap at host time `seconds`.
    func deliver(atSeconds seconds: UInt64) throws {
        let buffer = try MicCaptureTestHelpers.toneBuffer()
        guard let tap = state.withLock({ $0.tap }) else {
            Issue.record("No graph has installed a tap")
            return
        }
        tap(buffer, MicCaptureTestHelpers.timestamp(seconds: seconds))
    }
}

/// An engine on `FakeMicGraph` writing a temporary file.
private final class MicFailureRig: Sendable {
    let url = MicCaptureTestHelpers.temporaryRecording()
    let graph: FakeMicGraph
    let engine: LiveMicCaptureEngine

    init(settleTimeout: Duration) {
        let graph = FakeMicGraph()
        self.graph = graph
        engine = LiveMicCaptureEngine(
            encoder: .voice,
            buildGraph: { try graph.build($0) },
            voiceProcessingSettleTimeout: settleTimeout
        )
    }

    /// Expects the file to hold the buffer at 1 s, gap-fill silence and the
    /// buffer at `lastAt` s: so the later buffer went into the same file.
    func expectBothBuffers(lastAt seconds: Double) throws {
        let samples = try MicCaptureTestHelpers.decodedSamples(url)
        let rate = EncoderSettings.voice.processingFormat.sampleRate
        let bufferSeconds = 8192 / rate
        let expected = (seconds - 1 + bufferSeconds) * rate
        // Allow AAC priming and padding (~2048 frames).
        #expect(abs(Double(samples.count) - expected) < 3000, "decoded \(samples.count) frames, expected about \(Int(expected))")
        let tail = samples.suffix(Int(bufferSeconds * rate / 2))
        #expect((tail.map { abs($0) }.max() ?? 0) > 0.05, "the buffer after the reconnect is missing")
    }

    func dispose() {
        try? FileManager.default.removeItem(at: url)
    }
}

/// Reasons passed to `onNeedsReconnect`.
private final class ReasonLog: Sendable {
    private let reasons = Mutex<[String]>([])

    func append(_ reason: String) {
        reasons.withLock { $0.append(reason) }
    }

    var all: [String] {
        reasons.withLock { $0 }
    }
}
