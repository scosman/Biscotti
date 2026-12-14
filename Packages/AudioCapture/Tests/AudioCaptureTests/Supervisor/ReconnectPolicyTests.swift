import Testing
@testable import AudioCapture

@Suite("ReconnectPolicy")
struct ReconnectPolicyTests {
    private static let second: UInt64 = 1_000_000_000
    private static let now: UInt64 = 100 * second

    /// A healthy engine of `track`, built for the standard route, with a
    /// buffer just now. Tests change one thing at a time.
    private func input(_ track: Track) -> DecisionInput {
        DecisionInput(
            track: track,
            snapshot: SupervisorHarness.snapshot,
            built: track == .mic ? SupervisorHarness.micBuild : SupervisorHarness.systemBuild,
            epochStale: false,
            requestedMode: .followRoute,
            health: TrackHealthReading(lastBufferHostNanos: Self.now, zeroRunStartHostNanos: nil),
            stallBaseNanos: Self.now - 10 * Self.second,
            nowNanos: Self.now,
            timing: SupervisorTiming()
        )
    }

    private func decide(_ track: Track, _ change: (inout DecisionInput) -> Void) -> ReconnectDecision {
        var value = input(track)
        change(&value)
        return ReconnectPolicy.decide(value)
    }

    @Test("a healthy, current engine is kept", arguments: [Track.mic, .system])
    func keepsHealthy(track: Track) {
        #expect(ReconnectPolicy.decide(input(track)) == .keep)
    }

    @Test("no hardware built rebuilds", arguments: [Track.mic, .system])
    func noHardware(track: Track) {
        #expect(decide(track) { $0.built = nil } == .reconnect(.rebuild, .noHardware))
    }

