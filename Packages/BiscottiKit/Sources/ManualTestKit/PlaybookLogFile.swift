import Foundation

/// Line formats for a playbook session log — pure, so they are testable
/// without a file.
///
/// Every line is `<local timestamp> [<active step ID or ->] <message>`.
/// The timestamp is local time with milliseconds, matching
/// `log show --style compact`, so the file can be lined up against the
/// unified log.
public struct PlaybookLogFormat: Sendable {
    public let timeZone: TimeZone

    public init(timeZone: TimeZone = .current) {
        self.timeZone = timeZone
    }

    /// `2026-12-08 17:42:00.123 [md_meet_mic_switch] message`.
    public func line(at date: Date, stepID: String?, message: String) -> String {
        "\(timestamp(date)) [\(stepID ?? "-")] \(message)"
    }

    /// The marker written when the human makes `stepID` the active step.
    public func stepMarker(stepID: String) -> String {
        "===== STEP \(stepID) BEGIN ====="
    }

    /// `meeting_detection_2026-12-08_17-42-00.log`.
    public func fileName(scriptID: String, startedAt date: Date) -> String {
        let parts = components(date)
        let stamp = String(
            format: "%04ld-%02ld-%02ld_%02ld-%02ld-%02ld",
            parts.year, parts.month, parts.day, parts.hour, parts.minute, parts.second
        )
        return "\(scriptID)_\(stamp).log"
    }

    /// `2026-12-08 17:42:00.123`.
    public func timestamp(_ date: Date) -> String {
        let parts = components(date)
        return String(
            format: "%04ld-%02ld-%02ld %02ld:%02ld:%02ld.%03ld",
            parts.year, parts.month, parts.day,
            parts.hour, parts.minute, parts.second, parts.millisecond
        )
    }

    private struct Parts {
        let year: Int
        let month: Int
        let day: Int
        let hour: Int
        let minute: Int
        let second: Int
        let millisecond: Int
    }

    private func components(_ date: Date) -> Parts {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second],
            from: date
        )
        // Milliseconds rounded to nearest (clamped, never carried into the
        // seconds): truncating `.nanosecond` turns .123 into .122.
        let fraction = date.timeIntervalSinceReferenceDate
            - date.timeIntervalSinceReferenceDate.rounded(.down)
        return Parts(
            year: parts.year ?? 0, month: parts.month ?? 0, day: parts.day ?? 0,
            hour: parts.hour ?? 0, minute: parts.minute ?? 0, second: parts.second ?? 0,
            millisecond: min(999, Int((fraction * 1000).rounded()))
        )
    }
}

/// An append-only plain-text log for one playbook session.
///
/// Each line is written straight to disk (no buffering), so the file is
/// complete up to the last event even if the app is killed mid-run.
/// Every line carries the step that was active when it was written; see
/// `PlaybookLogFormat`.
public final class PlaybookLogFile {
    public let url: URL
    /// The step lines are currently attributed to; nil until `beginStep`.
    public private(set) var activeStepID: String?

    private let handle: FileHandle
    private let format: PlaybookLogFormat

    private init(url: URL, handle: FileHandle, format: PlaybookLogFormat) {
        self.url = url
        self.handle = handle
        self.format = format
    }

    deinit {
        try? handle.close()
    }

    /// Creates `directory` if needed and opens a new session file in it,
    /// named from `scriptID` and `startedAt`. An existing file of the same
    /// name is appended to, never truncated.
    public static func create(
        in directory: URL,
        scriptID: String,
        startedAt: Date,
        format: PlaybookLogFormat = PlaybookLogFormat()
    ) throws -> PlaybookLogFile {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(
            format.fileName(scriptID: scriptID, startedAt: startedAt)
        )
        if !fileManager.fileExists(atPath: url.path) {
            guard fileManager.createFile(atPath: url.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
            }
        }
        let handle = try FileHandle(forWritingTo: url)
        _ = try handle.seekToEnd()
        return PlaybookLogFile(url: url, handle: handle, format: format)
    }

    /// Appends one line attributed to the active step.
    public func append(_ message: String, at date: Date = .now) throws {
        try writeLine(format.line(at: date, stepID: activeStepID, message: message))
    }

    /// Makes `stepID` the active step and writes a marker line for it.
    public func beginStep(_ stepID: String, at date: Date = .now) throws {
        activeStepID = stepID
        try append(format.stepMarker(stepID: stepID), at: date)
    }

    private func writeLine(_ line: String) throws {
        try handle.write(contentsOf: Data((line + "\n").utf8))
    }
}
