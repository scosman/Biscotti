import Foundation

/// The pass rules of each route-supervisor scenario in the Audio Capture
/// script. Times are seconds since recording started; the human-assisted
/// rules count and order events rather than timing them, because people
/// do not follow cues to the second.
public enum SupervisorScenarioVerdicts {
    /// One output sample-rate change the app made.
    public struct RateChange: Sendable, Equatable {
        public let time: TimeInterval
        public let from: Double
        public let target: Double

        public init(time: TimeInterval, from: Double, target: Double) {
            self.time = time
            self.from = from
            self.target = target
        }
    }

    /// The system reconnect reasons that follow a same-device format change.
    static let formatChangeReasons: Set = ["device rate changed", "tap format changed"]

    /// Nothing changes for minutes: no reconnects, no gap fills, aligned
    /// tracks, a clean status line and the test tone throughout.
    public static func baseline(_ evidence: ScenarioEvidence) -> ScenarioVerdict {
        let end = evidence.system.decoded?.duration ?? 0
        return ScenarioVerdict(checks: [
            SupervisorChecks.noReconnects(evidence.log),
            SupervisorChecks.noGapFills(evidence.log),
            SupervisorChecks.listenersHealthy(evidence.log),
            SupervisorChecks.quietStatus(evidence.timeline),
            SupervisorChecks.aligned(evidence),
            SupervisorChecks.tone(evidence.system, windows: [
                ("start", 2 ... 6),
                ("end", max(2, end - 5) ... max(2, end - 1))
            ])
        ])
    }

    /// Force Reconnect at `reconnectAt`: exactly one structural reconnect per
    /// track, both recovered, the status back to normal, tracks aligned.
    public static func forceReconnect(_ evidence: ScenarioEvidence, reconnectAt: TimeInterval?) -> ScenarioVerdict {
        guard let reconnectAt else {
            return ScenarioVerdict(checks: [.fail("Stopped before Force Reconnect was pressed")])
        }
        var checks = CaptureTrack.allCases.map { track in
            let reasons = evidence.log.reconnectReasons(track)
            let afterPress = evidence.log.reconnectReasons(track, after: reconnectAt)
            return ScenarioCheck(
                passed: reasons == ["structural poke"] && afterPress == reasons,
                "One \(track.rawValue) reconnect (structural poke): \(SupervisorChecks.describe(reasons))"
            )
        }
        checks += [
            SupervisorChecks.allRecovered(evidence.log),
            ScenarioCheck(passed: evidence.timeline.everReconnecting, "Status showed reconnecting"),
            SupervisorChecks.endedHealthy(evidence.timeline),
            SupervisorChecks.aligned(evidence)
        ]
        let fills = SupervisorChecks.noGapFills(evidence.log)
        return ScenarioVerdict(checks: checks, notes: fills.passed ? [] : [fills.text])
    }

    /// The app silences its tone at `toneOffAt` and resumes it at `toneOnAt`:
    /// `silentSystemAudio` shows about 10 s after the tone stops (8–15 s
    /// allowed) and clears within 5 s of it resuming; nothing reconnects.
    public static func silentSystem(
        _ evidence: ScenarioEvidence,
        toneOffAt: TimeInterval?,
        toneOnAt: TimeInterval?
    ) -> ScenarioVerdict {
        guard let toneOffAt, let toneOnAt else {
            return ScenarioVerdict(checks: [.fail("Stopped before the tone was silenced and resumed")])
        }
        let timeline = evidence.timeline
        let early = timeline.warnings(until: toneOffAt).contains(.silentSystemAudio)
        var checks = [ScenarioCheck(passed: !early, "No silentSystemAudio while the tone played")]
        if let raised = timeline.firstShown(.silentSystemAudio, after: toneOffAt), raised < toneOnAt + 1 {
            let delay = raised - toneOffAt
            checks.append(ScenarioCheck(
                passed: (8 ... 15).contains(delay),
                String(format: "silentSystemAudio shown %.1f s after the tone stopped (expected about 10 s)", delay)
            ))
            if let cleared = timeline.firstCleared(.silentSystemAudio, after: raised), cleared >= toneOnAt - 1 {
                let clearDelay = cleared - toneOnAt
                checks.append(ScenarioCheck(
                    passed: clearDelay <= 5,
                    String(format: "silentSystemAudio cleared %.1f s after the tone resumed", clearDelay)
                ))
            } else {
                checks.append(.fail("silentSystemAudio cleared when the tone resumed: it did not clear"))
            }
        } else {
            checks.append(.fail("silentSystemAudio shown after the tone stopped: it never showed"))
        }
        checks.append(SupervisorChecks.noReconnects(evidence.log))
        return ScenarioVerdict(checks: checks)
    }

