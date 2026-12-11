import Foundation
import SpeakerKit
import Testing
import WhisperKit
@testable import Transcription

@Suite("ModelCache - detection and repair")
struct ModelCacheTests {
    private let speaker = ModelSource.speakerID
    private let files = ModelCacheFixture.speakerFiles

    /// A file in the segmenter folder (the first SpeakerKit folder).
    private var segmenterFile: String {
        files[0]
    }

    /// A file in the PLDA folder (the last SpeakerKit folder).
    private var pldaFile: String {
        files[files.count - 1]
    }

    // MARK: Complete

    @Test("a complete source still runs the SDK download (for updates); SpeakerKit skips the listing")
    func completeStillRunsSDKDownload() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let cache = fixture.makeCache()
        try await cache.ensureDownloaded(speaker)
        let manifestBefore = try #require(fixture.records.manifest(for: speaker))
        let listings = await fixture.lister.callCount

        let outcome = try await cache.ensureDownloaded(speaker)

        #expect(outcome == .alreadyComplete)
        #expect(await fixture.downloader.downloadedSources == [speaker, speaker])
        #expect(await fixture.lister.callCount == listings)
        #expect(fixture.records.manifest(for: speaker) == manifestBefore)
    }

    @Test("a complete Whisper source lists again after the update download; an unchanged listing keeps the manifest")
    func completeWhisperListsAfterUpdate() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let whisper = ModelCacheFixture.whisperSource
        let cache = fixture.makeCache()
        try await cache.ensureDownloaded(whisper)
        let manifestBefore = try #require(fixture.records.manifest(for: whisper))
        let listings = await fixture.lister.callCount

        let outcome = try await cache.ensureDownloaded(whisper)

        #expect(outcome == .alreadyComplete)
        #expect(await fixture.lister.callCount == listings + 1)
        #expect(fixture.records.manifest(for: whisper) == manifestBefore)
    }

    @Test("a legacy install with every listed file is adopted, then the SDK download checks for updates")
    func legacyCompleteInstallIsAdopted() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        try fixture.write(files, in: speaker)
        let cache = fixture.makeCache()

        let outcome = try await cache.ensureDownloaded(speaker)

        #expect(outcome == .alreadyComplete)
        #expect(await fixture.downloader.downloadedSources == [speaker])
        let manifest = try #require(fixture.records.manifest(for: speaker))
        #expect(manifest.files == files.sorted())
        #expect(manifest.sdkVersion == ArgmaxSDK.version)
    }

    // MARK: Incomplete

    @Test("repair deletes only the folder with a missing file, downloads once, then writes the manifest")
    func repairDeletesOnlyIncompleteFolder() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        try fixture.write(files, in: speaker)
        try fixture.remove(segmenterFile, in: speaker)
        let survivingSegmenterFile = files[1]
        let untouchedFolder = fixture.makeCache().repoDirectory(speaker)
            .appendingPathComponent(speaker.folders[2], isDirectory: true)
        let marker = untouchedFolder.appendingPathComponent("marker")
        try writeFile(at: marker)
        await fixture.downloader.enqueue(.writeAllExcept(files))

        await #expect(throws: TranscriptionError.self) {
            try await fixture.makeCache().ensureDownloaded(speaker)
        }

        // The download wrote nothing, so what survived shows what repair deleted.
        #expect(!fixture.exists(survivingSegmenterFile, in: speaker))
        #expect(FileManager.default.fileExists(atPath: marker.path))
        #expect(fixture.exists(pldaFile, in: speaker))
        #expect(await fixture.downloader.downloadedSources == [speaker])
    }

    @Test("a Whisper repair deletes nothing: WhisperKit's download re-fetches missing files itself")
    func whisperRepairDeletesNothing() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let whisper = ModelCacheFixture.whisperSource
        let whisperFiles = ModelCacheFixture.whisperFiles
        try fixture.write(Array(whisperFiles.dropFirst()), in: whisper)
        // The download writes nothing, so whatever survives shows what repair deleted.
        await fixture.downloader.enqueue(.writeAllExcept(whisperFiles))

        await #expect(throws: TranscriptionError.self) {
            try await fixture.makeCache().ensureDownloaded(whisper)
        }

        #expect(whisperFiles.dropFirst().allSatisfy { fixture.exists($0, in: whisper) })
        #expect(await fixture.downloader.downloadedSources == [whisper])
    }

    @Test("a Whisper repair downloads the missing file and verifies")
    func whisperRepairDownloads() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let whisper = ModelCacheFixture.whisperSource
        try fixture.write(Array(ModelCacheFixture.whisperFiles.dropFirst()), in: whisper)

        let outcome = try await fixture.makeCache().ensureDownloaded(whisper)

        #expect(outcome == .downloaded)
        #expect(fixture.makeCache().isPresent(whisper))
    }

    @Test("a verified repair writes a manifest listing every expected file")
    func verifiedRepairWritesManifest() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        try fixture.write(Array(files.dropFirst()), in: speaker)

        let outcome = try await fixture.makeCache().ensureDownloaded(speaker)

        #expect(outcome == .downloaded)
        #expect(files.allSatisfy { fixture.exists($0, in: speaker) })
        #expect(fixture.records.manifest(for: speaker)?.files == files.sorted())
        #expect(fixture.makeCache().isPresent(speaker))
    }

    @Test("the manifest is written after the download and atomically (no temp files left)")
    func manifestWrittenLastAndAtomically() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        await fixture.downloader.enqueue(.writeThenBlock([]))
        let cache = fixture.makeCache()
        let source = speaker
        let download = Task { try await cache.ensureDownloaded(source) }

        #expect(await eventually { await fixture.downloader.blockedDownloadStarted })
        #expect(fixture.records.manifest(for: speaker) == nil)
        await fixture.downloader.releaseBlockedDownload()
        #expect(try await download.value == .downloaded)

        #expect(fixture.records.manifest(for: speaker) != nil)
        let recordFiles = try FileManager.default.contentsOfDirectory(atPath: fixture.records.directory.path)
        #expect(Set(recordFiles) == ["speakerID.lock", "speakerID.manifest.json"])
    }

    @Test("a stale manifest is replaced by the fresh listing when files changed upstream")
    func staleManifestIsReplaced() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let cache = fixture.makeCache()
        try await cache.ensureDownloaded(speaker)
        let renamed = "\(speaker.folders[0])/Model.mlmodelc/renamed.bin"
        await fixture.lister.setFiles(Array(files.dropFirst()) + [renamed], forRepo: speaker.repo)
        try fixture.write([renamed], in: speaker)
        try fixture.remove(segmenterFile, in: speaker)

        let outcome = try await cache.ensureDownloaded(speaker)

        // Adopted against the new listing (no repair), then the update download ran.
        #expect(outcome == .alreadyComplete)
        #expect(fixture.records.manifest(for: speaker)?.files.contains(renamed) == true)
        #expect(await fixture.downloader.downloadedSources.count == 2)
    }

    @Test("a failed SDK download propagates its error and records nothing")
    func downloadErrorPropagates() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let failure = FakeSeamError(message: "network dropped")
        await fixture.downloader.enqueue(.fail(failure))

        await #expect(throws: failure) {
            try await fixture.makeCache().ensureDownloaded(speaker)
        }

        #expect(fixture.records.manifest(for: speaker) == nil)
        #expect(!fixture.records.isBreakerTripped(for: .speakerID, sdkVersion: ArgmaxSDK.version))
    }

    @Test("repair never deletes outside the models directory")
    func repairRefusesToDeleteOutsideModelsDirectory() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let outside = fixture.downloadBase.appendingPathComponent("outside", isDirectory: true)
        try writeFile(at: outside.appendingPathComponent("keep"))
        let escaping = ModelSource(
            kind: .speakerID, repo: "org/repo", revision: "main",
            patterns: ["*"], folders: ["../../../outside"]
        )
        await fixture.lister.setFiles(["../../../outside/missing"], forRepo: "org/repo")

        await #expect(throws: TranscriptionError.self) {
            try await fixture.makeCache().ensureDownloaded(escaping)
        }

        #expect(FileManager.default.fileExists(atPath: outside.appendingPathComponent("keep").path))
        #expect(await fixture.downloader.downloadedSources.isEmpty)
    }
}

