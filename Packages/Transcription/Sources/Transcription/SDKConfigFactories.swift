import Foundation
import SpeakerKit
import WhisperKit

/// Shared SpeakerKit configuration builder used by ``InProcessTranscriptionEngine``,
/// ``SpeakerAnalyzer``, ``ModelSource/speakerID`` and the SDK download step
/// (``SDKModelDownloader``, for its download config).
enum SpeakerKitConfigFactory {
    /// Build a SpeakerKit (Pyannote) configuration anchored at the shared cache.
    ///
    /// - Parameter modelFolder: When set, the SDK loads from this folder (the
    ///   repo root holding the model folders) and never downloads.
    static func make(
        download: Bool,
        load: Bool,
        downloadBase: URL = ModelStorage.downloadBase,
        modelFolder: URL? = nil
    ) -> PyannoteConfig {
        PyannoteConfig(
            downloadBase: downloadBase.path,
            modelFolder: modelFolder?.path,
            download: download,
            load: load,
            verbose: false
        )
    }

    /// A read-only configuration for the load path: loads the models in
    /// `modelFolder` (``ModelCache/componentDirectory(_:)``) when the
    /// instance is created, and never downloads, touches the network or
    /// writes to the cache. All downloading goes through ``ModelCache`` under
    /// its lock.
    ///
    /// Loading up front (not lazily on the first diarization, the SDK's
    /// default) keeps the CoreML load inside the caller's model-work
    /// serialization, and reports a failure as a load failure.
    static func forLoading(
        modelFolder: URL,
        downloadBase: URL = ModelStorage.downloadBase
    ) -> PyannoteConfig {
        make(download: false, load: true, downloadBase: downloadBase, modelFolder: modelFolder)
    }
}

/// Shared WhisperKit configuration builder used by ``InProcessTranscriptionEngine``.
/// (The SDK download step, ``SDKModelDownloader``, calls `WhisperKit.download`
/// directly, as `WhisperKit.init` does with `download: true` and no
/// `modelFolder`, so it can pass a progress callback.)
enum WhisperKitConfigFactory {
    /// Build a WhisperKit configuration anchored at the shared cache.
    static func make(
        model: String,
        repo: String,
        load: Bool,
        download: Bool,
        downloadBase: URL = ModelStorage.downloadBase,
        modelFolder: URL? = nil
    ) -> WhisperKitConfig {
        WhisperKitConfig(
            model: model,
            downloadBase: downloadBase,
            modelRepo: repo,
            modelFolder: modelFolder?.path,
            verbose: false,
            load: load,
            download: download
        )
    }

    /// A read-only configuration for the load path: loads the model in
    /// `modelFolder` (``ModelCache/componentDirectory(_:)``) without listing
    /// or downloading model files. All model downloading goes through
    /// ``ModelCache`` under its lock.
    ///
    /// The tokenizer still resolves as before: from the model folder or the
    /// SDK's tokenizer cache under `downloadBase`, fetched from the Hub only
    /// if neither has it (a separate repo that ``ModelCache`` does not manage).
    static func forLoading(
        model: String,
        repo: String,
        modelFolder: URL,
        downloadBase: URL = ModelStorage.downloadBase
    ) -> WhisperKitConfig {
        make(
            model: model,
            repo: repo,
            load: true,
            download: false,
            downloadBase: downloadBase,
            modelFolder: modelFolder
        )
    }
}
