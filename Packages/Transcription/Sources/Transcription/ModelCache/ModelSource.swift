import Foundation
import SpeakerKit
import WhisperKit

/// Where one model component comes from on the Hub and where the SDK puts it.
///
/// The patterns are the ones the SDK itself downloads with, so the expected
/// file list is whatever the repo holds for them today: no file names are
/// hard-coded here, and a repackaged model is picked up as-is.
struct ModelSource: Equatable {
    /// Which SDK model this is, with what the SDK needs to download it.
    enum Kind: Equatable {
        /// A WhisperKit model folder (e.g. `openai_whisper-large-v3-v20240930_626MB`).
        case whisper(model: String)
        /// The SpeakerKit (Pyannote) segmenter, embedder and PLDA models.
        case speakerID
    }

    let kind: Kind

    /// Hub repo id (e.g. `argmaxinc/speakerkit-coreml`).
    let repo: String

    /// Hub revision the SDK downloads from. Never pinned: upstream fixes and
    /// re-packaging should reach users.
    let revision: String

    /// Glob patterns the SDK downloads with.
    let patterns: [String]

    /// Repo-relative folders the patterns fill. Every expected file lives in
    /// one. Where the SDK trusts any non-empty folder
    /// (``sdkSkipsNonEmptyFolders``), repair deletes a folder with missing
    /// files so the SDK's cache check fails and it downloads again.
    let folders: [String]

    var component: ModelComponent {
        switch kind {
        case .whisper: .whisper
        case .speakerID: .speakerID
        }
    }

    /// Whether the SDK's download skips a folder that already has files in it.
    ///
    /// SpeakerKit downloads through `ModelDownloader.resolveRepo`, whose cache
    /// check (`patternsExistLocally`) accepts any non-empty folder and whose
    /// offline snapshot validates only the files present, so a missing file
    /// is never fetched unless its folder is gone (repair deletes it first),
    /// and a complete copy never picks up files added upstream.
    /// `WhisperKit.download` never uses that check: it always lists the repo
    /// and snapshots online, and the Hub client re-fetches any file missing on
    /// disk. A Whisper repair therefore deletes nothing (the folder is up to 3 GB).
    var sdkSkipsNonEmptyFolders: Bool {
        switch kind {
        case .whisper: false
        case .speakerID: true
        }
    }

    /// Short name used in error messages and logs.
    var label: String {
        switch kind {
        case .whisper: "WhisperKit"
        case .speakerID: "SpeakerKit"
        }
    }

    /// The repo-relative paths of `listedFiles` that belong to this source's
    /// folders, sorted and de-duplicated.
    func expectedFiles(from listedFiles: [String]) -> [String] {
        let inFolders = listedFiles.filter { file in
            folders.contains { file.hasPrefix($0 + "/") }
        }
        return Array(Set(inFolders)).sorted()
    }

    /// The folder (from ``folders``) that holds the repo-relative `file`.
    func folder(containing file: String) -> String? {
        folders.first { file.hasPrefix($0 + "/") }
    }
}

// MARK: - Sources for the shipped models

extension ModelSource {
    /// The SpeakerKit models, using the SDK's default model infos and repo
    /// (the same ones ``SpeakerKitConfigFactory`` configs resolve to).
    static let speakerID: ModelSource = {
        let downloadConfig = SpeakerKitConfigFactory.make(download: true, load: false).modelDownloadConfig
        let models: [ModelInfo] = [.segmenter(), .embedder(), .plda()]
        return ModelSource(
            kind: .speakerID,
            repo: downloadConfig.modelRepo,
            revision: downloadConfig.revision,
            patterns: models.map(\.downloadPattern),
            folders: models.map(\.description)
        )
    }()

    /// A WhisperKit model folder. The pattern is the one `WhisperKit.download`
    /// lists and snapshots (`"*<variant>/*"`, at the default revision).
    static func whisper(model: String, repo: String) -> ModelSource {
        ModelSource(
            kind: .whisper(model: model),
            repo: repo,
            revision: "main",
            patterns: ["*\(model)/*"],
            folders: [model]
        )
    }

    /// The source for `component` under the given method settings.
    /// The source for `component` under the given method settings.
    ///
    /// Only `.whisper` and `.speakerID` have Hub-based sources managed by
    /// ``ModelCache``. Fluid models (`.cohere`, `.parakeet`) are managed by
    /// ``FluidModelStore`` and must not be passed here.
    static func forComponent(
        _ component: ModelComponent,
        settings: ResolvedMethodSettings
    ) -> ModelSource {
        switch component {
        case .whisper:
            whisper(model: settings.sttModel, repo: settings.sttModelRepo)
        case .speakerID:
            speakerID
        case .cohere, .parakeet:
            fatalError("Fluid models are managed by FluidModelStore, not ModelCache")
        }
    }
}
