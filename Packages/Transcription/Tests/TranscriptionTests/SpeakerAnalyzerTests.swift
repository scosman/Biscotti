import Foundation
import Testing
@testable import Transcription

/// `SpeakerAnalyzer`'s download path, through the fake listing and SDK
/// download seams. Loading and diarizing need the real models (AI tests).
@Suite("SpeakerAnalyzer - model download")
struct SpeakerAnalyzerDownloadTests {
    private let files = ModelCacheFixture.speakerFiles

    @Test("a download that writes model files marks the loaded model for reload")
    func downloadMarksStale() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let analyzer = SpeakerAnalyzer(modelCache: fixture.makeCache())

        try await analyzer.ensureModelsDownloaded()

        #expect(await analyzer.isStale)
        #expect(fixture.makeCache().isPresent(.speakerID))
    }

    @Test("an update check on complete models leaves the loaded model alone")
    func completeModelsAreNotStale() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        try await fixture.makeCache().ensureDownloaded(.speakerID)
        let analyzer = SpeakerAnalyzer(modelCache: fixture.makeCache())

        try await analyzer.ensureModelsDownloaded()

        #expect(await !analyzer.isStale)
        #expect(await fixture.downloader.downloadedSources.count == 2)
    }

    @Test("an SDK download error is reported as downloadFailed naming SpeakerKit")
    func sdkErrorIsWrapped() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        await fixture.downloader.enqueue(.fail(FakeSeamError(message: "network dropped")))
        let analyzer = SpeakerAnalyzer(modelCache: fixture.makeCache())

        do {
            try await analyzer.ensureModelsDownloaded()
            Issue.record("Expected downloadFailed")
        } catch let TranscriptionError.downloadFailed(detail) {
            #expect(detail.hasPrefix("SpeakerKit: "))
        }
        #expect(await !analyzer.isStale)
    }

    @Test("a verification failure passes through unchanged")
    func verificationFailurePassesThrough() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        await fixture.downloader.enqueue(.writeAllExcept([files[0]]))
        let analyzer = SpeakerAnalyzer(modelCache: fixture.makeCache())

        do {
            try await analyzer.ensureModelsDownloaded()
            Issue.record("Expected downloadFailed")
        } catch let TranscriptionError.downloadFailed(detail) {
            #expect(detail.hasPrefix("SpeakerKit files still missing"))
        }
    }

    @Test("a cancelled download throws CancellationError")
    func cancellation() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        await fixture.downloader.enqueue(.writeThenBlock([]))
        let analyzer = SpeakerAnalyzer(modelCache: fixture.makeCache())

        let download = Task { try await analyzer.ensureModelsDownloaded() }
        #expect(await eventually { await fixture.downloader.blockedDownloadStarted })
        download.cancel()

        await #expect(throws: CancellationError.self) { try await download.value }
    }
}
