import Foundation

/// Biscotti's record that a model source was verified complete: the files the
/// repo listed for it when they were all on disk.
///
/// Written only after a listing-verified download (or adoption of an existing
/// complete one), as the last step, so its presence means "these files were
/// all here"; checking it again needs no network.
struct ModelManifest: Codable, Equatable {
    let repo: String
    let revision: String
    let patterns: [String]

    /// Repo-relative paths of every expected file.
    let files: [String]

    /// The argmax-oss-swift version that downloaded or adopted the files.
    let sdkVersion: String
    let writtenAt: Date

    /// Whether this manifest was written for `source` (same repo, revision and
    /// patterns). A manifest for another model variant says nothing about it.
    func describes(_ source: ModelSource) -> Bool {
        repo == source.repo && revision == source.revision && patterns == source.patterns
    }
}

/// A tripped repair circuit breaker: right after a successful SDK download our
/// detector still saw files missing, so it disagrees with the SDK and must not
/// delete anything for this component until the user deletes the models or
/// the SDK version changes.
struct RepairBreakerRecord: Codable, Equatable {
    let sdkVersion: String
    let missingFiles: [String]
    let trippedAt: Date
}

/// Reads and writes the model cache's bookkeeping files in one directory
/// (`<models>/.biscotti/`): one manifest, one breaker and one cross-process
/// lock file per component.
///
/// The state lives on disk, not in memory or the app's defaults, because the
/// app, its XPC worker and `voiceprint-cli` are separate processes sharing
/// one cache.
struct ModelCacheRecords {
    /// Extension of the lock files. Lock files are never deleted (see
    /// ``ModelCacheFileLock``), so a wipe of the cache skips them.
    static let lockFileExtension = "lock"

    let directory: URL

    /// The lock file for `component`. One per component, so a multi-GB
    /// Whisper download in one process does not hold up Speaker ID in another.
    func lockFile(for component: ModelComponent) -> URL {
        directory.appendingPathComponent("\(component.rawValue).\(Self.lockFileExtension)")
    }

    func manifestFile(for component: ModelComponent) -> URL {
        directory.appendingPathComponent("\(component.rawValue).manifest.json")
    }

    func breakerFile(for component: ModelComponent) -> URL {
        directory.appendingPathComponent("\(component.rawValue).repair-breaker.json")
    }

    // MARK: Manifest

    /// The manifest written for `source`, or `nil` if there is none (or it
    /// is unreadable, or describes another source).
    func manifest(for source: ModelSource) -> ModelManifest? {
        guard let manifest = read(ModelManifest.self, from: manifestFile(for: source.component)),
              manifest.describes(source)
        else { return nil }
        return manifest
    }

    /// Atomically replaces the manifest for `manifest`'s component.
    func writeManifest(_ manifest: ModelManifest, for component: ModelComponent) throws {
        try write(manifest, to: manifestFile(for: component))
    }

    func removeManifest(for component: ModelComponent) throws {
        try removeIfPresent(manifestFile(for: component))
    }

    // MARK: Breaker

    /// Whether the breaker for `component` was tripped under `sdkVersion`.
    /// A trip recorded under another SDK version no longer counts.
    func isBreakerTripped(for component: ModelComponent, sdkVersion: String) -> Bool {
        read(RepairBreakerRecord.self, from: breakerFile(for: component))?.sdkVersion == sdkVersion
    }

    func tripBreaker(_ record: RepairBreakerRecord, for component: ModelComponent) throws {
        try write(record, to: breakerFile(for: component))
    }

    func resetBreaker(for component: ModelComponent) throws {
        try removeIfPresent(breakerFile(for: component))
    }

    // MARK: File I/O

    private func read<Record: Decodable>(_: Record.Type, from file: URL) -> Record? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? Self.decoder.decode(Record.self, from: data)
    }

    private func write(_ record: some Encodable, to file: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Self.encoder.encode(record).write(to: file, options: .atomic)
    }

    private func removeIfPresent(_ file: URL) throws {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        try FileManager.default.removeItem(at: file)
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
