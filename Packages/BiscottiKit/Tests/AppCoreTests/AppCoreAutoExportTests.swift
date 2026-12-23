import BiscottiTestSupport
import DataStore
import Foundation
import Testing
@testable import AppCore

@Suite("AppCore -- automatic Markdown export")
@MainActor
struct AppCoreAutoExportTests {
    /// Polls until the export folder has at least one file, or the timeout passes.
    private static func files(in dir: URL, timeout: Duration = .seconds(5)) async throws -> [String] {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
            if !names.isEmpty { return names }
            try await Task.sleep(for: .milliseconds(50))
        }
        return (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
    }

    @Test("Writes the meeting markdown after a successful transcription when the folder is set")
    func exportsAfterCompletedTranscription() async throws {
        let fix = try makeCoreFixture(testName: "AutoExportEnabled")
        defer { fix.cleanup() }
        let dir = fix.storageRoot.appendingPathComponent("exports", isDirectory: true)
        try await fix.store.updateSettings { $0.autoExportMarkdownDirectory = dir.path }
        fix.core.loadNotificationSettings(from: try await fix.store.settings())

        let id = try await fix.createMeetingWithAudio(title: "Design review")
        fix.core.postProcessing.enqueue(id, kind: .transcribe)
        await fix.core.awaitPendingTranscription()

        let names = try await Self.files(in: dir)
        #expect(names.count == 1)
        #expect(names.first?.hasPrefix("Design review") == true)
        #expect(names.first?.hasSuffix(".md") == true)
    }

    @Test("Exports when the folder is saved but the cached value is still unset")
    func exportsWhenCacheIsStale() async throws {
        let fix = try makeCoreFixture(testName: "AutoExportStaleCache")
        defer { fix.cleanup() }
        let dir = fix.storageRoot.appendingPathComponent("exports", isDirectory: true)
        // Saved, but loadNotificationSettings is deliberately not called.
        try await fix.store.updateSettings { $0.autoExportMarkdownDirectory = dir.path }

        let id = try await fix.createMeetingWithAudio(title: "Stale cache")
        fix.core.postProcessing.enqueue(id, kind: .transcribe)
        await fix.core.awaitPendingTranscription()

        let names = try await Self.files(in: dir)
        #expect(names.count == 1)
    }

    @Test("Does nothing when the setting was turned off but the cached value is still set")
    func skipsWhenTurnedOffButCacheIsStale() async throws {
        let fix = try makeCoreFixture(testName: "AutoExportStaleOff")
        defer { fix.cleanup() }
        let dir = fix.storageRoot.appendingPathComponent("exports", isDirectory: true)
        try await fix.store.updateSettings { $0.autoExportMarkdownDirectory = dir.path }
        fix.core.loadNotificationSettings(from: try await fix.store.settings())
        // Turn Off saved; the cache refresh has not happened yet.
        try await fix.store.updateSettings { $0.autoExportMarkdownDirectory = nil }

        let id = try await fix.createMeetingWithAudio(title: "Stale off")
        fix.core.postProcessing.enqueue(id, kind: .transcribe)
        await fix.core.awaitPendingTranscription()
        await fix.core.awaitPendingAutoExport()

        #expect(!FileManager.default.fileExists(atPath: dir.path))
    }

    @Test("Two exports for the same meeting leave a single file")
    func chainedExportsForOneMeetingWriteOneFile() async throws {
        let fix = try makeCoreFixture(testName: "AutoExportChained")
        defer { fix.cleanup() }
        let dir = fix.storageRoot.appendingPathComponent("exports", isDirectory: true)
        try await fix.store.updateSettings { $0.autoExportMarkdownDirectory = dir.path }
        fix.core.loadNotificationSettings(from: try await fix.store.settings())

        let id = try await fix.createMeetingWithAudio(title: "Chained")
        fix.core.postProcessing.enqueue(id, kind: .transcribe)
        await fix.core.awaitPendingTranscription()
        // A second export queued right behind the first (the first may still be running).
        fix.core.autoExportMarkdownIfNeeded(meetingID: id)
        await fix.core.awaitPendingAutoExport()

        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(names.count == 1)
    }

    @Test("Does nothing when the folder is not set")
    func skipsWhenOff() async throws {
        let fix = try makeCoreFixture(testName: "AutoExportOff")
        defer { fix.cleanup() }
        let dir = fix.storageRoot.appendingPathComponent("exports", isDirectory: true)

        let id = try await fix.createMeetingWithAudio(title: "Off")
        fix.core.postProcessing.enqueue(id, kind: .transcribe)
        await fix.core.awaitPendingTranscription()

        await fix.core.awaitPendingAutoExport()
        #expect(!FileManager.default.fileExists(atPath: dir.path))
    }

    @Test("Does nothing when transcription failed")
    func skipsWhenTranscriptionFailed() async throws {
        let fix = try makeCoreFixture(testName: "AutoExportFailed")
        defer { fix.cleanup() }
        let dir = fix.storageRoot.appendingPathComponent("exports", isDirectory: true)
        try await fix.store.updateSettings { $0.autoExportMarkdownDirectory = dir.path }
        fix.core.loadNotificationSettings(from: try await fix.store.settings())
        fix.fakeEngine.backing.processAudioError = NSError(domain: "test", code: 1)

        let id = try await fix.createMeetingWithAudio(title: "Failed")
        fix.core.postProcessing.enqueue(id, kind: .transcribe)
        await fix.core.awaitPendingTranscription()
        await fix.core.awaitPendingAutoExport()

        guard case .failed = fix.core.transcription.jobs[id] else {
            Issue.record("expected transcription to fail")
            return
        }
        #expect(!FileManager.default.fileExists(atPath: dir.path))
    }

    @Test("Does nothing for a bulk-imported meeting even when transcription completed")
    func skipsImportedMeeting() async throws {
        let fix = try makeCoreFixture(testName: "AutoExportImported")
        defer { fix.cleanup() }
        let dir = fix.storageRoot.appendingPathComponent("exports", isDirectory: true)
        try await fix.store.updateSettings { $0.autoExportMarkdownDirectory = dir.path }
        fix.core.loadNotificationSettings(from: try await fix.store.settings())

        let csv = FileManager.default.temporaryDirectory
            .appendingPathComponent("auto-export-import-\(UUID().uuidString).csv")
        try Data("id,title,created\nabc-1,Imported,2026-01-03T14:26:42Z\n".utf8).write(to: csv)
        defer { try? FileManager.default.removeItem(at: csv) }
        let scan = await fix.core.scanMeetingImport(at: csv)
        _ = try await fix.core.commitMeetingImport(scan)
        let importedID = scan.drafts[0].meetingID
        // The CSV import has no audio, so give it a track; otherwise
        // transcription fails before it can complete.
        try await fix.store.attachAudio(
            [AudioFileRef(role: .system, path: "/tmp/test/system.aac", byteSize: 2048, isPresent: true)],
            to: importedID
        )

        fix.core.postProcessing.enqueue(importedID, kind: .transcribe)
        await fix.core.awaitPendingTranscription()

        guard case .completed = fix.core.transcription.jobs[importedID] else {
            Issue.record("expected transcription to complete for the imported meeting")
            return
        }
        // Wait for the export attempt itself (it skips imports), not a fixed delay.
        await fix.core.awaitPendingAutoExport()
        #expect(!FileManager.default.fileExists(atPath: dir.path))
    }
}