@Suite("ModelCache - no listing (unknown state, offline)")
struct ModelCacheNoListingTests {
    private let speaker = ModelSource.speakerID
    private let files = ModelCacheFixture.speakerFiles

    /// A file in the segmenter folder (the first SpeakerKit folder).
    private var segmenterFile: String {
        files[0]
    }

    /// A file in the PLDA folder (the last SpeakerKit folder).
    private var pldaFile: String {
        files[files.count - 1]
    }

    @Test("listing unavailable: defers to the SDK, deletes nothing, writes no manifest")
    func unknownWhenListingFails() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let partial = Array(files.dropLast())
        try fixture.write(partial, in: speaker)
        await fixture.lister.fail(with: FakeSeamError(message: "offline"))
        await fixture.downloader.enqueue(.writeAllExcept([pldaFile]))

        let outcome = try await fixture.makeCache().ensureDownloaded(speaker)

        #expect(outcome == .deferredToSDK)
        #expect(partial.allSatisfy { fixture.exists($0, in: speaker) })
        #expect(fixture.records.manifest(for: speaker) == nil)
        #expect(await fixture.downloader.downloadedSources == [speaker])
    }

    @Test("a listing with nothing in the source's folders is unknown")
    func unknownWhenListingMatchesNothing() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        try fixture.write([segmenterFile], in: speaker)
        await fixture.lister.setFiles(["elsewhere/Model.mlmodelc/model.mil"], forRepo: speaker.repo)
        // Rewriting every file but this one shows it was never deleted.
        await fixture.downloader.enqueue(.writeAllExcept([segmenterFile]))

        let outcome = try await fixture.makeCache().ensureDownloaded(speaker)

        #expect(outcome == .deferredToSDK)
        #expect(fixture.exists(segmenterFile, in: speaker))
        #expect(fixture.records.manifest(for: speaker) == nil)
    }

    @Test("unknown while offline: a model folder still empty after the SDK download fails retriably, deleting nothing")
    func unknownOfflineEmptyFolderFails() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        // A legacy install whose repair deleted the segmenter folder, then was interrupted.
        let segmenterFolder = speaker.folders[0]
        let remaining = files.filter { !$0.hasPrefix(segmenterFolder + "/") }
        try fixture.write(remaining, in: speaker)
        await fixture.lister.fail(with: FakeSeamError(message: "offline"))
        // Offline, the SDK's snapshot validates only the files present and reports success.
        await fixture.downloader.enqueue(.writeAllExcept(files))

        do {
            try await fixture.makeCache().ensureDownloaded(speaker)
            Issue.record("Expected downloadFailed")
        } catch let TranscriptionError.downloadFailed(detail) {
            #expect(detail.hasPrefix("SpeakerKit files are missing"))
        }

        #expect(remaining.allSatisfy { fixture.exists($0, in: speaker) })
        #expect(fixture.records.manifest(for: speaker) == nil)
        #expect(!fixture.records.isBreakerTripped(for: .speakerID, sdkVersion: ArgmaxSDK.version))
        #expect(await fixture.downloader.downloadedSources == [speaker])
    }

    @Test("unknown while offline: succeeds, unverified, when the SDK download fills every model folder")
    func unknownOfflineFilledFoldersDefers() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let segmenterFolder = speaker.folders[0]
        try fixture.write(files.filter { !$0.hasPrefix(segmenterFolder + "/") }, in: speaker)
        await fixture.lister.fail(with: FakeSeamError(message: "offline"))

        let outcome = try await fixture.makeCache().ensureDownloaded(speaker)

        #expect(outcome == .deferredToSDK)
        #expect(fixture.makeCache().isPresent(speaker))
        #expect(fixture.records.manifest(for: speaker) == nil)
    }

    @Test("incomplete per manifest while offline: deletes nothing, runs the SDK, and fails retriably naming the missing file")
    func manifestIncompleteOfflineFails() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let cache = fixture.makeCache()
        try await cache.ensureDownloaded(speaker)
        try fixture.remove(segmenterFile, in: speaker)
        await fixture.lister.fail(with: FakeSeamError(message: "offline"))
        // Offline, the SDK accepts the partial folder and writes nothing.
        await fixture.downloader.enqueue(.writeAllExcept(files))

        do {
            try await cache.ensureDownloaded(speaker)
            Issue.record("Expected downloadFailed")
        } catch let TranscriptionError.downloadFailed(detail) {
            #expect(detail.contains(segmenterFile))
        }

        #expect(files.dropFirst().allSatisfy { fixture.exists($0, in: speaker) })
        #expect(!fixture.records.isBreakerTripped(for: .speakerID, sdkVersion: ArgmaxSDK.version))
        #expect(fixture.records.manifest(for: speaker) != nil)
        #expect(await fixture.downloader.downloadedSources.count == 2)
    }

    @Test("incomplete per manifest while offline: succeeds when the SDK download restores the files")
    func manifestIncompleteOfflineRestored() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let cache = fixture.makeCache()
        try await cache.ensureDownloaded(speaker)
        try fixture.remove(segmenterFile, in: speaker)
        await fixture.lister.fail(with: FakeSeamError(message: "offline"))

        let outcome = try await cache.ensureDownloaded(speaker)

        #expect(outcome == .downloaded)
        #expect(cache.isPresent(speaker))
    }
}

