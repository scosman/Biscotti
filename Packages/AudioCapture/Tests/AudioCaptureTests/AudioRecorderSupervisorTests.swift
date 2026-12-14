import Foundation
import Synchronization
import Testing
@testable import AudioCapture

/// How `AudioRecorder` owns its route supervisor: created at start, fed by
/// Force Reconnect and the engines' own failures, publishing its status
/// through `CaptureState`, and ended before the engines stop.
@Suite("AudioRecorder supervision")
struct AudioRecorderSupervisorTests {
    @Test("start registers the listeners once; stop removes them once and clears the engine callbacks")
    func listenerLifecycle() async throws {
        let ctx = try TestRecorderFactory.make()
        defer { TestRecorderFactory.cleanup(ctx) }

        try await ctx.recorder.start(paths: ctx.paths)
        #expect(ctx.eventSource.startCount == 1)
        #expect(ctx.micEngine.hasNeedsReconnectCallback)
        #expect(ctx.systemEngine.hasNeedsReconnectCallback)

        await ctx.recorder.stop()
        #expect(ctx.eventSource.stopCount == 1)
        #expect(!ctx.micEngine.hasNeedsReconnectCallback)
        #expect(!ctx.systemEngine.hasNeedsReconnectCallback)
        #expect(await ctx.recorder.pendingSupervisorEvents == 0)
    }

    @Test("forceReconnect rebuilds both engines, system first")
    func forceReconnectRebuildsBoth() async throws {
        let ctx = try TestRecorderFactory.make()
        defer { TestRecorderFactory.cleanup(ctx) }
        let order = TrackLog()
        ctx.systemEngine.setOnReconnect { order.append(.system) }
        ctx.micEngine.setOnReconnect { order.append(.mic) }

        try await ctx.recorder.start(paths: ctx.paths)
        await ctx.recorder.forceReconnect(reason: "test")
        await ctx.settle()
        await ctx.advance(.milliseconds(300))

        #expect(ctx.systemEngine.reconnectModes == [.rebuild])
        #expect(ctx.micEngine.reconnectModes == [.rebuild])
        #expect(order.all == [.system, .mic])
        #expect(ctx.systemEngine.startCount == 1)
        #expect(ctx.micEngine.startCount == 1)
        await ctx.recorder.stop()
    }

    @Test("forceReconnect is a no-op before start and after stop")
    func forceReconnectNeedsRecording() async throws {
        let ctx = try TestRecorderFactory.make()
        defer { TestRecorderFactory.cleanup(ctx) }

        await ctx.recorder.forceReconnect(reason: "before start")
        try await ctx.recorder.start(paths: ctx.paths)
        await ctx.recorder.stop()
        await ctx.recorder.forceReconnect(reason: "after stop")
        await ctx.advance(.seconds(1))

        #expect(ctx.systemEngine.reconnectCount == 0)
        #expect(ctx.micEngine.reconnectCount == 0)
    }

    @Test("an engine that released its hardware pokes the supervisor, which rebuilds it")
    func needsReconnectRebuildsReleasedEngine() async throws {
        let ctx = try TestRecorderFactory.make()
        defer { TestRecorderFactory.cleanup(ctx) }

        try await ctx.recorder.start(paths: ctx.paths)
        ctx.micEngine.setBuildInfo(nil)
        ctx.micEngine.triggerNeedsReconnect("mic recovery failed: test")
        await ctx.settle()
        await ctx.advance(.milliseconds(300))

        #expect(ctx.micEngine.reconnectModes == [.rebuild])
        #expect(ctx.systemEngine.reconnectCount == 0)
        await ctx.recorder.stop()
    }

    @Test("supervisor status reaches CaptureState while recording, and is cleared by stop")
    func statusReachesCaptureState() async throws {
        let ctx = try TestRecorderFactory.make()
        defer { TestRecorderFactory.cleanup(ctx) }

        try await ctx.recorder.start(paths: ctx.paths)
        let healthy = try #require(await ctx.currentState())
        #expect(healthy.state == .recording)
        #expect(healthy.warnings.isEmpty)

        // The system delivers nothing: stalled at the 4 s check (> 3 s), and
        // its rebuild brings no audio either.
        await ctx.advance(.seconds(4), silent: [.system])
        let stalled = try #require(await ctx.currentState())
        #expect(ctx.systemEngine.reconnectModes == [.rebuild])
        #expect(stalled.state == .reconnecting)
        #expect(stalled.warnings == .noSystemAudio)

        await ctx.recorder.stop()
        let stopped = try #require(await ctx.currentState())
        #expect(!stopped.isRecording)
        #expect(stopped.state == .recording)
        #expect(stopped.warnings.isEmpty)
    }
}

/// The tracks whose engines reconnected, in order.
private final class TrackLog: Sendable {
    private let tracks = Mutex<[Track]>([])

    func append(_ track: Track) {
        tracks.withLock { $0.append(track) }
    }

    var all: [Track] {
        tracks.withLock { $0 }
    }
}
