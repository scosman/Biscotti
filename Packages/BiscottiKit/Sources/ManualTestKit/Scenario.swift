import Foundation
import Synchronization

/// One line of a scenario's step list. The runner shows every cue for the
/// whole run, so the human can read ahead and catch up when they fall behind.
public struct ScenarioCue: Sendable, Equatable {
    /// Short, plain text: what happens in this step.
    public let text: String
    /// Whether the human does this step; otherwise the app does it.
    public let byHuman: Bool
    /// A command the human runs, shown selectable with a Copy button.
    public let command: String?

    public init(_ text: String, byHuman: Bool = false, command: String? = nil) {
        self.text = text
        self.byHuman = byHuman
        self.command = command
    }

    /// A step the human does.
    public static func human(_ text: String, command: String? = nil) -> ScenarioCue {
        ScenarioCue(text, byHuman: true, command: command)
    }

    /// A step the app does by itself.
    public static func app(_ text: String) -> ScenarioCue {
        ScenarioCue(text)
    }
}

/// Where a running scenario is, for the live status under its step.
public struct ScenarioProgress: Sendable, Equatable {
    /// Index into the step's cues of the current step; nil before recording
    /// starts and after it stops.
    public var cueIndex: Int?
    /// Seconds since recording started.
    public var elapsed: TimeInterval
    /// Seconds left in the current step's guidance time, if it has one.
    public var remaining: TimeInterval?
    /// An extra line, e.g. "Starting…", "Analysing…" or a fallback request.
    public var note: String?

    public init(cueIndex: Int?, elapsed: TimeInterval, remaining: TimeInterval? = nil, note: String? = nil) {
        self.cueIndex = cueIndex
        self.elapsed = elapsed
        self.remaining = remaining
        self.note = note
    }

    /// A progress that only carries a note (before or after recording).
    public static func note(_ text: String) -> ScenarioProgress {
        ScenarioProgress(cueIndex: nil, elapsed: 0, note: text)
    }

    /// The live status: `Recording 1:05 · next step in 8 s`, then the note on
    /// its own line.
    public var text: String {
        var lines: [String] = []
        if cueIndex != nil {
            var line = "Recording \(Self.clock(elapsed))"
            if let remaining {
                line += " · next step in \(Int(max(0, remaining).rounded(.up))) s"
            }
            lines.append(line)
        }
        if let note { lines.append(note) }
        return lines.joined(separator: "\n")
    }

    /// `m:ss`.
    public static func clock(_ seconds: TimeInterval) -> String {
        let whole = Int(max(0, seconds))
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }
}

/// The runner's handle on a running scenario: progress out, Stop in.
public final class ScenarioContext: Sendable {
    private let stopRequested = Mutex(false)
    private let onProgress: @Sendable (ScenarioProgress) -> Void

    public init(onProgress: @escaping @Sendable (ScenarioProgress) -> Void) {
        self.onProgress = onProgress
    }

    /// The human pressed Stop: the scenario stops recording and analyses
    /// what it has.
    public func requestStop() {
        stopRequested.withLock { $0 = true }
    }

    public var isStopRequested: Bool {
        stopRequested.withLock { $0 }
    }

    public func report(_ progress: ScenarioProgress) {
        onProgress(progress)
    }
}

/// The result of a scenario run.
public struct ScenarioOutcome: Sendable, Equatable {
    public let passed: Bool
    /// What was checked and what failed; recorded as the result's note.
    public let detail: String
    /// The log lines behind the verdict, offered for copying (not recorded).
    public let logExcerpt: String?
    /// The scenario declined to run (nothing was recorded): the runner shows
    /// `detail` and records no result, so an earlier result stands.
    public let refused: Bool

    public init(passed: Bool, detail: String, logExcerpt: String? = nil) {
        self.passed = passed
        self.detail = detail
        self.logExcerpt = logExcerpt
        refused = false
    }

    private init(refusal reason: String) {
        passed = false
        detail = reason
        logExcerpt = nil
        refused = true
    }

    /// A run that did not start, e.g. another recording is running.
    public static func refusal(_ reason: String) -> ScenarioOutcome {
        ScenarioOutcome(refusal: reason)
    }

    /// The text the Copy button puts on the pasteboard: the detail, then the
    /// log excerpt.
    public var copyText: String {
        guard let logExcerpt, !logExcerpt.isEmpty else { return detail }
        return detail + "\n\n" + logExcerpt
    }
}
