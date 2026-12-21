import DataStore
import Foundation

/// Builds and writes the automatic Markdown export of a finished meeting.
///
/// The content is the Obsidian payload (`SendPayload.build(_:for: .obsidian)`)
/// and the filename is the Obsidian name (`SendFilename.obsidianName`) with a
/// `.md` extension, so an auto-exported file looks the same as an Obsidian send.
public enum MarkdownAutoExporter {
    /// The file to write: its name (no directory) and its full text.
    public struct File: Sendable, Equatable {
        public let fileName: String
        public let contents: String
    }

    /// Pure: the file that would be written for `source`.
    public static func makeFile(
        _ source: ExportSource,
        timeZone: TimeZone = .current
    ) -> File {
        let payload = SendPayload.build(source, for: .obsidian, timeZone: timeZone)
        let name = SendFilename.obsidianName(source, timeZone: timeZone) + ".md"
        return File(fileName: name, contents: payload.markdown)
    }

    /// Writes `file` into `directory`, creating the directory if needed.
    /// The write is atomic, so a re-run for the same meeting replaces the file
    /// in place instead of leaving a partial one behind.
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
        let target = directory.appendingPathComponent(file.fileName)
        try Data(file.contents.utf8).write(to: target, options: .atomic)
        return target
    }
}
