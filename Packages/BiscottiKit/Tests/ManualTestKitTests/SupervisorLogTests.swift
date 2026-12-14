import Foundation
import ManualTestKit
import Testing

/// The sample messages copy the formats in `Packages/AudioCapture`
/// (`RouteSupervisor`, `CoreAudioEventSource`, `MicCaptureSession`,
/// `SystemGapFillWriter`, `LiveMicCaptureEngine`).
@Suite("Supervisor log parsing")
struct SupervisorLogTests {
    @Test("Parses each event the checks use")
    func parsesEvents() {
        let cases: [(String, SupervisorLogEvent)] = [
            ("Reconnect mic start: mode=followRoute reason=structural poke attempt=1", .reconnectStart(.mic, reason: "structural poke")),
            (
                "Reconnect system start: mode=rebuild reason=structural poke while waiting for audio attempt=2",
                .reconnectStart(.system, reason: "structural poke while waiting for audio")
            ),
            ("Reconnect system start: mode=rebuild reason=retry 3 attempt=3", .reconnectStart(.system, reason: "retry 3")),
            ("Reconnect system start: mode=rebuild reason=stalled 3.2s attempt=1", .reconnectStart(.system, reason: "stalled 3.2s")),
            ("Reconnect mic recovered after 1.25s, 2 attempt(s)", .reconnectRecovered(.mic)),
            ("First mic buffer delivered -- anchor=81234.567890s", .firstMicBuffer),
            ("Poke: default input changed structural=[mic] mode=followRoute", .poke(reason: "default input changed")),
            ("Poke: coreaudiod restarted structural=[mic,system] mode=rebuild", .poke(reason: "coreaudiod restarted")),
            ("Poke: mic recovery failed: boom structural=[] mode=followRoute", .poke(reason: "mic recovery failed: boom")),
            ("Mic gap fill: 2.512s (60288 frames)", .gapFill(.mic, seconds: 2.512)),
            ("System gap fill: 0.3s (7200 frames)", .gapFill(.system, seconds: 0.3)),
            ("Listener failed: default output device; retrying at each check", .listenerFailed(name: "default output device")),
            ("Listener recovered: default output device", .listenerRecovered(name: "default output device")),
            (
                "Mic output rate request: device=91, from=24000.0, target=48000.0, status=0",
                .micOutputRateRequest
            )
        ]
        for (message, expected) in cases {
            #expect(SupervisorLogEvent(message: message) == expected, "\(message)")
        }
    }

    @Test("Ignores lines the checks do not use")
    func ignoresOthers() {
        let messages = [
            "Supervisor started",
            "Check system: keep",
            "Check system: reconnect (device rate changed) mode=rebuild built=#91@48000.0Hz current=#91@44100.0Hz",
            "Reconnect system returned in 0.20s; waiting for audio",
            "Reconnect system failed (attempt 1): no audio within 3.00s of reconnecting; next in 0.30s",
            "Status: reconnecting warnings=[] raised=[] cleared=[]",
            "Listener registered: default input device",
            "Poke for mic arrived during its reconnect; the route is compared at the next check"
        ]
        for message in messages {
            #expect(SupervisorLogEvent(message: message) == nil, "\(message)")
        }
    }

    @Test("Reconnect reasons per track, optionally from a time on")
    func reconnectReasons() {
        let log = SupervisorLog(
            lines: ScenarioFixtures.lines(
                ScenarioFixtures.reconnect("mic", time: 2, reason: "structural poke"),
                ScenarioFixtures.reconnect("system", time: 5, reason: "device rate changed", mode: "rebuild"),
                ScenarioFixtures.reconnect("mic", time: 9, reason: "retry 2", mode: "rebuild")
            )
        )
        #expect(log.reconnectReasons(.mic) == ["structural poke", "retry 2"])
        #expect(log.reconnectReasons(.mic, after: 3) == ["retry 2"])
        #expect(log.reconnectReasons(.system) == ["device rate changed"])
    }

