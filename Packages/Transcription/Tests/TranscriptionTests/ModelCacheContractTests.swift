import Foundation
import SpeakerKit
import Testing
import WhisperKit
@testable import Transcription

/// Live contract tests: ``ModelCache``'s detection against the real SDK and
/// Hub. They catch drift the gating tests cannot (a renamed pattern, a moved
/// cache layout, a repackaged repo) and carry the upstream canary for
/// argmax-oss-swift#491. Network + real downloads, so `make test-ai` only.
///
/// Nested in ``AIModelTestSuite`` to share its `.serialized` trait: the
/// Whisper check starts from the shared cache the other AI tests download
/// into (and copies it before changing anything).
extension AIModelTestSuite {
    @Suite("Model cache contract (live SDK + Hub)")
    struct ModelCacheContractTests {
        private func makeDownloadBase() throws -> URL {
            let base = FileManager.default.temporaryDirectory
                .appendingPathComponent("ModelCacheContract-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            return base
        }

        /// Copies the shared cache's Whisper model folder, and the Hub's
        /// download metadata for it, into `base`, so destructive checks never
        /// touch the app's models. On APFS the copy is a clone: no network and
        /// next to no disk.
        private func copyWhisperModel(_ source: ModelSource, from shared: ModelCache, into base: URL) throws -> ModelCache {
            let copy = ModelCache.live(downloadBase: base)
            let model = shared.componentDirectory(source).lastPathComponent
            let metadata = ".cache/huggingface/download/\(model)"
            for folder in [model, metadata] {
                let original = shared.repoDirectory(source).appendingPathComponent(folder, isDirectory: true)
                guard FileManager.default.fileExists(atPath: original.path) else { continue }
                let target = copy.repoDirectory(source).appendingPathComponent(folder, isDirectory: true)
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: original, to: target)
            }
            return copy
        }

        /// A file inside a compiled model bundle, so its folder stays non-empty without it.
        private func bundledFile(in manifest: ModelManifest) throws -> String {
            try #require(manifest.files.first { $0.contains(".mlmodelc/") })
        }

        @Test(
            "SpeakerKit: a real download verifies, sits where the SDK puts it, and repairs after losing a file",
            .tags(.aiModel),
            .enabled(if: AITestGate.isEnabled)
        )
        func speakerKitContract() async throws {
            let base = try makeDownloadBase()
            defer { try? FileManager.default.removeItem(at: base) }
            let cache = ModelCache.live(downloadBase: base)
            let source = ModelSource.speakerID

            // A real download is complete by the live listing and gets a manifest.
            #expect(try await cache.ensureDownloaded(source) == .downloaded)
            let manifest = try #require(cache.records.manifest(for: source))

            // Complete: the SDK's update step keeps the valid local copy and the listing is unchanged.
            #expect(try await cache.ensureDownloaded(source) == .alreadyComplete)

            // Layout: the detector looks where the SDK writes, and every listed file is there.
            let sdkRepo = ModelDownloader(config: ModelDownloadConfig(modelRepo: source.repo, revision: source.revision))
                .localRepoLocation(downloadBase: base)
            #expect(sdkRepo.standardizedFileURL.path == cache.repoDirectory(source).standardizedFileURL.path)
            #expect(cache.missing(manifest.files, of: source).isEmpty)

            // Losing a file reads as incomplete; the download path repairs it and the models load.
            let removed = try bundledFile(in: manifest)
            try FileManager.default.removeItem(at: cache.repoDirectory(source).appendingPathComponent(removed))
            #expect(!cache.isPresent(source))
            #expect(try await cache.ensureDownloaded(source) == .downloaded)
            #expect(cache.isPresent(source))

            // The read-only load path loads the models from where the cache put them.
            let speakerKit = try await SpeakerKit(SpeakerKitConfigFactory.forLoading(
                modelFolder: cache.componentDirectory(source),
                downloadBase: base
            ))
            await speakerKit.unloadModels()
        }

