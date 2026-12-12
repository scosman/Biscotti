import Foundation
import Testing
@testable import Transcription

// MARK: - Model cache

@Suite("ModelCache - download announcements")
struct ModelCacheAnnouncementTests {
    private let speaker = ModelSource.speakerID
    private let whisper = ModelCacheFixture.whisperSource

    @Test("a complete source whose update check transfers nothing is not announced, despite the SDK's final report")
    func completeWithoutTransferIsSilent() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let cache = fixture.makeCache()
        for source in [speaker, whisper] {
            try await cache.ensureDownloaded(source)
            let announcements = CallCounter()

            let outcome = try await cache.ensureDownloaded(source) { announcements.increment() }

            #expect(outcome == .alreadyComplete)
            #expect(announcements.value == 0)
        }
    }

    @Test("a complete source is announced once the SDK reports a transfer (an upstream update)")
    func completeWithTransferIsAnnounced() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let cache = fixture.makeCache()
        try await cache.ensureDownloaded(speaker)
        await fixture.downloader.enqueue(.transfer)
        let announcements = CallCounter()

        let outcome = try await cache.ensureDownloaded(speaker) { announcements.increment() }

        #expect(outcome == .alreadyComplete)
        #expect(announcements.value > 0)
    }

    @Test("a fresh install is announced before the download, even one that fails")
    func freshInstallIsAnnounced() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        await fixture.downloader.enqueue(.fail(FakeSeamError(message: "offline")))
        let announcements = CallCounter()

        await #expect(throws: FakeSeamError.self) {
            try await fixture.makeCache().ensureDownloaded(speaker) { announcements.increment() }
        }

        #expect(announcements.value > 0)
    }

    @Test("a source whose manifest names a missing file is announced")
    func partialSourceIsAnnounced() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let cache = fixture.makeCache()
        try await cache.ensureDownloaded(speaker)
        try fixture.remove(ModelCacheFixture.speakerFiles[0], in: speaker)
        let announcements = CallCounter()

        let outcome = try await cache.ensureDownloaded(speaker) { announcements.increment() }

        #expect(outcome == .downloaded)
        #expect(announcements.value > 0)
    }

    @Test("a legacy install the listing shows complete is adopted without an announcement")
    func legacyCompleteInstallIsSilent() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        try fixture.write(ModelCacheFixture.speakerFiles, in: speaker)
        let announcements = CallCounter()

        let outcome = try await fixture.makeCache().ensureDownloaded(speaker) { announcements.increment() }

        #expect(outcome == .alreadyComplete)
        #expect(announcements.value == 0)
    }

    @Test("a legacy install with no listing (unknown state) is announced")
    func legacyInstallWithoutListingIsAnnounced() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        try fixture.write(ModelCacheFixture.speakerFiles, in: speaker)
        await fixture.lister.fail(with: FakeSeamError(message: "offline"))
        let announcements = CallCounter()

        let outcome = try await fixture.makeCache().ensureDownloaded(speaker) { announcements.increment() }

        #expect(outcome == .deferredToSDK)
        #expect(announcements.value > 0)
    }
}

@Suite("ModelCache.showsTransfer")
struct ShowsTransferTests {
    @Test("a file part-way through transferring is a transfer")
    func partWayFile() {
        #expect(ModelCache.showsTransfer(.hubSnapshot(fileCount: 3, completedFiles: 1, currentFilePercent: 40)))
    }

    @Test("the final report with every file complete and no throughput is not a transfer")
    func finalReport() {
        #expect(!ModelCache.showsTransfer(.hubSnapshot(fileCount: 3, completedFiles: 3)))
    }

    @Test("a report carrying throughput is a transfer, even with every file complete")
    func throughput() {
        #expect(ModelCache.showsTransfer(.hubSnapshot(fileCount: 3, completedFiles: 3, throughput: 1_000_000)))
    }

    @Test("a snapshot of no files is not a transfer")
    func noFiles() {
        #expect(!ModelCache.showsTransfer(.hubSnapshot(fileCount: 0, completedFiles: 0)))
    }
}

// MARK: - Engine

@Suite("InProcessTranscriptionEngine - download status")
struct EngineDownloadStatusTests {
    /// Starts a download of `components` on `engine`, collecting its status messages.
    private func startDownload(
        _ engine: InProcessTranscriptionEngine,
        _ components: Set<ModelComponent>,
        into collector: StatusCollector
    ) -> Task<Void, Error> {
        Task { try await engine.ensureModelsDownloaded(components: components, status: { collector.append($0) }, progress: nil) }
    }

