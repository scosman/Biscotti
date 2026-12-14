import Foundation

/// What the app did during a scenario run, timed from recording start, for
/// the verdict.
public struct ScenarioMarks: Sendable, Equatable {
    public var reconnectAt: TimeInterval?
    public var toneOffAt: TimeInterval?
    public var toneOnAt: TimeInterval?
    public var rateChanges: [SupervisorScenarioVerdicts.RateChange] = []
    /// How long the Mac slept, if it did.
    public var sleptSeconds: TimeInterval = 0
    /// Awake seconds from recording start to the wake, when one was seen.
    public var awakeSecondsAtWake: TimeInterval?
    /// Plain notes for the detail (e.g. which output the app switched to).
    public var notes: [String] = []

    public init() {}
}

public extension SupervisorScenarioVerdicts {
    /// The verdict for the scenario with `scenarioID`. Every verdict first
    /// checks the log was read, and ends with the run's notes.
    static func verdict(for scenarioID: String, evidence: ScenarioEvidence, marks: ScenarioMarks) -> ScenarioVerdict {
        var verdict = switch scenarioID {
        case SupervisorScenario.baseline.id:
            baseline(evidence)
        case SupervisorScenario.forceReconnect.id:
            forceReconnect(evidence, reconnectAt: marks.reconnectAt)
        case SupervisorScenario.silentSystem.id:
            silentSystem(evidence, toneOffAt: marks.toneOffAt, toneOnAt: marks.toneOnAt)
        case SupervisorScenario.outputRate.id:
            outputRate(evidence, changes: marks.rateChanges)
        case SupervisorScenario.airPods.id:
            airPods(evidence)
        case SupervisorScenario.coreaudiodRestart.id:
            coreaudiodRestart(evidence)
        case SupervisorScenario.sleepWake.id:
            sleepWake(evidence, sleptSeconds: marks.sleptSeconds, awakeSecondsAtWake: marks.awakeSecondsAtWake)
        case SupervisorScenario.micMute.id:
            micMute(evidence)
        default:
            ScenarioVerdict(checks: [.fail("No checks are defined for \(scenarioID)")])
        }
        verdict.checks.insert(SupervisorChecks.logRead(evidence.log), at: 0)
        verdict.notes += marks.notes
        return verdict
    }
}