@Suite("ModelCache - updates to complete sources")
struct ModelCacheUpdateTests {
    private let speaker = ModelSource.speakerID
    private let files = ModelCacheFixture.speakerFiles

    @Test("complete: a failed update download (offline) neither fails the call nor trips the breaker")
    func completeToleratesFailedUpdate() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let cache = fixture.makeCache()
        try await cache.ensureDownloaded(speaker)
        let listings = await fixture.lister.callCount
        await fixture.downloader.enqueue(.fail(FakeSeamError(message: "offline")))

        let outcome = try await cache.ensureDownloaded(speaker)

        #expect(outcome == .alreadyComplete)
        #expect(await fixture.lister.callCount == listings)
        #expect(!fixture.records.isBreakerTripped(for: .speakerID, sdkVersion: ArgmaxSDK.version))
        #expect(fixture.records.manifest(for: speaker) != nil)
        #expect(cache.isPresent(speaker))
    }

    @Test("complete Whisper: an update that changes the listing rewrites the manifest")
    func completeUpdateRewritesManifest() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let whisper = ModelCacheFixture.whisperSource
        let whisperFiles = ModelCacheFixture.whisperFiles
        let cache = fixture.makeCache()
        try await cache.ensureDownloaded(whisper)
        let added = "\(ModelCacheFixture.whisperModel)/added.json"
        await fixture.lister.setFiles(whisperFiles + [added], forRepo: whisper.repo)
        await fixture.downloader.setFiles(whisperFiles + [added], forRepo: whisper.repo)

        let outcome = try await cache.ensureDownloaded(whisper)

        #expect(outcome == .updated)
        #expect(outcome.replacedFiles)
        #expect(fixture.records.manifest(for: whisper)?.files == (whisperFiles + [added]).sorted())
    }

    @Test("complete Whisper: a listed file the SDK did not fetch keeps the complete local copy, deleting nothing")
    func completeKeepsLocalCopyWhenSDKSkipsAddition() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let whisper = ModelCacheFixture.whisperSource
        let whisperFiles = ModelCacheFixture.whisperFiles
        let cache = fixture.makeCache()
        try await cache.ensureDownloaded(whisper)
        let manifestBefore = try #require(fixture.records.manifest(for: whisper))
        await fixture.lister.setFiles(whisperFiles + ["\(ModelCacheFixture.whisperModel)/added.json"], forRepo: whisper.repo)

        let outcome = try await cache.ensureDownloaded(whisper)

        #expect(outcome == .alreadyComplete)
        #expect(fixture.records.manifest(for: whisper) == manifestBefore)
        #expect(whisperFiles.allSatisfy { fixture.exists($0, in: whisper) })
        #expect(!fixture.records.isBreakerTripped(for: .whisper, sdkVersion: ArgmaxSDK.version))
    }

    @Test("complete: cancelling the update download rethrows the cancellation and keeps the manifest")
    func completeRethrowsCancellation() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let cache = fixture.makeCache()
        try await cache.ensureDownloaded(speaker)
        await fixture.downloader.enqueue(.writeThenBlock([]))
        let source = speaker

        let update = Task { try await cache.ensureDownloaded(source) }
        #expect(await eventually { await fixture.downloader.blockedDownloadStarted })
        update.cancel()

        await #expect(throws: CancellationError.self) { try await update.value }
        #expect(fixture.records.manifest(for: speaker) != nil)
    }

    @Test("complete: a call cancelled by the time the SDK update returns throws CancellationError")
    func completeCancelledWhenSDKReturns() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let cache = fixture.makeCache()
        try await cache.ensureDownloaded(speaker)
        let source = speaker

        // SpeakerKit's offline cache check returns without checking cancellation.
        await fixture.downloader.enqueue(.offline)
        let update = Task {
            _ = withUnsafeCurrentTask { $0?.cancel() }
            return try await cache.ensureDownloaded(source)
        }

        await #expect(throws: CancellationError.self) { try await update.value }
        #expect(await fixture.downloader.downloadedSources.count == 2)
        #expect(fixture.records.manifest(for: speaker) != nil)
    }

    @Test("complete Whisper: a failed update that lost a file fails retriably, and the next call repairs it")
    func completeFailedUpdateThatLostAFile() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let whisper = ModelCacheFixture.whisperSource
        let replaced = ModelCacheFixture.whisperFiles[0]
        let cache = fixture.makeCache()
        try await cache.ensureDownloaded(whisper)
        await fixture.downloader.enqueue(.removeThenFail([replaced], FakeSeamError(message: "move failed")))

        do {
            try await cache.ensureDownloaded(whisper)
            Issue.record("Expected downloadFailed")
        } catch let TranscriptionError.downloadFailed(detail) {
            #expect(detail.contains(replaced))
        }

        #expect(!cache.isPresent(whisper))
        #expect(!fixture.records.isBreakerTripped(for: .whisper, sdkVersion: ArgmaxSDK.version))
        #expect(try await cache.ensureDownloaded(whisper) == .downloaded)
        #expect(cache.isPresent(whisper))
    }

    @Test("adopting an install keeps the manifest even when the update download fails")
    func adoptionSurvivesFailedUpdate() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        try fixture.write(files, in: speaker)
        await fixture.downloader.enqueue(.fail(FakeSeamError(message: "offline")))

        let outcome = try await fixture.makeCache().ensureDownloaded(speaker)

        #expect(outcome == .alreadyComplete)
        #expect(fixture.records.manifest(for: speaker)?.files == files.sorted())
    }
}

