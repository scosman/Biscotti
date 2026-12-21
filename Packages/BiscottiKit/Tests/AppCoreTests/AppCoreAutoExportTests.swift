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
        fix.core.autoExportMarkdownDirectory = dir.path

        let id = try await fix.createMeetingWithAudio(title: "Design review")
        fix.core.postProcessing.enqueue(id, kind: .transcribe)
        await fix.core.awaitPendingTranscription()

        let names = try await Self.files(in: dir)
        #expect(names.count == 1)
        #expect(names.first?.hasPrefix("Design review") == true)
        #expect(names.first?.hasSuffix(".md") == true)
    }

    @Test("Does nothing when the folder is not set")
    func skipsWhenOff() async throws {
        let fix = try makeCoreFixture(testName: "AutoExportOff")
        defer { fix.cleanup() }
        let dir = fix.storageRoot.appendingPathComponent("exports", isDirectory: true)

        let id = try await fix.createMeetingWithAudio(title: "Off")
        fix.core.postProcessing.enqueue(id, kind: .transcribe)
        await fix.core.awaitPendingTranscription()

        #expect(!FileManager.default.fileExists(atPath: dir.path))
    }

    @Test("Does nothing when transcription failed")
    func skipsWhenTranscriptionFailed() async throws {
        let fix = try makeCoreFixture(testName: "AutoExportFailed")
        defer { fix.cleanup() }
        let dir = fix.storageRoot.appendingPathComponent("exports", isDirectory: true)
        try await fix.store.updateSettings { $0.autoExportMarkdownDirectory = dir.path }
        fix.core.autoExportMarkdownDirectory = dir.path
        fix.fakeEngine.backing.processAudioError = NSError(domain: "test", code: 1)

        let id = try await fix.createMeetingWithAudio(title: "Failed")
        fix.core.postProcessing.enqueue(id, kind: .transcribe)
        await fix.core.awaitPendingTranscription()

        guard case .failed = fix.core.transcription.jobs[id] else {
            Issue.record("expected transcription to fail")
            return
        }
        #expect(!FileManager.default.fileExists(atPath: dir.path))
    }
}
