import Foundation

/// The script of a recorded scenario: the cues shown to the human and the
/// timed phases the app runs through while recording.
///
/// Phase times are guidance: a phase can end early on an event (a
/// coreaudiod restart, a wake), and the human can press Stop at any time.
public struct ScenarioPlan: Sendable, Equatable {
    /// Something the app does at the start of a phase.
    public enum Action: Sendable, Equatable {
        case forceReconnect
        case silenceTone
        case resumeTone
        /// Sets the default output to its other nominal rate (48 ↔ 44.1 kHz).
        case changeOutputRate
        /// Puts the default output's original nominal rate back.
        case restoreOutputRate
        /// Makes another output device the default.
        case switchOutputAway
        /// Makes the original output device the default again.
        case switchOutputBack
        /// Mutes the default input if it can be muted in software.
        case muteMic
        case unmuteMic
    }

    /// An event that ends a phase before its time is up.
    public enum Event: Sendable, Equatable {
        /// The supervisor logged `Poke: coreaudiod restarted`.
        case coreaudiodRestart
        /// The Mac slept and woke.
        case wake
        /// The human pressed Stop: the phase is open-ended, and its time is
        /// only a cap ("keep going; press Stop when you are done").
        case stopPressed
    }

    public struct Phase: Sendable, Equatable {
        /// Index into `cues` of the cue shown during this phase.
        public let cue: Int
        /// How long the phase lasts; with `endsOn`, the longest it waits.
        public let seconds: TimeInterval
        public let action: Action?
        public let endsOn: Event?

        public init(cue: Int, seconds: TimeInterval, action: Action? = nil, endsOn: Event? = nil) {
            self.cue = cue
            self.seconds = seconds
            self.action = action
            self.endsOn = endsOn
        }
    }

    public let cues: [ScenarioCue]
    public let phases: [Phase]

    public init(cues: [ScenarioCue], phases: [Phase]) {
        self.cues = cues
        self.phases = phases
    }

    /// Whether a human does any step; otherwise the plan runs by itself.
    public var needsHuman: Bool {
        cues.contains { $0.byHuman }
    }

    /// The outcome of a run stopped with Stop, before any analysis: an
    /// automatic plan stopped before its phases ran out is aborted and
    /// records nothing (a 10-second "3-minute soak" proves nothing). Nil
    /// when the run is analysed as usual: a human-assisted plan, where Stop
    /// is how the human ends it, or a plan that had completed.
    public func outcomeWhenStopped(completedAllPhases: Bool) -> ScenarioOutcome? {
        guard !needsHuman, !completedAllPhases else { return nil }
        return .refusal("Stopped early — not recorded")
    }
}

/// A route-supervisor scenario of the Audio Capture script.
public struct SupervisorScenario: Sendable, Equatable {
    public let id: String
    /// Title on the first line; what to know before pressing Run below it.
    public let label: String
    public let plan: ScenarioPlan

    public init(id: String, label: String, plan: ScenarioPlan) {
        self.id = id
        self.label = label
        self.plan = plan
    }

    /// The script step, with a placeholder run the app replaces.
    public var step: TestStep {
        .scenario(id: id, label: label, cues: plan.cues) { _ in
            ScenarioOutcome(passed: false, detail: "Not wired — run from the test app")
        }
    }
}
