import Foundation

/// A diagnostic record of what `MeetingDetector` saw and decided.
///
/// Every diagnostic is logged at `.notice` (category `Detection`) and
/// yielded on `MeetingDetector.diagnostics()`, so hardware runs can tell
/// apart a genuinely long mic dropout from a "mic is back" transition the
/// detector never saw. Gaps are measured on the detector's clock from the
/// moment the non-self mic-user set went empty.
public enum DetectionDiagnostic: Sendable, Equatable {
    /// The set of non-self mic users changed (any membership change).
    case micUsersChanged(MicUsersChange)
    /// The set went ≥1 → 0; the mic-stop debounce started.
    case micStopDebounceStarted(debounce: Duration)
    /// Mic users came back before the debounce elapsed: the dropout was
    /// absorbed and no event was emitted.
    case micStopDebounceCancelled(gap: Duration)
    /// The debounce elapsed with no mic users: `.allMicUsersStopped` was emitted.
    case allMicUsersStopped(gap: Duration)
    /// Mic users came back after `.allMicUsersStopped`: `.micUsersResumed`
    /// was emitted. `gap` is the total dropout since the set went empty.
    case micUsersResumed(gap: Duration)
    /// `.started` was emitted for a meeting app.
    case meetingStarted(DetectedApp)
    /// `.stopped` was emitted for a meeting app.
    case meetingStopped(DetectedApp)

    /// The `DetectionEvent` this diagnostic reports emitting, if any.
    public var emittedEvent: DetectionEvent? {
        switch self {
        case .micUsersChanged, .micStopDebounceStarted, .micStopDebounceCancelled:
            nil
        case .allMicUsersStopped:
            .allMicUsersStopped
        case .micUsersResumed:
            .micUsersResumed
        case let .meetingStarted(app):
            .started(app: app)
        case let .meetingStopped(app):
            .stopped(app: app)
        }
    }

    /// One self-contained line with every decision input, shared by the
    /// unified log and the ManualTestApp playbook log file.
    public var logDescription: String {
        switch self {
        case let .micUsersChanged(change):
            Self.describe(change)
        case let .micStopDebounceStarted(debounce):
            "mic-stop debounce started (\(debounce.secondsDescription))"
        case let .micStopDebounceCancelled(gap):
            "mic-stop debounce cancelled: dropout absorbed, gap=\(gap.secondsDescription)"
        case let .allMicUsersStopped(gap):
            "EVENT allMicUsersStopped: mic-stop debounce fired, gap=\(gap.secondsDescription)"
        case let .micUsersResumed(gap):
            "EVENT micUsersResumed: total gap=\(gap.secondsDescription)"
        case let .meetingStarted(app):
            "EVENT started: \(app.displayName) (\(app.bundleID))"
        case let .meetingStopped(app):
            "EVENT stopped: \(app.displayName) (\(app.bundleID))"
        }
    }

    private static func describe(_ change: MicUsersChange) -> String {
        let counts = "\(change.previous.count)->\(change.current.nonSelf.count)"
        return "mic users \(change.kind.rawValue) (\(counts)): "
            + "now=\(list(change.current.nonSelf)) "
            + "was=\(list(change.previous)) "
            + "ignoredSelf=\(list(change.current.ignoredSelf)) "
            + "ignoredSystem=\(list(change.current.ignoredSystemServices))"
    }

    private static func list(_ users: [MicUser]) -> String {
        "[" + users.map(\.logDescription).joined(separator: ", ") + "]"
    }
}

extension Duration {
    /// Seconds with two decimals, e.g. `5.00s`.
    var secondsDescription: String {
        let parts = components
        let seconds = Double(parts.seconds) + Double(parts.attoseconds) / 1e18
        return String(format: "%.2fs", seconds)
    }
}
