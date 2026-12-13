import Foundation
import Testing
@testable import AudioCapture

/// Default-device changes reach the engines through the recorder's route
/// supervisor: a listener poke, the 300 ms debounce, then a reconnect of the
/// affected engine only, which preserves its file. Times in comments are
/// seconds since the poke.
@Suite("RouteChangeTests")
struct RouteChangeTests {
    private struct ReconnectFailed: Error {}

    private static let outputChanged = SupervisorHarness.outputChanged
    private static let inputChanged = SupervisorHarness.inputChanged
    private static let debounce = Duration.milliseconds(300)

    @Test("Output change reconnects system capture without stop/start (file-preserving)")
    func outputChangeReconnectsSystemCapture() async throws {
        let ctx = try TestRecorderFactory.make()
        defer { TestRecorderFactory.cleanup(ctx) }

        try await ctx.recorder.start(paths: ctx.paths)
        #expect(ctx.systemEngine.startCount == 1)
        #expect(ctx.micEngine.startCount == 1)

        await ctx.fire(Self.outputChanged)
        await ctx.advance(Self.debounce)

        // System engine should have been reconnected, NOT stopped and restarted.
        // reconnect() preserves the audio file; stop()+start() would erase it.
        #expect(ctx.systemEngine.reconnectModes == [.followRoute])
        #expect(ctx.systemEngine.stopCount == 0, "stop() must NOT be called on route change (would erase file)")
        #expect(ctx.systemEngine.startCount == 1, "start() must NOT be called on route change (would erase file)")

        // Mic engine should NOT have been touched.
        #expect(ctx.micEngine.stopCount == 0)
        #expect(ctx.micEngine.startCount == 1)
        #expect(ctx.micEngine.reconnectCount == 0)

        // isRecording stays true throughout.
        #expect(await ctx.currentState()?.isRecording == true)
        await ctx.recorder.stop()
    }

    @Test("Input change reconnects mic capture without stop/start (file-preserving)")
    func inputChangeReconnectsMicCapture() async throws {
        let ctx = try TestRecorderFactory.make()
        defer { TestRecorderFactory.cleanup(ctx) }

        try await ctx.recorder.start(paths: ctx.paths)

        await ctx.fire(Self.inputChanged)
        await ctx.advance(Self.debounce)

        #expect(ctx.micEngine.reconnectModes == [.followRoute])
        #expect(ctx.micEngine.stopCount == 0, "stop() must NOT be called on input change (would erase file)")
        #expect(ctx.micEngine.startCount == 1, "start() must NOT be called on input change (would erase file)")

        // System engine should NOT have been touched.
        #expect(ctx.systemEngine.stopCount == 0)
        #expect(ctx.systemEngine.startCount == 1)
        #expect(ctx.systemEngine.reconnectCount == 0)

        #expect(await ctx.currentState()?.isRecording == true)
        await ctx.recorder.stop()
    }

    @Test("Multiple route changes all use reconnect (no file erasure)")
    func multipleRouteChanges() async throws {
        let ctx = try TestRecorderFactory.make()
        defer { TestRecorderFactory.cleanup(ctx) }

        try await ctx.recorder.start(paths: ctx.paths)

        await ctx.fire(Self.outputChanged)
        await ctx.advance(.seconds(1))
        await ctx.fire(Self.inputChanged)
        await ctx.advance(.seconds(1))

        // Each engine was reconnected once, for its own change.
        #expect(ctx.systemEngine.reconnectCount == 1)
        #expect(ctx.systemEngine.stopCount == 0)
        #expect(ctx.systemEngine.startCount == 1)
        #expect(ctx.micEngine.reconnectCount == 1)
        #expect(ctx.micEngine.stopCount == 0)
        #expect(ctx.micEngine.startCount == 1)

        #expect(await ctx.currentState()?.isRecording == true)
        await ctx.recorder.stop()
    }