@Suite("ModelCache - circuit breaker")
struct ModelCacheBreakerTests {
    private let speaker = ModelSource.speakerID
    private let files = ModelCacheFixture.speakerFiles

    /// Trips the breaker: the SDK "download" leaves the first file missing.
    private func tripBreaker(_ fixture: ModelCacheFixture) async throws {
        await fixture.downloader.enqueue(.writeAllExcept([files[0]]))
        await #expect(throws: TranscriptionError.self) {
            try await fixture.makeCache().ensureDownloaded(speaker)
        }
    }

    @Test("files still missing after a successful download trip the breaker and throw naming them")
    func verificationFailureTripsBreaker() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        await fixture.downloader.enqueue(.writeAllExcept([files[0]]))

        do {
            try await fixture.makeCache().ensureDownloaded(speaker)
            Issue.record("Expected downloadFailed")
        } catch let TranscriptionError.downloadFailed(detail) {
            #expect(detail.contains(files[0]))
            #expect(detail.hasPrefix("SpeakerKit"))
        }

        #expect(fixture.records.isBreakerTripped(for: .speakerID, sdkVersion: ArgmaxSDK.version))
        #expect(fixture.records.manifest(for: speaker) == nil)
    }

    @Test("a mismatch a second listing cannot confirm (network dropped) fails retriably without tripping the breaker")
    func unconfirmedMismatchDoesNotTrip() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        await fixture.lister.enqueue(.success(files), .failure(FakeSeamError(message: "offline")))
        await fixture.downloader.enqueue(.writeAllExcept([files[0]]))

        await #expect(throws: TranscriptionError.self) {
            try await fixture.makeCache().ensureDownloaded(speaker)
        }

        #expect(!fixture.records.isBreakerTripped(for: .speakerID, sdkVersion: ArgmaxSDK.version))
        #expect(await fixture.lister.callCount == 2)
    }

    @Test("files missing after an SDK download that ran offline fail retriably without relisting or tripping the breaker")
    func offlineSDKDownloadDoesNotTrip() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        // A partial install: repair deletes the segmenter folder, then the
        // SDK's snapshot runs offline and accepts the files that are left.
        try fixture.write(Array(files.dropFirst()), in: speaker)
        await fixture.downloader.enqueue(.offline)

        do {
            try await fixture.makeCache().ensureDownloaded(speaker)
            Issue.record("Expected downloadFailed")
        } catch let TranscriptionError.downloadFailed(detail) {
            #expect(detail.contains("check the network"))
        }

        #expect(!fixture.records.isBreakerTripped(for: .speakerID, sdkVersion: ArgmaxSDK.version))
        #expect(await fixture.lister.callCount == 1)
    }

    @Test("a file only the second listing names (added upstream mid-download) fails retriably without tripping the breaker")
    func fileAddedUpstreamDoesNotTrip() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let removedUpstream = files[files.count - 1]
        let addedUpstream = "\(speaker.folders[0])/Model.mlmodelc/added.bin"
        await fixture.lister.enqueue(.success(files), .success(Array(files.dropLast()) + [addedUpstream]))
        await fixture.downloader.enqueue(.writeAllExcept([removedUpstream]))

        do {
            try await fixture.makeCache().ensureDownloaded(speaker)
            Issue.record("Expected downloadFailed")
        } catch let TranscriptionError.downloadFailed(detail) {
            #expect(detail.contains(addedUpstream))
        }

        #expect(!fixture.records.isBreakerTripped(for: .speakerID, sdkVersion: ArgmaxSDK.version))
    }

    @Test("a repair cancelled by the time the SDK download returns throws CancellationError and records nothing")
    func cancelledRepairRecordsNothing() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let cache = fixture.makeCache()
        let source = speaker
        await fixture.downloader.enqueue(.writeAllExcept([files[0]]))

        let repair = Task {
            _ = withUnsafeCurrentTask { $0?.cancel() }
            return try await cache.ensureDownloaded(source)
        }

        await #expect(throws: CancellationError.self) { try await repair.value }
        #expect(!fixture.records.isBreakerTripped(for: .speakerID, sdkVersion: ArgmaxSDK.version))
        #expect(fixture.records.manifest(for: speaker) == nil)
        #expect(await fixture.downloader.downloadedSources.count == 1)
    }

    @Test("a mismatch the second listing explains (upstream changed) is verified against it, not treated as drift")
    func relistingExplainsMismatch() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let removedUpstream = "\(speaker.folders[0])/Model.mlmodelc/removed.bin"
        await fixture.lister.enqueue(.success(files + [removedUpstream]), .success(files))

        let outcome = try await fixture.makeCache().ensureDownloaded(speaker)

        #expect(outcome == .downloaded)
        #expect(fixture.records.manifest(for: speaker)?.files == files.sorted())
        #expect(!fixture.records.isBreakerTripped(for: .speakerID, sdkVersion: ArgmaxSDK.version))
    }

    @Test("while tripped: no listing, no deletion, the SDK download runs and no error is thrown")
    func trippedBreakerTrustsTheSDK() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        try await tripBreaker(fixture)
        let listings = await fixture.lister.callCount
        await fixture.downloader.enqueue(.writeAllExcept([files[0]]))

        // A fresh instance: the breaker is on disk, not in memory.
        let outcome = try await fixture.makeCache().ensureDownloaded(speaker)

        #expect(outcome == .deferredToSDK)
        #expect(await fixture.lister.callCount == listings)
        #expect(files.dropFirst().allSatisfy { fixture.exists($0, in: speaker) })
        #expect(await fixture.downloader.downloadedSources.count == 2)
    }

    @Test("while tripped, an install without a manifest still reports present (today's check)")
    func trippedInstallStillPresent() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        try await tripBreaker(fixture)

        #expect(fixture.makeCache().isPresent(speaker))
    }

    @Test("a different SDK version re-arms repair")
    func otherSDKVersionReArms() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        try await tripBreaker(fixture)

        let outcome = try await fixture.makeCache(sdkVersion: "99.0.0").ensureDownloaded(speaker)

        #expect(outcome == .downloaded)
        #expect(fixture.records.manifest(for: speaker)?.sdkVersion == "99.0.0")
    }

    @Test("an explicit delete resets the breaker and removes the manifest and files")
    func deleteResetsBreaker() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let cache = fixture.makeCache()
        try await cache.ensureDownloaded(speaker)
        try fixture.records.tripBreaker(
            RepairBreakerRecord(sdkVersion: ArgmaxSDK.version, missingFiles: [files[0]], trippedAt: Date()),
            for: .speakerID
        )
        let manifestFile = fixture.records.manifestFile(for: .speakerID)
        #expect(FileManager.default.fileExists(atPath: manifestFile.path))

        try await cache.delete(speaker)

        #expect(!FileManager.default.fileExists(atPath: manifestFile.path))
        #expect(!fixture.records.isBreakerTripped(for: .speakerID, sdkVersion: ArgmaxSDK.version))
        #expect(!FileManager.default.fileExists(atPath: cache.componentDirectory(speaker).path))
        #expect(try await cache.ensureDownloaded(speaker) == .downloaded)
    }
}

