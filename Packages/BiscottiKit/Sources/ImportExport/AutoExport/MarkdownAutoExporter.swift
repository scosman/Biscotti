import DataStore
import Foundation

/// Builds and writes the automatic Markdown export of a finished meeting.
///
/// The content is the Obsidian payload (`SendPayload.build(_:for: .obsidian)`)
/// and the filename is the Obsidian name (`SendFilename.obsidianName`) with a
/// `.md` extension, so an auto-exported file looks the same as an Obsidian send.
public enum MarkdownAutoExporter {
    /// The file to write: its base name (no extension, no directory), its full
    /// text, and the meeting it was built for.
    public struct File: Sendable, Equatable {
        public let baseName: String
        public let contents: String
        public let meetingID: UUID

        /// The plain filename: the base name with a `.md` extension.
        public var fileName: String { baseName + ".md" }
    }

    /// Pure: the file that would be written for `source`.
    public static func makeFile(
        _ source: ExportSource,
        timeZone: TimeZone = .current
    ) -> File {
        let payload = SendPayload.build(source, for: .obsidian, timeZone: timeZone)
        let baseName = SendFilename.obsidianName(source, timeZone: timeZone)
        return File(baseName: baseName, contents: payload.markdown, meetingID: source.meetingID)
    }

    /// Writes `file` into `directory`, creating the directory if needed.
    ///
    /// The plain name (`<title> yyyy-MM-dd.md`) is used unless it is already
    /// taken by a different meeting. In that case the meeting's UUID is added
    /// as a suffix (`<title> yyyy-MM-dd <uuid>.md`), so two meetings with the
    /// same title on the same day never overwrite each other. A re-run for a
    /// meeting replaces its own file. The write is atomic.
    /// - Returns: the URL of the written file.
    @discardableResult
    public static func write(
        _ file: File,
        toDirectory directory: URL,
        fileManager: FileManager = .default
    ) throws -> URL {
        try fileManager.createDirectory(
            at: directory, withIntermediateDirectories: true
        )
        let plainURL = directory.appendingPathComponent(file.fileName)
        let target = isFree(plainURL, for: file.meetingID, fileManager: fileManager)
            ? plainURL
            : directory.appendingPathComponent(
                "\(file.baseName) \(file.meetingID.uuidString).md"
            )
        try Data(file.contents.utf8).write(to: target, options: .atomic)
        return target
    }

    /// True when `url` does not exist, or it holds this meeting's export.
    /// A file that cannot be read is treated as taken, so it is never clobbered.
    /// The frontmatter's `biscotti_url` carries the meeting UUID, which is how
    /// an existing export is matched to its meeting.
    private static func isFree(_ url: URL, for meetingID: UUID, fileManager: FileManager) -> Bool {
        guard fileManager.fileExists(atPath: url.path) else { return true }
        guard let existing = try? String(contentsOf: url, encoding: .utf8) else { return false }
        return existing.contains(meetingID.uuidString)
    }
}
