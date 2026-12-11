import Foundation

/// Resolves where on-device models are cached.
///
/// The ArgMax SDK (via its bundled HuggingFace Hub layer) otherwise defaults to
/// `~/Documents/huggingface`, which dumps a multi-GB cache into the user's
/// Documents folder — the wrong place for regenerable app-support data (it
/// clutters Documents and can get swept into iCloud/Desktop&Documents sync).
///
/// We override `downloadBase` to live under Application Support instead. The Hub
/// layer appends `models/<repo>` beneath this base, so models ultimately land at:
///
///     ~/Library/Application Support/Biscotti/models/argmaxinc/whisperkit-coreml/…
///     ~/Library/Application Support/Biscotti/models/argmaxinc/speakerkit-coreml/…
///
/// The same literal subdirectory name is used regardless of which process
/// (the app or the `BiscottiTranscriber` XPC service) creates it, so both share
/// one cache.
enum ModelStorage {
    /// Test seam: when set, overrides `downloadBase` for the current task.
    /// Used by `FluidModelStoreTests` to isolate file operations.
    @TaskLocal static var overrideBase: URL?

    /// Base directory handed to WhisperKit / SpeakerKit as their `downloadBase`.
    static var downloadBase: URL {
        if let override = overrideBase { return override }
        return _defaultBase
    }

    private static let _defaultBase: URL = {
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first ?? URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent("Biscotti", isDirectory: true)
    }()

    /// The directory the Hub layer fills with downloaded models
    /// (`downloadBase/models/<repo>/…`). Also used by ``FluidModelStore`` for
    /// Fluid model storage alongside Hub-managed models.
    static var modelsDirectory: URL {
        downloadBase.appendingPathComponent("models", isDirectory: true)
    }

    /// Remove a specific directory from the model cache.
    /// No-op if the directory does not exist.
    static func removeDirectory(_ url: URL) throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: url.path) else { return }
        try fileManager.removeItem(at: url)
    }
}