@Suite("ModelCache - delete")
struct ModelCacheDeleteTests {
    private let speaker = ModelSource.speakerID
    private let whisper = ModelCacheFixture.whisperSource

    @Test("deleteAll removes models, manifests and breakers but keeps the lock files")
    func deleteAllKeepsLockFiles() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let cache = fixture.makeCache()
        try await cache.ensureDownloaded(speaker)
        try await cache.ensureDownloaded(whisper)
        try fixture.records.tripBreaker(
            RepairBreakerRecord(sdkVersion: ArgmaxSDK.version, missingFiles: [], trippedAt: Date()),
            for: .speakerID
        )

        try await cache.deleteAll()

        let models = try FileManager.default.contentsOfDirectory(atPath: cache.modelsDirectory.path)
        #expect(models == [".biscotti"])
        let records = try FileManager.default.contentsOfDirectory(atPath: fixture.records.directory.path)
        #expect(Set(records) == ["speakerID.lock", "whisper.lock"])
        #expect(!cache.isPresent(speaker))
        #expect(!cache.isPresent(whisper))
    }

    @Test("deleteAll on an empty cache does nothing")
    func deleteAllOnEmptyCache() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }

        try await fixture.makeCache().deleteAll()
    }

    @Test("deleteAll waits for a download in progress instead of deleting its files")
    func deleteAllWaitsForDownload() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let cache = fixture.makeCache()
        let inFlight = ModelCacheFixture.speakerFiles[0]
        await fixture.downloader.enqueue(.writeThenBlock([inFlight]))
        let source = speaker
        let download = Task { try await cache.ensureDownloaded(source) }
        #expect(await eventually { await fixture.downloader.blockedDownloadStarted })

        // deleteAll takes the locks in name order: Speaker ID's first.
        let lockFile = fixture.records.lockFile(for: .speakerID)
        let wipe = Task { try await cache.deleteAll() }
        #expect(await eventually { ModelCacheFileLock.waiterCount(on: lockFile) == 1 })
        #expect(fixture.exists(inFlight, in: speaker))

        await fixture.downloader.releaseBlockedDownload()
        #expect(try await download.value == .downloaded)
        try await wipe.value
        #expect(!fixture.exists(inFlight, in: speaker))
    }

    @Test("a delete failure is a delete error, not a download failure")
    func deleteFailureIsNotADownloadFailure() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let outside = fixture.downloadBase.appendingPathComponent("outside", isDirectory: true)
        try writeFile(at: outside.appendingPathComponent("keep"))
        let escaping = ModelSource(
            kind: .speakerID, repo: "../outside", revision: "main",
            patterns: ["*"], folders: ["model"]
        )

        await #expect(throws: ModelCacheError.self) {
            try await fixture.makeCache().delete(escaping)
        }

        #expect(FileManager.default.fileExists(atPath: outside.appendingPathComponent("keep").path))
    }
}

