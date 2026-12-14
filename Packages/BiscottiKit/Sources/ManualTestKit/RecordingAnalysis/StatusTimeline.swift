import Foundation

/// A recording warning, by its `CaptureWarnings` name (the names the Audio
/// Capture tab's status line shows).
public enum CaptureWarningName: String, Sendable, CaseIterable {
    case noMicAudio
    case noSystemAudio
    case silentMicAudio
    case silentSystemAudio
}

/// The recording's state and warnings at one moment.
public struct StatusSample: Sendable, Equatable {
    /// Seconds since recording started.
    public let time: TimeInterval
    public let reconnecting: Bool
    public let warnings: Set<CaptureWarningName>

    public init(time: TimeInterval, reconnecting: Bool, warnings: Set<CaptureWarningName>) {
        self.time = time
        self.reconnecting = reconnecting
        self.warnings = warnings
    }

    /// `reconnecting, silentMicAudio` / `recording, no warnings`.
    public var summary: String {
        let state = reconnecting ? "reconnecting" : "recording"
        let names = warnings.map(\.rawValue).sorted()
        return "\(state), " + (names.isEmpty ? "no warnings" : names.joined(separator: ", "))
    }
}

/// What a recording's status line showed over time: one sample per change.
public struct StatusTimeline: Sendable, Equatable {
    public private(set) var samples: [StatusSample] = []

    public init(samples: [StatusSample] = []) {
        for sample in samples {
            append(sample)
        }
    }

    /// Adds `sample` if its state or warnings differ from the latest one.
    public mutating func append(_ sample: StatusSample) {
        if let last = samples.last, last.reconnecting == sample.reconnecting, last.warnings == sample.warnings {
            return
        }
        samples.append(sample)
    }

    /// The status when recording stopped.
    public var last: StatusSample? {
        samples.last
    }

    /// Whether the status ever showed `reconnecting`.
    public var everReconnecting: Bool {
        samples.contains { $0.reconnecting }
    }

    /// Every warning shown in `[from, until)`, including one already showing at `from`.
    public func warnings(from: TimeInterval = -.infinity, until: TimeInterval = .infinity) -> Set<CaptureWarningName> {
        var seen: Set<CaptureWarningName> = []
        for (index, sample) in samples.enumerated() where sample.time < until {
            let end = index + 1 < samples.count ? samples[index + 1].time : .infinity
            if end > from { seen.formUnion(sample.warnings) }
        }
        return seen
    }

    /// When `warning` first showed at or after `after` (raised then, or
    /// already showing at `after`).
    public func firstShown(_ warning: CaptureWarningName, after: TimeInterval = -.infinity) -> TimeInterval? {
        for (index, sample) in samples.enumerated() where sample.warnings.contains(warning) {
            let end = index + 1 < samples.count ? samples[index + 1].time : .infinity
            if end > after { return max(sample.time, after) }
        }
        return nil
    }

    /// When `warning` was first not showing at or after `after`.
    public func firstCleared(_ warning: CaptureWarningName, after: TimeInterval) -> TimeInterval? {
        for (index, sample) in samples.enumerated() where !sample.warnings.contains(warning) {
            let end = index + 1 < samples.count ? samples[index + 1].time : .infinity
            if end > after { return max(sample.time, after) }
        }
        return nil
    }

    /// One line per change: `+12.3s reconnecting, no warnings`.
    public var description: String {
        samples.map { String(format: "%+7.1fs ", $0.time) + $0.summary }.joined(separator: "\n")
    }
}
