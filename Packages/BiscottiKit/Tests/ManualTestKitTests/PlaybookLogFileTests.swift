import Foundation
import ManualTestKit
import Testing

@Suite("Playbook session log")
struct PlaybookLogFileTests {
    private let format = PlaybookLogFormat(timeZone: TimeZone(identifier: "UTC") ?? .current)

    /// 2026-12-08 17:42:05.250 UTC.
    private let start = Date(timeIntervalSince1970: 1_796_751_725.25)

    private func makeDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("playbook_logs_\(UUID().uuidString)", isDirectory: true)
    }

    private func lines(of url: URL) throws -> [String] {
        try String(contentsOf: url, encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
    }

    // MARK: - Format

    @Test("Lines carry a millisecond local timestamp and the active step")
    func lineFormat() {
        #expect(format.line(at: start, stepID: "md_meet_mic_switch", message: "hello")
            == "2026-12-08 17:42:05.250 [md_meet_mic_switch] hello")
        #expect(format.line(at: start, stepID: nil, message: "hello")
            == "2026-12-08 17:42:05.250 [-] hello")
    }

    @Test("Milliseconds round to nearest without carrying into seconds")
    func millisecondRounding() {
        #expect(format.timestamp(Date(timeIntervalSince1970: 1_796_751_725.123)) == "2026-12-08 17:42:05.123")
        #expect(format.timestamp(Date(timeIntervalSince1970: 1_796_751_725.9999)) == "2026-12-08 17:42:05.999")
    }

    @Test("Timestamps follow the format's time zone")
    func timeZoneApplied() {
        let tokyo = PlaybookLogFormat(timeZone: TimeZone(identifier: "Asia/Tokyo") ?? .current)
        #expect(tokyo.timestamp(start) == "2026-12-09 02:42:05.250")
    }

    @Test("Session file name is the script ID plus a filesystem-safe start time")
    func fileName() {
        #expect(format.fileName(scriptID: "meeting_detection", startedAt: start)
            == "meeting_detection_2026-12-08_17-42-05.log")
    }

    // MARK: - File

    @Test("Writes lines attributed to the active step, with step markers")
    func writesStepAttributedLines() throws {
        let directory = makeDirectory()
        let file = try PlaybookLogFile.create(
            in: directory, scriptID: "meeting_detection", startedAt: start, format: format
        )
        try file.append("detector started", at: start)
        try file.beginStep("md_setup", at: start)
        try file.append("EVENT started: Google Chrome (com.google.Chrome)", at: start)

        #expect(file.url.deletingLastPathComponent().path == directory.path)
        #expect(file.activeStepID == "md_setup")
        #expect(try lines(of: file.url) == [
            "2026-12-08 17:42:05.250 [-] detector started",
            "2026-12-08 17:42:05.250 [md_setup] ===== STEP md_setup BEGIN =====",
            "2026-12-08 17:42:05.250 [md_setup] EVENT started: Google Chrome (com.google.Chrome)",
            ""
        ])
    }

    @Test("Re-opening an existing session file appends instead of truncating")
    func reopenAppends() throws {
        let directory = makeDirectory()
        let first = try PlaybookLogFile.create(
            in: directory, scriptID: "meeting_detection", startedAt: start, format: format
        )
        try first.append("one", at: start)
        let second = try PlaybookLogFile.create(
            in: directory, scriptID: "meeting_detection", startedAt: start, format: format
        )
        try second.append("two", at: start)

        #expect(first.url == second.url)
        #expect(try lines(of: second.url) == [
            "2026-12-08 17:42:05.250 [-] one",
            "2026-12-08 17:42:05.250 [-] two",
            ""
        ])
    }

    // MARK: - Location

    @Test("Logs directory sits beside the results file")
    func logsDirectoryBesideResults() {
        let store = ResultsStore(fileURL: URL(fileURLWithPath: "/repo/ManualTestApp/Results/manual_test_results.json"))
        #expect(store.logsDirectory.path == "/repo/ManualTestApp/Results/logs")
    }
}