    @Test("complete models: an update check that transfers nothing reports no status and never shows downloading")
    func completeUpdateCheckIsSilent() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        try await fixture.makeEngine().ensureModelsDownloaded(components: [.whisper, .speakerID], status: { _ in }, progress: nil)
        let engine = fixture.makeEngine()
        await fixture.downloader.enqueue(.writeThenBlock([]))
        let collector = StatusCollector()

        let call = startDownload(engine, [.whisper, .speakerID], into: collector)
        #expect(await eventually { await fixture.downloader.blockedDownloadStarted })
        #expect(await engine.status() == .needsDownload)
        await fixture.downloader.releaseBlockedDownload()
        try await call.value

        #expect(collector.values.isEmpty)
        #expect(await engine.status() == .needsDownload)
        #expect(await fixture.downloader.downloadedSources.count == 4)
    }

    @Test("complete models: an upstream update is announced when its transfer starts, then the status returns")
    func updateIsAnnouncedAtTransfer() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        try await fixture.makeEngine().ensureModelsDownloaded(components: [.speakerID], status: { _ in }, progress: nil)
        let engine = fixture.makeEngine()
        await fixture.downloader.enqueue(.transferThenBlock)
        let collector = StatusCollector()

        let call = startDownload(engine, [.speakerID], into: collector)
        #expect(await eventually { collector.values == ["Downloading speaker ID model"] })
        #expect(await engine.status() == .downloading(progress: 0.0))
        await fixture.downloader.releaseBlockedDownload()
        try await call.value

        #expect(collector.values == ["Downloading speaker ID model"])
        #expect(await engine.status() == .needsDownload)
    }

    @Test("a fresh install is announced before its download runs, then the status returns")
    func freshInstallIsAnnouncedAtOnce() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let engine = fixture.makeEngine()
        await fixture.downloader.enqueue(.writeThenBlock([]))
        let collector = StatusCollector()

        let call = startDownload(engine, [.speakerID], into: collector)
        #expect(await eventually { await fixture.downloader.blockedDownloadStarted })
        #expect(await eventually { collector.values == ["Downloading speaker ID model"] })
        #expect(await engine.status() == .downloading(progress: 0.0))
        await fixture.downloader.releaseBlockedDownload()
        try await call.value

        #expect(await engine.status() == .needsDownload)
    }

    @Test("a fresh install of every component announces each, in order")
    func freshInstallAnnouncesEachComponent() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let collector = StatusCollector()

        try await fixture.makeEngine().ensureModelsDownloaded(components: [.whisper, .speakerID], status: { collector.append($0) }, progress: nil)

        #expect(collector.values == ["Downloading speech-to-text model", "Downloading speaker ID model"])
    }

    @Test("only the component that downloads is announced")
    func onlyDownloadingComponentIsAnnounced() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        try await fixture.makeEngine().ensureModelsDownloaded(components: [.whisper], status: { _ in }, progress: nil)
        let collector = StatusCollector()

        try await fixture.makeEngine().ensureModelsDownloaded(components: [.whisper, .speakerID], status: { collector.append($0) }, progress: nil)

        #expect(collector.values == ["Downloading speaker ID model"])
    }

    @Test("a failed fresh install ends at error, not downloading")
    func failedDownloadEndsAtError() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let engine = fixture.makeEngine()
        await fixture.downloader.enqueue(.fail(FakeSeamError(message: "offline")))

        await #expect(throws: TranscriptionError.self) {
            try await engine.ensureModelsDownloaded(components: [.speakerID], status: { _ in }, progress: nil)
        }

        guard case .error = await engine.status() else {
            Issue.record("Expected status .error")
            return
        }
    }
}

// MARK: - Relay

@Suite("FirstReportRelay")
struct FirstReportRelayTests {
    @Test("delivers each distinct value once, in the order first reported, before finish returns")
    func deliversDistinctValuesInOrder() async {
        let collector = StatusCollector()
        let relay = FirstReportRelay<String> { collector.append($0) }

        for value in ["a", "b", "a", "c", "b"] {
            relay.report(value)
        }
        await relay.finish()

        #expect(collector.values == ["a", "b", "c"])
    }

    @Test("drops reports made after finish")
    func dropsReportsAfterFinish() async throws {
        let collector = StatusCollector()
        let relay = FirstReportRelay<String> { collector.append($0) }
        relay.report("a")
        await relay.finish()

        relay.report("b")
        try await Task.sleep(for: .milliseconds(20))

        #expect(collector.values == ["a"])
    }
}