@Suite("ModelCache - presence")
struct ModelCachePresenceTests {
    private let speaker = ModelSource.speakerID
    private let files = ModelCacheFixture.speakerFiles

    @Test("with a manifest, every listed file must exist")
    func manifestRequiresEveryFile() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let cache = fixture.makeCache()
        try await cache.ensureDownloaded(speaker)
        #expect(cache.isPresent(speaker))

        try fixture.remove(files[0], in: speaker)

        #expect(!cache.isPresent(speaker))
    }

    @Test("without a manifest, every model folder non-empty plus a .mlmodelc counts as present")
    func legacyCheckWithoutManifest() throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let cache = fixture.makeCache()
        #expect(!cache.isPresent(speaker))

        // One file per SDK folder (the fixture has two per folder).
        try fixture.write(files.enumerated().filter { $0.offset.isMultiple(of: 2) }.map(\.element), in: speaker)

        #expect(cache.isPresent(speaker))
    }

    @Test("without a manifest, a missing model folder (e.g. a failed legacy repair) is not present")
    func legacyMissingFolderIsNotPresent() throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let cache = fixture.makeCache()
        let segmenterFolder = speaker.folders[0]

        try fixture.write(files.filter { !$0.hasPrefix(segmenterFolder + "/") }, in: speaker)

        #expect(!cache.isPresent(speaker))
    }

    @Test("without a manifest, a folder holding only hidden files is empty")
    func legacyHiddenFilesDoNotCount() throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let cache = fixture.makeCache()
        let segmenterFolder = speaker.folders[0]
        try fixture.write(files.filter { !$0.hasPrefix(segmenterFolder + "/") }, in: speaker)

        try fixture.write(["\(segmenterFolder)/.DS_Store"], in: speaker)

        #expect(!cache.isPresent(speaker))
    }

    @Test("a manifest for another Whisper model is ignored")
    func manifestForOtherModelIsIgnored() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let cache = fixture.makeCache()
        try await cache.ensureDownloaded(ModelCacheFixture.whisperSource)
        let otherModel = ModelSource.whisper(model: "other-model", repo: MethodResolver.defaultRepo)

        #expect(cache.isPresent(ModelCacheFixture.whisperSource))
        #expect(fixture.records.manifest(for: otherModel) == nil)
        #expect(!cache.isPresent(otherModel))
    }

    @Test("Whisper's component directory is the model folder; SpeakerKit's is the whole repo")
    func componentDirectories() throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let cache = fixture.makeCache()
        let whisper = ModelCacheFixture.whisperSource

        #expect(cache.componentDirectory(whisper).lastPathComponent == ModelCacheFixture.whisperModel)
        #expect(cache.componentDirectory(speaker) == cache.repoDirectory(speaker))
        #expect(cache.repoDirectory(speaker).path.hasSuffix("/models/argmaxinc/speakerkit-coreml"))
    }
}