        /// When this fails, argmax-oss-swift has fixed #491: its own cache check
        /// now rejects a partial download. Re-evaluate whether ``ModelCache``'s
        /// repair is still needed (the XPC error bridge is unrelated and stays).
        @Test(
            "Upstream canary: the SDK's cache check still accepts a partial download (argmax-oss-swift#491)",
            .tags(.aiModel),
            .enabled(if: AITestGate.isEnabled)
        )
        func sdkStillAcceptsPartialDownload() async throws {
            let base = try makeDownloadBase()
            defer { try? FileManager.default.removeItem(at: base) }
            let cache = ModelCache.live(downloadBase: base)
            let source = ModelSource.speakerID
            try await cache.ensureDownloaded(source)
            let manifest = try #require(cache.records.manifest(for: source))
            let removed = try bundledFile(in: manifest)
            try FileManager.default.removeItem(at: cache.repoDirectory(source).appendingPathComponent(removed))

            let sdkDownloader = ModelDownloader(
                config: SpeakerKitConfigFactory.make(download: false, load: false, downloadBase: base).modelDownloadConfig
            )
            do {
                _ = try await sdkDownloader.resolveRepo(patterns: source.patterns, downloadBase: base, download: false)
            } catch {
                Issue.record("The SDK now rejects a partial cache (argmax-oss-swift#491 fixed?): \(error)")
            }
        }

        @Test(
            "WhisperKit: the cached model verifies, sits where WhisperKit loads it, and a missing file is re-fetched without deleting the folder",
            .tags(.aiModel),
            .enabled(if: AITestGate.isEnabled)
        )
        func whisperKitContract() async throws {
            // The shared cache: downloads the model here if missing (the other AI
            // tests download it too, via ensureModelsDownloaded).
            let shared = ModelCache.live()
            let settings = MethodResolver.resolve(.current)
            let source = ModelSource.forComponent(.whisper, settings: settings)

            #expect(try await shared.ensureDownloaded(source) != .deferredToSDK)
            let manifest = try #require(shared.records.manifest(for: source))
            #expect(shared.missing(manifest.files, of: source).isEmpty)

            // Everything below runs on a copy in a temp cache.
            let base = try makeDownloadBase()
            defer { try? FileManager.default.removeItem(at: base) }
            let cache = try copyWhisperModel(source, from: shared, into: base)
            #expect(cache.missing(manifest.files, of: source).isEmpty)

            let whisperFolder = try await WhisperKit.download(
                variant: settings.sttModel,
                downloadBase: base,
                from: source.repo
            )
            #expect(whisperFolder.standardizedFileURL.path == cache.componentDirectory(source).standardizedFileURL.path)

            // Repair relies on WhisperKit.download re-fetching a missing file
            // into a non-empty folder (no folder deletion). A small file keeps this cheap.
            let removed = try #require(manifest.files.first { $0.hasSuffix("coremldata.bin") })
            let removedURL = cache.repoDirectory(source).appendingPathComponent(removed)
            let untouched = try #require(manifest.files.first { $0 != removed })
            let untouchedURL = cache.repoDirectory(source).appendingPathComponent(untouched)
            let untouchedCreated = try FileManager.default.attributesOfItem(atPath: untouchedURL.path)[.creationDate] as? Date
            try FileManager.default.removeItem(at: removedURL)
            #expect(try await cache.ensureDownloaded(source) == .downloaded)
            #expect(FileManager.default.fileExists(atPath: removedURL.path))
            let untouchedCreatedAfter = try FileManager.default.attributesOfItem(atPath: untouchedURL.path)[.creationDate] as? Date
            #expect(untouchedCreatedAfter == untouchedCreated)

            // The read-only load path loads the model from that folder.
            let whisperKit = try await WhisperKit(WhisperKitConfigFactory.forLoading(
                model: settings.sttModel,
                repo: settings.sttModelRepo,
                modelFolder: cache.componentDirectory(source),
                downloadBase: base
            ))
            await whisperKit.unloadModels()
        }
    }
}