    /// The app changes the default output's nominal rate at each `changes`
    /// time: a system format-change reconnect follows each within 6 s, every
    /// reconnect recovers, the tracks stay aligned and the tone keeps its
    /// pitch before, between and after the changes.
    public static func outputRate(_ evidence: ScenarioEvidence, changes: [RateChange]) -> ScenarioVerdict {
        guard changes.count == 2 else {
            return ScenarioVerdict(checks: [.fail("Stopped before both rate changes were made")])
        }
        let starts = evidence.log.events.compactMap { timed -> TimeInterval? in
            guard case let .reconnectStart(.system, reason) = timed.event, formatChangeReasons.contains(reason) else { return nil }
            return timed.time
        }
        var checks = changes.map { change in
            guard change.from != change.target else {
                return ScenarioCheck.fail(String(
                    format: "Rate change to %.0f Hz: the output was already at that rate (a mic rebuild had moved it)",
                    change.target
                ))
            }
            let followed = starts.contains { $0 >= change.time && $0 <= change.time + 6 }
            return ScenarioCheck(
                passed: followed,
                String(format: "System reconnect (device rate or tap format changed) after %.0f → %.0f Hz", change.from, change.target)
            )
        }
        // The windows are in track time, which started a little before the
        // recording's clock (see `SupervisorLog.trackStart`).
        let offset = -evidence.log.trackStart
        let first = changes[0].time + offset
        let second = changes[1].time + offset
        let end = evidence.system.decoded?.duration ?? 0
        checks += [
            SupervisorChecks.allRecovered(evidence.log),
            SupervisorChecks.endedHealthy(evidence.timeline),
            SupervisorChecks.aligned(evidence),
            SupervisorChecks.tone(evidence.system, windows: [
                (String(format: "at %.0f Hz", changes[0].from), max(0, first - 5) ... max(0, first - 2)),
                (String(format: "at %.0f Hz", changes[0].target), (first + 3) ... max(first + 3, second - 2)),
                (String(format: "back at %.0f Hz", changes[1].target), (second + 3) ... max(second + 3, end - 1))
            ])
        ]
        let micReasons = evidence.log.reconnectReasons(.mic)
        var notes = micReasons.isEmpty ? [] : ["Mic reconnects (not checked): \(SupervisorChecks.describe(micReasons))"]
        if evidence.log.micOutputRateRequests > 0 {
            notes.append("Mic output rate request lines: \(evidence.log.micOutputRateRequests)")
        }
        return ScenarioVerdict(checks: checks, notes: notes)
    }

    /// The longest mic gap fill allowed when AirPods connect or disconnect.
    /// #129 measured about 2.5 s on connect, 1.2 s on disconnect, when voice
    /// processing still restarted itself on the new device. Since then every
    /// AirPods reconnect has been a full rebuild: 1.4–3.7 s on connect with
    /// audio playing from another app during the switch, about 1 s on
    /// disconnect (2026-12-13).
    public static let maxAirPodsMicGap: TimeInterval = 4

    /// AirPods in and out: no track reconnects for a device change more often
    /// than its default device changed (the flap rule, as on main), every
    /// reconnect recovers, mic gaps stay short and the status ends normal.
    public static func airPods(_ evidence: ScenarioEvidence) -> ScenarioVerdict {
        let log = evidence.log
        let inputChanges = log.pokeTimes("default input changed").count
        var checks = [ScenarioCheck(
            passed: inputChanges > 0,
            "AirPods switched the mic: \(inputChanges) default-input change(s)"
        )]
        var notes: [String] = []
        let pokesByTrack: [(CaptureTrack, String)] = [(.mic, "default input changed"), (.system, "default output changed")]
        for (track, poke) in pokesByTrack {
            let reasons = log.reconnectReasons(track)
            let deviceChange = reasons.filter { SupervisorLog.deviceChangeReasons.contains($0) }
            let pokes = log.pokeTimes(poke).count
            checks.append(ScenarioCheck(
                passed: deviceChange.count <= pokes,
                "\(track.rawValue.capitalized) reconnects for a device change (\(deviceChange.count)) ≤ its device changes (\(pokes))"
            ))
            let other = reasons.filter { !SupervisorLog.deviceChangeReasons.contains($0) }
            if !other.isEmpty {
                notes.append("Other \(track.rawValue) reconnects (not counted): \(SupervisorChecks.describe(other))")
            }
        }
        let gaps = log.gapFills(.mic)
        let gapList = gaps.isEmpty ? "none" : gaps.map { String(format: "%.2f s", $0) }.joined(separator: ", ")
        checks += [
            ScenarioCheck(
                passed: gaps.allSatisfy { $0 <= maxAirPodsMicGap },
                String(format: "Mic gaps at most %.1f s: ", maxAirPodsMicGap) + gapList
            ),
            SupervisorChecks.allRecovered(log),
            SupervisorChecks.endedHealthy(evidence.timeline)
        ]
        if log.micOutputRateRequests > 0 {
            notes.append("Mic output rate request lines: \(log.micOutputRateRequests)")
        }
        notes.append(SupervisorChecks.lengthsNote(evidence))
        return ScenarioVerdict(checks: checks, notes: notes)
    }