@Suite("ModelSource")
struct ModelSourceTests {
    @Test("SpeakerKit uses the SDK's default model patterns, repo and revision")
    func speakerIDMatchesSDK() {
        let source = ModelSource.speakerID
        #expect(source.repo == "argmaxinc/speakerkit-coreml")
        #expect(source.revision == "main")
        #expect(source.patterns.count == 3)
        #expect(zip(source.patterns, source.folders).allSatisfy { $0 == "\($1)/*" })
        #expect(source.folders.contains { $0.hasPrefix("speaker_segmenter/") })
        #expect(source.folders.contains { $0.hasPrefix("speaker_embedder/") })
        #expect(source.folders.contains { $0.hasPrefix("speaker_clusterer/") })
    }

    @Test("Whisper uses WhisperKit.download's glob for the model folder")
    func whisperPattern() {
        let source = ModelSource.whisper(model: "openai_whisper-tiny", repo: "argmaxinc/whisperkit-coreml")
        #expect(source.patterns == ["*openai_whisper-tiny/*"])
        #expect(source.folders == ["openai_whisper-tiny"])
        #expect(source.component == .whisper)
    }

    @Test("only SpeakerKit's SDK download skips non-empty folders (so only its repair deletes folders)")
    func onlySpeakerKitSkipsNonEmptyFolders() {
        #expect(ModelSource.speakerID.sdkSkipsNonEmptyFolders)
        #expect(!ModelCacheFixture.whisperSource.sdkSkipsNonEmptyFolders)
    }