    @Test("Route change does nothing when not recording")
    func routeChangeWhileNotRecording() async throws {
        let ctx = try TestRecorderFactory.make()
        defer { TestRecorderFactory.cleanup(ctx) }

        // Not started: no supervisor has registered for listener pokes, so
        // a listener firing now reaches nothing.
        ctx.eventSource.fire(Self.outputChanged)
        ctx.eventSource.fire(Self.inputChanged)
        await ctx.advance(.seconds(1))

        #expect(ctx.eventSource.startCount == 0)
        #expect(ctx.systemEngine.startCount == 0)
        #expect(ctx.micEngine.startCount == 0)
        #expect(ctx.systemEngine.reconnectCount == 0)
        #expect(ctx.micEngine.reconnectCount == 0)
    }

    // MARK: - Reconnect retry

    @Test("Transient reconnect failure retries and succeeds")
    func transientReconnectFailureRetries() async throws {
        let ctx = try TestRecorderFactory.make()
        defer { TestRecorderFactory.cleanup(ctx) }

        try await ctx.recorder.start(paths: ctx.paths)
        ctx.systemEngine.setTransientReconnectError(ReconnectFailed(), failureCount: 1)

        await ctx.fire(Self.outputChanged)
        await ctx.advance(.milliseconds(600)) // 0.3 fails; retried at 0.6
        #expect(ctx.systemEngine.reconnectCount == 2)

        await ctx.advance(.seconds(1)) // audio flows again
        let state = try #require(await ctx.currentState())
        #expect(state.isRecording)
        #expect(state.state == .recording)
        #expect(state.warnings.isEmpty)
        await ctx.recorder.stop()
    }

    @Test("Permanent system reconnect failure keeps retrying; the mic is untouched")
    func permanentReconnectFailureKeepsRetrying() async throws {
        let ctx = try TestRecorderFactory.make()
        defer { TestRecorderFactory.cleanup(ctx) }

        try await ctx.recorder.start(paths: ctx.paths)
        ctx.systemEngine.setReconnectError(ReconnectFailed())

        await ctx.fire(Self.outputChanged)
        await ctx.advance(.seconds(5), silent: [.system])

        // 0.3, then after 0.3, 0.3 and every 2 s: 0.6, 0.9, 2.9, 4.9. Main
        // gave up after three attempts; the supervisor never does.
        #expect(ctx.systemEngine.reconnectCount == 5)
        #expect(ctx.micEngine.stopCount == 0)
        #expect(ctx.micEngine.reconnectCount == 0)
        let state = try #require(await ctx.currentState())
        #expect(state.state == .reconnecting)
        #expect(state.warnings == .noSystemAudio)
        await ctx.recorder.stop()
    }

    /// A reconnect that is still rebuilding the tap when the user stops must
    /// end first: otherwise it can create hardware after `stop()` closed the
    /// file, and nothing would tear that hardware down.
    @Test("stop() ends a reconnect in progress before stopping the engines")
    func stopWaitsForReconnectInProgress() async throws {
        let ctx = try TestRecorderFactory.make()
        defer { TestRecorderFactory.cleanup(ctx) }

        try await ctx.recorder.start(paths: ctx.paths)
        ctx.systemEngine.setReconnectHangs(true)

        await ctx.fire(Self.outputChanged)
        await ctx.advance(Self.debounce)
        #expect(ctx.systemEngine.isReconnectHanging)
        await ctx.recorder.stop()

        #expect(ctx.systemEngine.reconnectCount == 1)
        #expect(ctx.systemEngine.stopCount == 1)
        #expect(ctx.systemEngine.stopsDuringReconnect == 0, "stop() reached the engine while its reconnect was still running")
    }