    @Test("a stale epoch reconnects with the requested mode", arguments: [Track.mic, .system])
    func structural(track: Track) {
        #expect(decide(track) { $0.epochStale = true } == .reconnect(.followRoute, .structural))
        #expect(decide(track) {
            $0.epochStale = true
            $0.requestedMode = .rebuild
        } == .reconnect(.rebuild, .structural))
    }

    @Test("mic follows a switched default input")
    func micDeviceSwitched() {
        let decision = decide(.mic) { $0.snapshot.input = DeviceFacts(id: 11, nominalRate: 48000) }
        #expect(decision == .reconnect(.followRoute, .deviceSwitched))
    }

    @Test("system follows a switched default output")
    func systemDeviceSwitched() {
        let decision = decide(.system) { $0.snapshot.output = DeviceFacts(id: 21, nominalRate: 48000) }
        #expect(decision == .reconnect(.followRoute, .deviceSwitched))
    }

    @Test("the mic ignores output changes and the tap; the system ignores input changes")
    func eachTrackReadsItsOwnDevice() {
        #expect(decide(.mic) {
            $0.snapshot.output = DeviceFacts(id: 21, nominalRate: 44100)
            $0.snapshot.tapFormat = TapShape(sampleRate: 44100, channels: 1)
        } == .keep)
        #expect(decide(.system) { $0.snapshot.input = DeviceFacts(id: 11, nominalRate: 16000) } == .keep)
    }

    @Test("a nominal-rate change of at least 1 Hz rebuilds", arguments: [Track.mic, .system])
    func rateChanged(track: Track) {
        let changed = decide(track) { value in
            let facts = DeviceFacts(id: track == .mic ? 10 : 20, nominalRate: 47999)
            if track == .mic { value.snapshot.input = facts } else { value.snapshot.output = facts }
        }
        #expect(changed == .reconnect(.rebuild, .deviceRateChanged))

        let jitter = decide(track) { value in
            let facts = DeviceFacts(id: track == .mic ? 10 : 20, nominalRate: 48000.5)
            if track == .mic { value.snapshot.input = facts } else { value.snapshot.output = facts }
        }
        #expect(jitter == .keep)
    }

    @Test("our own output-rate change rebuilds the system engine and keeps the mic")
    func ownOutputRateChange() {
        let ownChange: (inout DecisionInput) -> Void = { $0.snapshot.output = DeviceFacts(id: 20, nominalRate: 24000) }
        #expect(decide(.system, ownChange) == .reconnect(.rebuild, .deviceRateChanged))
        #expect(decide(.mic, ownChange) == .keep)
    }

    @Test("a tap format change rebuilds the system engine")
    func tapFormatChanged() {
        #expect(decide(.system) { $0.snapshot.tapFormat = TapShape(sampleRate: 44100, channels: 2) }
            == .reconnect(.rebuild, .tapFormatChanged))
        #expect(decide(.system) { $0.snapshot.tapFormat = TapShape(sampleRate: 48000, channels: 1) }
            == .reconnect(.rebuild, .tapFormatChanged))
        #expect(decide(.system) { $0.snapshot.tapFormat = TapShape(sampleRate: 48000.4, channels: 2) } == .keep)
    }

    @Test("unreadable values never reconnect", arguments: [Track.mic, .system])
    func unreadableValues(track: Track) {
        #expect(decide(track) { $0.snapshot = RouteSnapshot() } == .keep)
        #expect(decide(track) {
            $0.snapshot.input?.nominalRate = nil
            $0.snapshot.output?.nominalRate = nil
        } == .keep)
        #expect(decide(track) {
            $0.built?.device.nominalRate = nil
            $0.snapshot.input?.nominalRate = 16000
            $0.snapshot.output?.nominalRate = 16000
        } == .keep)
        #expect(decide(track) {
            $0.built?.tapFormat = nil
            $0.snapshot.tapFormat = TapShape(sampleRate: 44100, channels: 1)
        } == .keep)
    }

    @Test("stalled after more than 3 s without a buffer", arguments: [Track.mic, .system])
    func stalled(track: Track) {
        let atLimit = decide(track) { $0.health.lastBufferHostNanos = Self.now - 3 * Self.second }
        #expect(atLimit == .keep)
        let past = decide(track) { $0.health.lastBufferHostNanos = Self.now - 4 * Self.second }
        #expect(past == .reconnect(.rebuild, .stalled(seconds: 4)))
        let neverHadBuffer = decide(track) { $0.health = TrackHealthReading() }
        #expect(neverHadBuffer == .reconnect(.rebuild, .stalled(seconds: 10)))
    }

    @Test("the stall is counted from the later of the last buffer and the stall base")
    func stallCountsFromStallBase() {
        let afterReconnect = decide(.mic) {
            $0.health.lastBufferHostNanos = Self.now - 20 * Self.second
            $0.stallBaseNanos = Self.now - 2 * Self.second
        }
        #expect(afterReconnect == .keep)
        let baseInFuture = decide(.mic) {
            $0.health = TrackHealthReading()
            $0.stallBaseNanos = Self.now + Self.second
        }
        #expect(baseInFuture == .keep)
    }

    @Test("exact zeros with buffers flowing never reconnect")
    func silenceIsNotAStall() {
        let silent = decide(.mic) { $0.health.zeroRunStartHostNanos = Self.now - 60 * Self.second }
        #expect(silent == .keep)
    }

    @Test("rules apply in order: hardware, epoch, device, rate, tap, stall")
    func precedence() {
        var value = input(.system)
        value.health = TrackHealthReading()
        value.snapshot.tapFormat = TapShape(sampleRate: 44100, channels: 2)
        #expect(ReconnectPolicy.decide(value) == .reconnect(.rebuild, .tapFormatChanged))
        value.snapshot.output = DeviceFacts(id: 20, nominalRate: 44100)
        #expect(ReconnectPolicy.decide(value) == .reconnect(.rebuild, .deviceRateChanged))
        value.snapshot.output = DeviceFacts(id: 21, nominalRate: 44100)
        #expect(ReconnectPolicy.decide(value) == .reconnect(.followRoute, .deviceSwitched))
        value.epochStale = true
        value.requestedMode = .rebuild
        #expect(ReconnectPolicy.decide(value) == .reconnect(.rebuild, .structural))
        value.built = nil
        #expect(ReconnectPolicy.decide(value) == .reconnect(.rebuild, .noHardware))
    }
}