    /// `sudo killall coreaudiod`, then an output switch: both tracks recover
    /// after the restart, the listeners come back (the switch is noticed),
    /// and both tracks have audio at the end.
    public static func coreaudiodRestart(_ evidence: ScenarioEvidence) -> ScenarioVerdict {
        let log = evidence.log
        guard let restart = log.pokeTimes("coreaudiod restarted").first else {
            return ScenarioVerdict(
                checks: [.fail("coreaudiod restart seen: no `Poke: coreaudiod restarted` line (was the command run?)")],
                notes: [SupervisorChecks.lengthsNote(evidence)]
            )
        }
        var checks = [ScenarioCheck.pass(String(format: "coreaudiod restart seen at %.1f s", restart))]
        checks += CaptureTrack.allCases.map { track in
            ScenarioCheck(
                passed: log.recovered(track, after: restart),
                "\(track.rawValue.capitalized) reconnected and recovered after the restart"
            )
        }
        let switched = log.pokeTimes("default output changed").contains { $0 > restart }
        checks += [
            SupervisorChecks.allRecovered(log, after: restart),
            SupervisorChecks.listenersHealthy(log),
            ScenarioCheck(passed: switched, "Output switch noticed after the restart (listeners back)"),
            SupervisorChecks.audioAtEnd(evidence, .mic),
            SupervisorChecks.audioAtEnd(evidence, .system),
            SupervisorChecks.endedHealthy(evidence.timeline)
        ]
        return ScenarioVerdict(checks: checks, notes: [SupervisorChecks.lengthsNote(evidence)])
    }

    /// The Mac slept for `sleptSeconds` and woke `awakeSecondsAtWake` of
    /// awake time after recording started (the tracks' clock stops during
    /// sleep, so that is where the wake is in the tracks): both tracks have
    /// audio after the wake, stay aligned with each other, and every
    /// reconnect recovered.
    public static func sleepWake(
        _ evidence: ScenarioEvidence,
        sleptSeconds: TimeInterval,
        awakeSecondsAtWake: TimeInterval?
    ) -> ScenarioVerdict {
        guard sleptSeconds >= 5, let awakeSecondsAtWake else {
            return ScenarioVerdict(checks: [.fail("Mac slept: no sleep was seen (with an external display the lid does not sleep the Mac)")])
        }
        // A second's margin past the wake, in track time.
        let afterWake = awakeSecondsAtWake - evidence.log.trackStart + 1
        let checks = [
            ScenarioCheck.pass(String(format: "Mac slept for %.0f s", sleptSeconds)),
            SupervisorChecks.audioAfter(evidence, .mic, from: afterWake, event: "the wake"),
            SupervisorChecks.audioAfter(evidence, .system, from: afterWake, event: "the wake"),
            SupervisorChecks.aligned(evidence),
            SupervisorChecks.allRecovered(evidence.log),
            SupervisorChecks.endedHealthy(evidence.timeline)
        ]
        let reasons = CaptureTrack.allCases.map { "\($0.rawValue) \(SupervisorChecks.describe(evidence.log.reconnectReasons($0)))" }
        return ScenarioVerdict(checks: checks, notes: ["Reconnects: " + reasons.joined(separator: "; ")])
    }

    /// Mic muted then unmuted: `silentMicAudio` shows, then clears, and is
    /// not showing at stop.
    public static func micMute(_ evidence: ScenarioEvidence) -> ScenarioVerdict {
        let timeline = evidence.timeline
        guard let raised = timeline.firstShown(.silentMicAudio) else {
            return ScenarioVerdict(checks: [
                .fail("silentMicAudio shown while muted: it never showed (was the mic muted for 5 s or more?)")
            ])
        }
        let cleared = timeline.firstCleared(.silentMicAudio, after: raised)
        let showingAtStop = timeline.last?.warnings.contains(.silentMicAudio) ?? false
        return ScenarioVerdict(checks: [
            .pass(String(format: "silentMicAudio shown at %.1f s", raised)),
            ScenarioCheck(
                passed: cleared != nil && !showingAtStop,
                cleared.map { String(format: "silentMicAudio cleared at %.1f s after unmuting", $0) }
                    ?? "silentMicAudio cleared after unmuting: it did not clear"
            )
        ])
    }
}
