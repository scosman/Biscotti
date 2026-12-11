import Foundation
import Synchronization
import Testing
@testable import AudioCapture

/// How the recorder schedules reconnects from its two triggers (the
/// device-change stream and the stall watchdog): one at a time, never after
/// `stop()`, and with a backoff while stall reconnects bring no audio back.
@Suite("SystemReconnectSchedulingTests")
struct SystemReconnectSchedulingTests {
    private static let fast = SystemStreamWatchdog.Configuration(
        stallWindow: .milliseconds(100),
        pollInterval: .milliseconds(25),
        reconnectCooldown: .seconds(10)
    )

    /// Stall window 100 ms, base cooldown 500 ms.
    private static let backoff = SystemStreamWatchdog.Configuration(
        stallWindow: .milliseconds(100),
        pollInterval: .milliseconds(25),
        reconnectCooldown: .milliseconds(500),
        maxReconnectCooldown: .seconds(10)
    )

    /// Keeps the mic audibly live for `duration`. With `systemZeros`, the
    /// system delivers zero-filled buffers; otherwise it delivers nothing.
    private func keepMicLive(
        _ ctx: TestRecorderFactory.Components,
        for duration: Duration,
        systemZeros: Bool = false
    ) async throws {
        let deadline = ContinuousClock.now + duration
        while ContinuousClock.now < deadline {
            ctx.micEngine.simulateBuffer(audible: true)
            if systemZeros { ctx.systemEngine.simulateBuffer(audible: false) }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    /// Keeps the mic audibly live (system silent) until `condition` holds.
    private func keepMicLive(
        _ ctx: TestRecorderFactory.Components,
        until condition: () -> Bool,
        timeout: Duration = .seconds(3)
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else { throw WaitTimeout() }
            ctx.micEngine.simulateBuffer(audible: true)
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    // MARK: - Backoff

    @Test("Stall reconnects back off while the system stream stays silent")
    func stallReconnectsBackOff() async throws {
        let ctx = try TestRecorderFactory.make(watchdog: Self.backoff)
        defer { TestRecorderFactory.cleanup(ctx) }

        try await ctx.recorder.start(paths: ctx.paths)
        try await keepMicLive(ctx, until: { ctx.systemEngine.reconnectCount == 2 })

        // The third may not come before 1 s (doubled cooldown). Without the
        // backoff it would land after 500 ms.
        try await keepMicLive(ctx, for: .milliseconds(750))
        #expect(ctx.systemEngine.reconnectCount == 2)

        await ctx.recorder.stop()
    }

    @Test("System audio after a stall reconnect resets the backoff")
    func recoveredStreamResetsBackoff() async throws {
        let ctx = try TestRecorderFactory.make(watchdog: Self.backoff)
        defer { TestRecorderFactory.cleanup(ctx) }

        try await ctx.recorder.start(paths: ctx.paths)
        try await keepMicLive(ctx, until: { ctx.systemEngine.reconnectCount == 2 })

        // The rebuilt tap delivers audio, then goes silent again. The base
        // 500 ms cooldown applies again, not the doubled 1 s.
        ctx.systemEngine.simulateBuffer(audible: true)
        let beforeSilence = ctx.systemEngine.reconnectCount
        try await keepMicLive(ctx, for: .milliseconds(750))
        #expect(beforeSilence == 2)
        #expect(ctx.systemEngine.reconnectCount == 3, "a recovered stream gets the base cooldown again")

        await ctx.recorder.stop()
    }

    // MARK: - All-zero system audio

    @Test("All-zero system audio reconnects only while another process plays audio")
    func allZeroNeedsOtherAudio() async throws {
        let otherAudioPlaying = Mutex(false)
        let ctx = try TestRecorderFactory.make(
            watchdog: SystemStreamWatchdog.Configuration(stallWindow: .milliseconds(250), pollInterval: .milliseconds(25), reconnectCooldown: .seconds(10)),
            isOtherAudioPlaying: { otherAudioPlaying.withLock { $0 } }
        )
        defer { TestRecorderFactory.cleanup(ctx) }

        try await ctx.recorder.start(paths: ctx.paths)

        // In-person meeting: nothing plays, the tap delivers exact zeros.
        try await keepMicLive(ctx, for: .milliseconds(400), systemZeros: true)
        #expect(ctx.systemEngine.reconnectCount == 0)

        // A call plays audio, but the tap still delivers only zeros.
        otherAudioPlaying.withLock { $0 = true }
        try await keepMicLive(ctx, for: .milliseconds(300), systemZeros: true)
        #expect(ctx.systemEngine.reconnectCount == 1)

        await ctx.recorder.stop()
    }

    // MARK: - Serialization and stop

    @Test("stop() waits for a watchdog reconnect in progress, and no reconnect follows it")
    func stopWaitsForWatchdogReconnect() async throws {
        let ctx = try TestRecorderFactory.make(watchdog: Self.fast)
        defer { TestRecorderFactory.cleanup(ctx) }

        try await ctx.recorder.start(paths: ctx.paths)
        ctx.systemEngine.setReconnectDuration(.milliseconds(600))
        try await keepMicLive(ctx, until: { ctx.systemEngine.reconnectCount == 1 })

        await ctx.recorder.stop()
        #expect(ctx.systemEngine.stopsDuringReconnect == 0, "stop() reached the engine while its reconnect was still running")

        try await keepMicLive(ctx, for: .milliseconds(200))
        ctx.deviceChangeProvider.send(.outputChanged)
        try await Task.sleep(for: .milliseconds(100))
        #expect(ctx.systemEngine.reconnectCount == 1)
        #expect(ctx.systemEngine.stopCount == 1)
    }

    @Test("An output change during a watchdog reconnect runs once more afterwards, never concurrently")
    func outputChangeDuringWatchdogReconnectIsSerialized() async throws {
        let ctx = try TestRecorderFactory.make(watchdog: Self.fast)
        defer { TestRecorderFactory.cleanup(ctx) }

        try await ctx.recorder.start(paths: ctx.paths)
        try await ctx.deviceChangeProvider.waitUntilReady()
        ctx.systemEngine.setReconnectDuration(.milliseconds(600))
        try await keepMicLive(ctx, until: { ctx.systemEngine.reconnectCount == 1 })

        // Two notifications arrive mid-reconnect: one more reconnect covers both.
        ctx.deviceChangeProvider.send(.outputChanged)
        ctx.deviceChangeProvider.send(.outputChanged)
        try await waitUntil(timeout: .seconds(3)) { ctx.systemEngine.reconnectCount == 2 }
        try await waitUntil(timeout: .seconds(3)) { !ctx.systemEngine.isReconnecting }
        try await Task.sleep(for: .milliseconds(300))

        #expect(ctx.systemEngine.reconnectCount == 2)
        #expect(ctx.systemEngine.overlappingReconnects == 0)
        #expect(ctx.systemEngine.startCount == 1)
        #expect(ctx.systemEngine.stopCount == 0)

        await ctx.recorder.stop()
    }

    @Test("A stall during a route-change reconnect is dropped, never run concurrently")
    func stallDuringRouteReconnectIsDropped() async throws {
        let ctx = try TestRecorderFactory.make(watchdog: Self.fast)
        defer { TestRecorderFactory.cleanup(ctx) }

        try await ctx.recorder.start(paths: ctx.paths)
        try await ctx.deviceChangeProvider.waitUntilReady()
        ctx.systemEngine.setReconnectDuration(.milliseconds(1000))

        ctx.deviceChangeProvider.send(.outputChanged)
        try await waitUntil { ctx.systemEngine.isReconnecting }
        // The mic is live and the system silent for longer than the stall
        // window while the route-change reconnect runs.
        try await keepMicLive(ctx, for: .milliseconds(500))
        #expect(ctx.systemEngine.reconnectCount == 1)
        #expect(ctx.systemEngine.overlappingReconnects == 0)

        await ctx.recorder.stop()
    }

    @Test("A mic reconnect waits for a watchdog system reconnect in flight")
    func micReconnectWaitsForSystemReconnect() async throws {
        let ctx = try TestRecorderFactory.make(watchdog: Self.fast)
        defer { TestRecorderFactory.cleanup(ctx) }
        let systemBusyAtMicReconnect = Mutex<Bool?>(nil)
        let systemEngine = ctx.systemEngine
        ctx.micEngine.onReconnect = {
            systemBusyAtMicReconnect.withLock { $0 = systemEngine.isReconnecting }
        }

        try await ctx.recorder.start(paths: ctx.paths)
        try await ctx.deviceChangeProvider.waitUntilReady()
        ctx.systemEngine.setReconnectDuration(.milliseconds(600))
        try await keepMicLive(ctx, until: { ctx.systemEngine.isReconnecting })

        ctx.deviceChangeProvider.send(.inputChanged)
        try await waitUntil(timeout: .seconds(3)) { ctx.micEngine.reconnectCount == 1 }

        let systemBusy = systemBusyAtMicReconnect.withLock { $0 }
        #expect(systemBusy == false, "the mic reconnect started while the system reconnect was running")
        #expect(ctx.systemEngine.reconnectCount == 1)

        await ctx.recorder.stop()
    }

    @Test("The watchdog does not reconnect the system while a mic reconnect runs")
    func watchdogWaitsForMicReconnect() async throws {
        let ctx = try TestRecorderFactory.make(watchdog: Self.fast)
        defer { TestRecorderFactory.cleanup(ctx) }
        let micBusyAtSystemReconnect = Mutex<Bool?>(nil)
        let micEngine = ctx.micEngine
        ctx.systemEngine.onReconnect = {
            micBusyAtSystemReconnect.withLock { $0 = micEngine.isReconnecting }
        }

        try await ctx.recorder.start(paths: ctx.paths)
        try await ctx.deviceChangeProvider.waitUntilReady()
        ctx.micEngine.setReconnectDuration(.milliseconds(600))

        ctx.deviceChangeProvider.send(.inputChanged)
        try await waitUntil { ctx.micEngine.isReconnecting }
        // Longer than the stall window, while the mic reconnect runs.
        try await keepMicLive(ctx, for: .milliseconds(300))
        #expect(ctx.systemEngine.reconnectCount == 0)

        // Once the mic reconnect is done, the stalled system stream is rebuilt.
        try await keepMicLive(ctx, until: { ctx.systemEngine.reconnectCount == 1 })
        let micBusy = micBusyAtSystemReconnect.withLock { $0 }
        #expect(micBusy == false, "the system reconnect started while the mic reconnect was running")

        await ctx.recorder.stop()
    }
}
