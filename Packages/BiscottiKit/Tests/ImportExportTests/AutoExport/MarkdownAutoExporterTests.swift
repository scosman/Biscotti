import DataStore
import Foundation
import Testing
@testable import ImportExport

@Suite("MarkdownAutoExporter")
struct MarkdownAutoExporterTests {
    // swiftlint:disable:next force_unwrapping
    private let timeZone = TimeZone(identifier: "America/New_York")!
    /// 2026-10-21 14:00 UTC = 2026-10-21 10:00 EDT
    private let fixedDate = Date(timeIntervalSince1970: 1_792_591_200)
    // swiftlint:disable:next force_unwrapping
    private let fixedID = UUID(uuidString: "AABBCCDD-1122-3344-5566-778899AABBCC")!

    // swiftlint:disable:next force_unwrapping
    private let otherID = UUID(uuidString: "11223344-5566-7788-99AA-BBCCDDEEFF00")!

    private func source(
        title: String = "Weekly Sync",
        summary: String = "Done.",
        id: UUID? = nil
    ) -> ExportSource {
        ExportSource(
            meetingID: id ?? fixedID,
            title: title,
            start: fixedDate,
            durationMinutes: 30,
            summary: summary,
            notes: "",
            tags: []
        )
    }

    private func tempDir() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("auto-export-\(UUID().uuidString)", isDirectory: true)
    }

    @Test("Filename is the Obsidian name with a .md extension")
    func filename() {
        let file = MarkdownAutoExporter.makeFile(source(), timeZone: timeZone)
        #expect(file.fileName == "Weekly Sync 2026-10-21.md")
    }

    @Test("Contents are exactly the Obsidian payload")
    func contentsMatchObsidianPayload() {
        let src = source()
        let file = MarkdownAutoExporter.makeFile(src, timeZone: timeZone)
        let payload = SendPayload.build(src, for: .obsidian, timeZone: timeZone)
        #expect(file.contents == payload.markdown)
        #expect(file.contents.hasPrefix("---\n"))
    }

    @Test("Title with a slash is sanitized in the filename")
    func sanitizesTitle() {
        let file = MarkdownAutoExporter.makeFile(
            source(title: "Q3/Q4 plan"), timeZone: timeZone
        )
        #expect(file.fileName == "Q3Q4 plan 2026-10-21.md")
    }

    @Test("write creates a missing directory and writes the file")
    func writeCreatesDirectory() throws {
        let dir = tempDir().appendingPathComponent("nested", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }

        let file = MarkdownAutoExporter.makeFile(source(), timeZone: timeZone)
        let url = try MarkdownAutoExporter.write(file, toDirectory: dir)

        #expect(url.lastPathComponent == "Weekly Sync 2026-10-21.md")
        let written = try String(contentsOf: url, encoding: .utf8)
        #expect(written == file.contents)
    }

    @Test("A re-run replaces the file in place")
    func overwriteOnRerun() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let first = MarkdownAutoExporter.makeFile(source(summary: "old"), timeZone: timeZone)
        let second = MarkdownAutoExporter.makeFile(source(summary: "new"), timeZone: timeZone)
        try MarkdownAutoExporter.write(first, toDirectory: dir)
        let url = try MarkdownAutoExporter.write(second, toDirectory: dir)

        let written = try String(contentsOf: url, encoding: .utf8)
        #expect(written.contains("new"))
        #expect(!written.contains("old"))
        let entries = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(entries == ["Weekly Sync 2026-10-21.md"])
    }

    @Test("A different meeting with the same title and day gets the meeting ID as a suffix")
    func collisionAddsIDSuffix() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let first = MarkdownAutoExporter.makeFile(source(summary: "first"), timeZone: timeZone)
        let second = MarkdownAutoExporter.makeFile(
            source(summary: "second", id: otherID), timeZone: timeZone
        )
        let firstURL = try MarkdownAutoExporter.write(first, toDirectory: dir)
        let secondURL = try MarkdownAutoExporter.write(second, toDirectory: dir)

        #expect(firstURL.lastPathComponent == "Weekly Sync 2026-10-21.md")
        #expect(secondURL.lastPathComponent == "Weekly Sync 2026-10-21 \(otherID.uuidString).md")
        // Both files survive, each with its own content.
        #expect(try String(contentsOf: firstURL, encoding: .utf8).contains("first"))
        #expect(try String(contentsOf: secondURL, encoding: .utf8).contains("second"))
    }

    @Test("A re-run of a suffixed meeting overwrites its own suffixed file")
    func rerunOfSuffixedMeetingReplacesIt() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        try MarkdownAutoExporter.write(
            MarkdownAutoExporter.makeFile(source(), timeZone: timeZone), toDirectory: dir
        )
        let suffixed = MarkdownAutoExporter.makeFile(
            source(summary: "old", id: otherID), timeZone: timeZone
        )
        try MarkdownAutoExporter.write(suffixed, toDirectory: dir)
        let rerun = MarkdownAutoExporter.makeFile(
            source(summary: "new", id: otherID), timeZone: timeZone
        )
        let url = try MarkdownAutoExporter.write(rerun, toDirectory: dir)

        let entries = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        #expect(entries.count == 2)
        #expect(url.lastPathComponent == "Weekly Sync 2026-10-21 \(otherID.uuidString).md")
        let written = try String(contentsOf: url, encoding: .utf8)
        #expect(written.contains("new"))
        #expect(!written.contains("old"))
    }
}