    /// Main's #123 case: an attempt that keeps running after cancellation (a
    /// tap build already under way) must still finish before the engines stop.
    @Test("stop() waits for a reconnect that does not honour cancellation")
    func stopWaitsForUncancellableReconnect() async throws {
        let ctx = try TestRecorderFactory.make()
        defer { TestRecorderFactory.cleanup(ctx) }

        try await ctx.recorder.start(paths: ctx.paths)
        ctx.systemEngine.setReconnectDuration(.milliseconds(400)) // detached sleep: not cancelled
        await ctx.fire(Self.outputChanged)
        await ctx.clock.advance(by: Self.debounce) {} // fire the debounce; don't wait for the attempt
        try await waitUntil { ctx.systemEngine.reconnectCount == 1 }
        await ctx.recorder.stop()

        #expect(ctx.systemEngine.stopCount == 1)
        #expect(ctx.systemEngine.stopsDuringReconnect == 0, "stop() reached the engine while its reconnect was still running")
    }

    // MARK: - Mic reconnect retry

    @Test("Transient mic reconnect failure retries and succeeds")
    func transientMicReconnectFailureRetries() async throws {
        let ctx = try TestRecorderFactory.make()
        defer { TestRecorderFactory.cleanup(ctx) }

        try await ctx.recorder.start(paths: ctx.paths)
        ctx.micEngine.setTransientReconnectError(CaptureError.micEngineFailed("transient"), failureCount: 1)

        await ctx.fire(Self.inputChanged)
        await ctx.advance(.milliseconds(600))
        #expect(ctx.micEngine.reconnectCount == 2)
        #expect(ctx.micEngine.reconnectModes == [.followRoute, .rebuild])

        await ctx.advance(.seconds(1))
        let state = try #require(await ctx.currentState())
        #expect(state.isRecording)
        #expect(state.state == .recording)
        await ctx.recorder.stop()
    }

    @Test("Permanent mic reconnect failure keeps retrying; the system is untouched")
    func permanentMicReconnectFailureKeepsRetrying() async throws {
        let ctx = try TestRecorderFactory.make()
        defer { TestRecorderFactory.cleanup(ctx) }

        try await ctx.recorder.start(paths: ctx.paths)
        ctx.micEngine.setReconnectError(CaptureError.micEngineFailed("permanent"))

        await ctx.fire(Self.inputChanged)
        await ctx.advance(.seconds(5), silent: [.mic])

        #expect(ctx.micEngine.reconnectCount == 5)
        #expect(ctx.systemEngine.stopCount == 0)
        #expect(ctx.systemEngine.reconnectCount == 0)
        #expect(await ctx.currentState()?.warnings == .noMicAudio)
        await ctx.recorder.stop()
    }

    @Test("Reconnect distinguishes from initial start -- only start creates file")
    func reconnectDistinguishedFromStart() async throws {
        let ctx = try TestRecorderFactory.make()
        defer { TestRecorderFactory.cleanup(ctx) }

        try await ctx.recorder.start(paths: ctx.paths)

        // Initial start: start() called once, no reconnect.
        #expect(ctx.systemEngine.startCount == 1)
        #expect(ctx.systemEngine.reconnectCount == 0)
        #expect(ctx.micEngine.startCount == 1)
        #expect(ctx.micEngine.reconnectCount == 0)

        // Output route change: system reconnect called, NOT start.
        await ctx.fire(Self.outputChanged)
        await ctx.advance(.seconds(1))
        #expect(ctx.systemEngine.startCount == 1, "start() creates/erases the file -- must only be called once")
        #expect(ctx.systemEngine.reconnectCount == 1, "reconnect() preserves the file")

        // Input route change: mic reconnect called, NOT start.
        await ctx.fire(Self.inputChanged)
        await ctx.advance(.seconds(1))
        #expect(ctx.micEngine.startCount == 1, "start() creates/erases the file -- must only be called once")
        #expect(ctx.micEngine.reconnectCount == 1, "reconnect() preserves the file")

        // Second output route change.
        await ctx.fire(Self.outputChanged)
        await ctx.advance(.seconds(1))
        #expect(ctx.systemEngine.startCount == 1, "start() still only called once")
        #expect(ctx.systemEngine.reconnectCount == 2, "reconnect() called for each route change")
        await ctx.recorder.stop()
    }
}
