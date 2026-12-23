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
        notes: String = "",
        id: UUID? = nil
    ) -> ExportSource {
        ExportSource(
            meetingID: id ?? fixedID,
            title: title,
            start: fixedDate,
            durationMinutes: 30,
            summary: summary,
            notes: notes,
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

    @Test("A UUID in the notes does not make a file count as that meeting's export")
    func notesMentioningAnotherMeetingDoNotConfuseOwnership() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Meeting A links to meeting B in its notes.
        let linking = MarkdownAutoExporter.makeFile(
            source(
                summary: "A",
                notes: "See biscotti://meeting/\(otherID.uuidString)",
                id: fixedID
            ),
            timeZone: timeZone
        )
        let aURL = try MarkdownAutoExporter.write(linking, toDirectory: dir)
        let other = MarkdownAutoExporter.makeFile(
            source(summary: "B", id: otherID), timeZone: timeZone
        )
        let bURL = try MarkdownAutoExporter.write(other, toDirectory: dir)

        #expect(aURL != bURL)
        #expect(bURL.lastPathComponent == "Weekly Sync 2026-10-21 \(otherID.uuidString).md")
        #expect(try String(contentsOf: aURL, encoding: .utf8).contains("A"))
        #expect(try String(contentsOf: bURL, encoding: .utf8).contains("B"))
    }

    @Test("A re-run keeps its suffixed name even after the plain file is deleted")
    func rerunReusesOwnedSuffixWhenPlainNameFreed() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let plainURL = try MarkdownAutoExporter.write(
            MarkdownAutoExporter.makeFile(source(), timeZone: timeZone), toDirectory: dir
        )
        let suffixedURL = try MarkdownAutoExporter.write(
            MarkdownAutoExporter.makeFile(source(summary: "old", id: otherID), timeZone: timeZone),
            toDirectory: dir
        )
        try FileManager.default.removeItem(at: plainURL)

        let url = try MarkdownAutoExporter.write(
            MarkdownAutoExporter.makeFile(source(summary: "new", id: otherID), timeZone: timeZone),
            toDirectory: dir
        )

        #expect(url == suffixedURL)
        let entries = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(entries == [suffixedURL.lastPathComponent])
        #expect(try String(contentsOf: url, encoding: .utf8).contains("new"))
    }

    @Test("A foreign file at the suffixed name is never overwritten")
    func foreignFileAtSuffixedNameIsKept() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // Plain name taken by meeting A; the suffixed name by an unrelated file.
        let first = MarkdownAutoExporter.makeFile(source(), timeZone: timeZone)
        try MarkdownAutoExporter.write(first, toDirectory: dir)
        let other = MarkdownAutoExporter.makeFile(source(id: otherID), timeZone: timeZone)
        let foreign = dir.appendingPathComponent("Weekly Sync 2026-10-21 \(otherID.uuidString).md")
        try Data("unrelated".utf8).write(to: foreign)

        #expect(throws: (any Error).self) {
            try MarkdownAutoExporter.write(other, toDirectory: dir)
        }
        #expect(try String(contentsOf: foreign, encoding: .utf8) == "unrelated")
    }

    @Test("A long non-ASCII title still produces a filename within 255 bytes, date and suffix included")
    func longNonASCIITitleFitsFileNameLimit() {
        let title = String(repeating: "会", count: 200)
        let file = MarkdownAutoExporter.makeFile(source(title: title), timeZone: timeZone)

        #expect(file.fileName.utf8.count <= 255)
        let suffixed = "\(file.baseName) \(fixedID.uuidString).md"
        #expect(suffixed.utf8.count <= 255)
        #expect(file.baseName.hasSuffix(" 2026-10-21"))
    }

    @Test("Writes for different meetings with the same title never overwrite each other when concurrent")
    func concurrentWritesKeepEveryMeeting() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let ids = (0 ..< 8).map { _ in UUID() }
        let files = ids.map {
            MarkdownAutoExporter.makeFile(source(summary: $0.uuidString, id: $0), timeZone: timeZone)
        }
        DispatchQueue.concurrentPerform(iterations: files.count) { index in
            _ = try? MarkdownAutoExporter.write(files[index], toDirectory: dir)
        }

        let entries = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(entries.count == ids.count)
    }

    @Test("frontmatterMeetingID reads only the biscotti_url field of the frontmatter")
    func frontmatterMeetingIDParsing() {
        let withLink = "---\nbiscotti_url: \"biscotti://meeting/\(fixedID.uuidString)\"\n---\nbody"
        #expect(MarkdownAutoExporter.frontmatterMeetingID(of: withLink) == fixedID)

        let linkInBody = "---\ntags: []\n---\nbiscotti_url: \"biscotti://meeting/\(fixedID.uuidString)\""
        #expect(MarkdownAutoExporter.frontmatterMeetingID(of: linkInBody) == nil)
        #expect(MarkdownAutoExporter.frontmatterMeetingID(of: "no frontmatter") == nil)

        let crlf = "---\r\nbiscotti_url: \"biscotti://meeting/\(fixedID.uuidString)\"\r\n---\r\nbody"
        #expect(MarkdownAutoExporter.frontmatterMeetingID(of: crlf) == fixedID)
    }
}
