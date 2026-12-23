import AppLinks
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

    /// Longest filename the file system accepts, in bytes (APFS).
    private static let maxFileNameBytes = 255
    /// Bytes `makeFile` keeps free next to the title: the ` yyyy-MM-dd` date
    /// (11), the optional ` <uuid>` collision suffix (37) and `.md` (3).
    private static let reservedFileNameBytes = 11 + 37 + 3

    /// Serializes target selection and write, so two exports running at once
    /// can never both pick the same free name.
    private static let writeLock = NSLock()

    /// Pure: the file that would be written for `source`.
    ///
    /// The title in the filename is capped by UTF-8 bytes (on a Character
    /// boundary), so even a long non-ASCII title leaves room for the date and
    /// the collision suffix within the file system's filename limit.
    public static func makeFile(
        _ source: ExportSource,
        timeZone: TimeZone = .current
    ) -> File {
        let payload = SendPayload.build(source, for: .obsidian, timeZone: timeZone)
        var nameSource = source
        nameSource.title = truncate(
            SendFilename.sanitize(source.title),
            toBytes: maxFileNameBytes - reservedFileNameBytes
        )
        let baseName = SendFilename.obsidianName(nameSource, timeZone: timeZone)
        return File(baseName: baseName, contents: payload.markdown, meetingID: source.meetingID)
    }

    /// Writes `file` into `directory`, creating the directory if needed.
    ///
    /// A file this meeting already exported (plain or UUID-suffixed name) is
    /// replaced. Otherwise the plain name (`<title> yyyy-MM-dd.md`) is used
    /// when free, else the UUID-suffixed name
    /// (`<title> yyyy-MM-dd <uuid>.md`), so two meetings with the same title
    /// on the same day never overwrite each other. A file that belongs to
    /// another meeting, or cannot be read, is never replaced. The write is
    /// atomic.
    /// - Returns: the URL of the written file.
    /// - Throws: `CocoaError(.fileWriteFileExists)` when both names are taken
    ///   by files that are not this meeting's export.
    @discardableResult
    public static func write(
        _ file: File,
        toDirectory directory: URL,
        fileManager: FileManager = .default
    ) throws -> URL {
        try writeLock.withLock {
            try fileManager.createDirectory(
                at: directory, withIntermediateDirectories: true
            )
            let candidates = [
                directory.appendingPathComponent(file.fileName),
                directory.appendingPathComponent(
                    "\(file.baseName) \(file.meetingID.uuidString).md"
                )
            ]
            let states = candidates.map {
                state(of: $0, for: file.meetingID, fileManager: fileManager)
            }
            // Reuse this meeting's own file first, so removing another
            // meeting's export never moves a re-run to a new name.
            guard let index = states.firstIndex(of: .owned) ?? states.firstIndex(of: .free) else {
                throw CocoaError(.fileWriteFileExists)
            }
            try Data(file.contents.utf8).write(to: candidates[index], options: .atomic)
            return candidates[index]
        }
    }

    private enum TargetState {
        case free
        case owned
        case taken
    }

    /// `.free` when `url` does not exist, `.owned` when it holds this meeting's
    /// export, `.taken` otherwise. A file that cannot be read is `.taken`, so
    /// it is never clobbered.
    private static func state(of url: URL, for meetingID: UUID, fileManager: FileManager) -> TargetState {
        guard fileManager.fileExists(atPath: url.path) else { return .free }
        guard let existing = try? String(contentsOf: url, encoding: .utf8) else { return .taken }
        return frontmatterMeetingID(of: existing) == meetingID ? .owned : .taken
    }

    /// The meeting a Markdown export belongs to, read from the `biscotti_url`
    /// field of its YAML frontmatter. UUIDs elsewhere in the file (summary,
    /// notes) do not count.
    static func frontmatterMeetingID(of contents: String) -> UUID? {
        // Split on "\n" only: `components` splits "\r\n" too (leaving a trailing
        // "\r", which the trimming below removes), where `split` would keep
        // "\r\n" as one Character and miss every line of a CRLF file.
        let lines = contents.components(separatedBy: "\n")
        guard let first = lines.first,
              first.trimmingCharacters(in: .whitespacesAndNewlines) == "---"
        else { return nil }
        let key = "biscotti_url:"
        for line in lines.dropFirst() {
            if line.trimmingCharacters(in: .whitespacesAndNewlines) == "---" { return nil }
            guard line.hasPrefix(key) else { continue }
            var value = line.dropFirst(key.count).trimmingCharacters(in: .whitespacesAndNewlines)
            if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
                value = String(value.dropFirst().dropLast())
            }
            guard let url = URL(string: value),
                  case let .meeting(id, _)? = AppLink(url: url)
            else { return nil }
            return id
        }
        return nil
    }

    /// Cuts `text` to at most `maxBytes` UTF-8 bytes on a Character boundary.
    private static func truncate(_ text: String, toBytes maxBytes: Int) -> String {
        var result = ""
        var used = 0
        for character in text {
            let size = String(character).utf8.count
            if used + size > maxBytes { break }
            result.append(character)
            used += size
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
