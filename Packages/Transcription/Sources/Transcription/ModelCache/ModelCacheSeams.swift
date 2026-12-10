import Foundation
import SpeakerKit
import WhisperKit

/// Lists the files a Hub repo holds for some glob patterns.
///
/// The testable seam for ``ModelCache``'s expected-file list. Production asks
/// the Hub through the SDK (``HubModelFileLister``); tests return fixed lists.
protocol ModelFileListing: Sendable {
    /// Repo-relative paths of the files in `repo` at `revision` matching any of `patterns`.
    func listFiles(repo: String, revision: String, matching patterns: [String]) async throws -> [String]
}

/// Runs the SDK's own download for a model source.
///
/// The testable seam for the network download in ``ModelCache``. Production
/// runs the SDK's download entry points (``SDKModelDownloader``); tests write
/// files instead.
protocol ModelSourceDownloading: Sendable {
    /// Downloads `source`, passing on the SDK's Hub `Progress` reports as
    /// they come (see ``ModelCache/showsTransfer(_:)`` for what they mean).
    func download(_ source: ModelSource, progress: @escaping @Sendable (Progress) -> Void) async throws
}

/// Lists repo files with the SDK's public `ModelDownloader.fetchFilenames`,
/// the same listing (and glob matching) its downloads use.
struct HubModelFileLister: ModelFileListing {
    let downloadBase: URL

    func listFiles(repo: String, revision: String, matching patterns: [String]) async throws -> [String] {
        let downloader = ModelDownloader(config: ModelDownloadConfig(
            downloadBase: downloadBase.path,
            modelRepo: repo,
            revision: revision
        ))
        return try await downloader.fetchFilenames(matching: patterns, downloadBase: downloadBase)
    }
}

/// Downloads through the same SDK calls a `download: true` init makes, adding
/// the progress callback the inits do not pass, and loads nothing: loading
/// is the load path's job.
struct SDKModelDownloader: ModelSourceDownloading {
    let downloadBase: URL

    func download(_ source: ModelSource, progress: @escaping @Sendable (Progress) -> Void) async throws {
        switch source.kind {
        case let .whisper(model):
            // What `WhisperKit.init` runs for a named model with `download: true`
            // and no `modelFolder` (`setupModels`): an online listing + snapshot.
            _ = try await WhisperKit.download(
                variant: model,
                downloadBase: downloadBase,
                from: source.repo,
                progressCallback: progress
            )
        case .speakerID:
            // What `SpeakerKit.init` runs with `download: true`
            // (`PyannoteModelLoader.resolveModels`): `resolveRepo` over the
            // same patterns, repo and revision.
            let config = SpeakerKitConfigFactory.make(
                download: true, load: false, downloadBase: downloadBase
            ).modelDownloadConfig
            _ = try await ModelDownloader(config: config).resolveRepo(
                patterns: source.patterns,
                downloadBase: downloadBase,
                download: true,
                progressCallback: progress
            )
        }
    }
}
