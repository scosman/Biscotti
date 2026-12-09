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
/// creates the SDK object with `download: true` (``SDKModelDownloader``);
/// tests write files instead.
protocol ModelSourceDownloading: Sendable {
    func download(_ source: ModelSource) async throws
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

/// Downloads through the SDK exactly as a `download: true` init does, then
/// drops the instance: loading is the load path's job.
struct SDKModelDownloader: ModelSourceDownloading {
    let downloadBase: URL

    func download(_ source: ModelSource) async throws {
        switch source.kind {
        case let .whisper(model):
            _ = try await WhisperKit(WhisperKitConfigFactory.make(
                model: model,
                repo: source.repo,
                load: false,
                download: true,
                downloadBase: downloadBase
            ))
        case .speakerID:
            _ = try await SpeakerKit(SpeakerKitConfigFactory.make(
                download: true,
                load: false,
                downloadBase: downloadBase
            ))
        }
    }
}