    @Test("A track is unrecovered when its latest start has no later recovered")
    func unrecovered() {
        let lines = ScenarioFixtures.reconnect("mic", time: 2, reason: "structural poke") + [
            ScenarioFixtures.line(4, "Reconnect system start: mode=rebuild reason=stalled 3.1s attempt=1"),
            ScenarioFixtures.line(7, "Reconnect system failed (attempt 1): no audio within 3.00s of reconnecting; next in 0.30s"),
            ScenarioFixtures.line(7.3, "Reconnect system start: mode=rebuild reason=retry 2 attempt=2")
        ]
        let log = SupervisorLog(lines: lines)
        #expect(log.unrecoveredTracks() == [.system])
        #expect(log.unrecoveredTracks(after: 10).isEmpty)
        #expect(log.recovered(.mic, after: 1))
        #expect(!log.recovered(.mic, after: 3))
        #expect(!log.recovered(.system, after: 0))
    }

    @Test("Track start is the last first-mic-buffer line at or before recording start")
    func trackStart() {
        let mic = "LiveMicCapture"
        let log = SupervisorLog(lines: [
            ScenarioFixtures.line(-3.9, "First mic buffer delivered -- anchor=100.0s", category: mic),
            ScenarioFixtures.line(-0.4, "First mic buffer delivered -- anchor=103.5s", category: mic),
            ScenarioFixtures.line(12, "First mic buffer delivered -- anchor=116.0s", category: mic)
        ])
        #expect(log.trackStart == -0.4)
        #expect(SupervisorLog(lines: []).trackStart == 0)
    }

    @Test("Pokes, gap fills, listener failures and output-rate requests")
    func otherQueries() {
        let log = SupervisorLog(lines: [
            ScenarioFixtures.poke(3, "default input changed", structural: "mic"),
            ScenarioFixtures.poke(8, "default input changed", structural: "mic"),
            ScenarioFixtures.poke(9, "default output changed", structural: "system"),
            ScenarioFixtures.line(4, "Mic gap fill: 2.4s (57600 frames)", category: "LiveMicCapture"),
            ScenarioFixtures.line(9, "Mic gap fill: 1.1s (26400 frames)", category: "LiveMicCapture"),
            ScenarioFixtures.line(9.5, "System gap fill: 0.25s (6000 frames)", category: "SystemGapFill"),
            ScenarioFixtures.line(10, "Listener failed: default output device; retrying at each check"),
            ScenarioFixtures.line(10, "Listener failed: default input device; retrying at each check"),
            ScenarioFixtures.line(11, "Listener recovered: default input device"),
            ScenarioFixtures.line(12, "Mic output rate request: device=91, from=24000.0, target=48000.0, status=0", category: "LiveMicCapture")
        ])
        #expect(log.pokeTimes("default input changed") == [3, 8])
        #expect(log.pokeTimes("coreaudiod restarted").isEmpty)
        #expect(log.gapFills(.mic) == [2.4, 1.1])
        #expect(log.gapFills(.system) == [0.25])
        #expect(log.unresolvedListenerFailures == ["default output device"])
        #expect(log.micOutputRateRequests == 1)
    }

    @Test("The excerpt keeps Supervisor lines and parsed events, timed, latest first kept")
    func excerpt() {
        let log = SupervisorLog(lines: [
            ScenarioFixtures.line(-0.5, "Supervisor started"),
            ScenarioFixtures.line(1, "[diag] system heartbeat: frames=1", category: "LiveSystemCapture"),
            ScenarioFixtures.line(2, "Mic gap fill: 0.5s (12000 frames)", category: "LiveMicCapture"),
            ScenarioFixtures.line(3, "Check mic: keep")
        ])
        #expect(log.excerpt() == """
           -0.50s [Supervisor] Supervisor started
           +2.00s [LiveMicCapture] Mic gap fill: 0.5s (12000 frames)
           +3.00s [Supervisor] Check mic: keep
        """)
        #expect(log.excerpt(limit: 1) == """
        (2 earlier lines omitted)
           +3.00s [Supervisor] Check mic: keep
        """)
    }
}