    @Test("expected files keep only the source's folders, sorted and de-duplicated")
    func expectedFilesFiltering() {
        let source = ModelSource.whisper(model: "model", repo: "repo")
        let listed = ["model/b.bin", "model/a.bin", "model/a.bin", "distil-model/x.bin", "model.json"]

        #expect(source.expectedFiles(from: listed) == ["model/a.bin", "model/b.bin"])
        #expect(source.folder(containing: "model/a.bin") == "model")
        #expect(source.folder(containing: "distil-model/x.bin") == nil)
    }

    @Test("SpeakerKit's load config loads from the cache folder up front and never downloads")
    func speakerKitLoadConfig() {
        let folder = URL(fileURLWithPath: "/tmp/models/argmaxinc/speakerkit-coreml", isDirectory: true)
        let config = SpeakerKitConfigFactory.forLoading(modelFolder: folder)

        #expect(config.load)
        #expect(!config.download)
        #expect(config.modelDownloadConfig.modelFolder == folder.path)
    }

    @Test("WhisperKit's load config loads from the cache folder and never downloads")
    func whisperKitLoadConfig() {
        let folder = URL(fileURLWithPath: "/tmp/models/argmaxinc/whisperkit-coreml/model", isDirectory: true)
        let config = WhisperKitConfigFactory.forLoading(model: "model", repo: "argmaxinc/whisperkit-coreml", modelFolder: folder)

        #expect(config.load == true)
        #expect(!config.download)
        #expect(config.modelFolder == folder.path)
    }

    @Test("summary lists the first files and counts the rest")
    func summary() {
        #expect(ModelCache.summary(of: ["a", "b"]) == "a, b")
        #expect(ModelCache.summary(of: ["a", "b", "c", "d", "e"]) == "a, b, c and 2 more")
    }
}

@Suite("ModelCache.DownloadFailure")
struct ModelCacheDownloadFailureTests {
    @Test("a cancellation is reported as CancellationError")
    func cancellation() {
        let failure = ModelCache.DownloadFailure(CancellationError(), source: .speakerID)

        #expect(failure == .cancelled)
        #expect(failure.error is CancellationError)
    }

    @Test("any error once the task is cancelled is reported as a cancellation")
    func errorAfterCancellation() async {
        let failure = await Task {
            _ = withUnsafeCurrentTask { $0?.cancel() }
            return ModelCache.DownloadFailure(FakeSeamError(message: "aborted"), source: .speakerID)
        }.value

        #expect(failure == .cancelled)
    }

    @Test("a TranscriptionError passes through unchanged")
    func transcriptionErrorPassesThrough() {
        let error = TranscriptionError.downloadFailed("SpeakerKit files still missing after download (a.bin)")
        let failure = ModelCache.DownloadFailure(error, source: .speakerID)

        #expect(failure == .failed(error))
        #expect(failure.error as? TranscriptionError == error)
    }

    @Test("any other error is wrapped as downloadFailed naming the source")
    func otherErrorIsWrapped() {
        let failure = ModelCache.DownloadFailure(
            ModelCacheError.lockUnavailable("lock busy"),
            source: ModelCacheFixture.whisperSource
        )

        #expect(failure == .failed(.downloadFailed("WhisperKit: lock busy")))
    }
}

@Suite("ArgmaxSDK version")
struct ArgmaxSDKVersionTests {
    private struct Resolved: Decodable {
        let pins: [Pin]
    }

    private struct Pin: Decodable {
        let identity: String
        let state: PinState
    }

    private struct PinState: Decodable {
        let version: String?
    }

    @Test("ArgmaxSDK.version matches the argmax-oss-swift pin in Package.resolved")
    func versionMatchesPackageResolved() throws {
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // TranscriptionTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // Transcription
        let data = try Data(contentsOf: packageRoot.appendingPathComponent("Package.resolved"))
        let resolved = try JSONDecoder().decode(Resolved.self, from: data)
        let pin = try #require(resolved.pins.first { $0.identity == "argmax-oss-swift" })

        #expect(pin.state.version == ArgmaxSDK.version)
    }
}
