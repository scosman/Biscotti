import Foundation
@testable import Transcription

// MARK: - Fixtures

/// A model cache rooted in a fresh temp directory, with fake listing and
/// download seams. Each test gets its own, so tests can run in parallel.
struct ModelCacheFixture {
    let downloadBase: URL
    let lister: FakeFileLister
    let downloader: FakeSourceDownloader

    /// A small stand-in for the SpeakerKit repo: the real source (patterns
    /// and folders from the SDK) with a few files per folder.
    static let speakerFiles: [String] = ModelSource.speakerID.folders.flatMap { folder in
        ["\(folder)/Model.mlmodelc/coremldata.bin", "\(folder)/Model.mlmodelc/weights/weight.bin"]
    }

    static let whisperModel = MethodResolver.sttModel
    static let whisperFiles = [
        "\(whisperModel)/AudioEncoder.mlmodelc/weights/weight.bin",
        "\(whisperModel)/TextDecoder.mlmodelc/weights/weight.bin",
        "\(whisperModel)/config.json"
    ]

    static var whisperSource: ModelSource {
        .whisper(model: whisperModel, repo: MethodResolver.defaultRepo)
    }

    init() throws {
        downloadBase = FileManager.default.temporaryDirectory
            .appendingPathComponent("ModelCacheTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: downloadBase, withIntermediateDirectories: true)
        let repoFiles: [String: [String]] = [
            ModelSource.speakerID.repo: Self.speakerFiles,
            MethodResolver.defaultRepo: Self.whisperFiles
        ]
        lister = FakeFileLister(filesByRepo: repoFiles)
        downloader = FakeSourceDownloader(downloadBase: downloadBase, filesByRepo: repoFiles)
    }

    func makeCache(sdkVersion: String = ArgmaxSDK.version) -> ModelCache {
        ModelCache(
            downloadBase: downloadBase,
            lister: lister,
            downloader: downloader,
            sdkVersion: sdkVersion,
            lockPollInterval: .milliseconds(10)
        )
    }

    func makeEngine(initialStatus: ModelStatus = .needsDownload) -> InProcessTranscriptionEngine {
        InProcessTranscriptionEngine(
            diskSpaceChecker: AmpleDiskSpace(), modelCache: makeCache(), initialStatus: initialStatus
        )
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: downloadBase)
    }

    // MARK: Files

    func url(of file: String, in source: ModelSource) -> URL {
        makeCache().repoDirectory(source).appendingPathComponent(file)
    }

    func exists(_ file: String, in source: ModelSource) -> Bool {
        FileManager.default.fileExists(atPath: url(of: file, in: source).path)
    }

    func write(_ files: [String], in source: ModelSource) throws {
        for file in files {
            try writeFile(at: url(of: file, in: source))
        }
    }

    func remove(_ file: String, in source: ModelSource) throws {
        try FileManager.default.removeItem(at: url(of: file, in: source))
    }

    var records: ModelCacheRecords {
        makeCache().records
    }
}

/// Writes an empty file at `url`, creating its parent folders.
func writeFile(at url: URL) throws {
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true
    )
    try Data().write(to: url)
}

struct AmpleDiskSpace: DiskSpaceChecking {
    func checkAvailableSpace(requiredBytes _: Int64) {}
}

struct FakeSeamError: Error, Equatable {
    let message: String
}

// MARK: - Fake lister

/// Returns a fixed file list per repo, or fails; counts calls. Queued
/// responses, if any, answer the next calls first, in order.
actor FakeFileLister: ModelFileListing {
    private var filesByRepo: [String: [String]]
    private var failure: FakeSeamError?
    private var queued: [Result<[String], FakeSeamError>] = []
    private(set) var callCount = 0

    init(filesByRepo: [String: [String]]) {
        self.filesByRepo = filesByRepo
    }

    func listFiles(repo: String, revision _: String, matching _: [String]) async throws -> [String] {
        callCount += 1
        if !queued.isEmpty {
            return try queued.removeFirst().get()
        }
        if let failure { throw failure }
        return filesByRepo[repo] ?? []
    }

    /// Makes every later call fail (after any queued responses).
    func fail(with error: FakeSeamError) {
        failure = error
    }

    /// Answers the next calls with these responses, in order.
    func enqueue(_ responses: Result<[String], FakeSeamError>...) {
        queued.append(contentsOf: responses)
    }

    func setFiles(_ files: [String], forRepo repo: String) {
        filesByRepo[repo] = files
    }
}

// MARK: - Fake downloader

/// Stands in for the SDK download: writes a repo's files into the cache,
/// following a queue of per-call behaviours (default: write every file).
///
/// Like the SDK's online snapshot, every download that does not throw ends
/// with a progress report showing every file complete, whether or not
/// anything transferred (except ``Behavior/offline``, which reports nothing,
/// as the SDK's offline snapshot does). Only the transfer behaviours report
/// a transfer.
actor FakeSourceDownloader: ModelSourceDownloading {
    enum Behavior {
        /// Writes every file of the source's repo; reports no transfer.
        case writeAll
        /// Reports a file part-way through transferring, then writes every file.
        case transfer
        /// Reports a file part-way through transferring, then waits for
        /// ``releaseBlockedDownload()`` (cancellable), then writes every file.
        case transferThenBlock
        /// Writes every file except these (an SDK that accepts a partial cache).
        case writeAllExcept([String])
        /// Throws without writing anything.
        case fail(FakeSeamError)
        /// Deletes these files, then throws: an update whose file replacement
        /// failed (the SDK removes the old file before moving the new one in).
        case removeThenFail([String], FakeSeamError)
        /// The SDK's offline snapshot (taken when the network is down): writes
        /// nothing, reports no progress, and returns successfully.
        case offline
        /// Writes these files, then waits for ``releaseBlockedDownload()``
        /// (cancellable), then writes the rest.
        case writeThenBlock([String])
    }

    private let downloadBase: URL
    private var filesByRepo: [String: [String]]
    private var behaviors: [Behavior] = []
    private var isReleased = false
    private(set) var downloadedSources: [ModelSource] = []
    private(set) var blockedDownloadStarted = false

    init(downloadBase: URL, filesByRepo: [String: [String]]) {
        self.downloadBase = downloadBase
        self.filesByRepo = filesByRepo
    }

    /// Queues behaviours for the next download calls, in order.
    func enqueue(_ next: Behavior...) {
        behaviors.append(contentsOf: next)
    }

    func releaseBlockedDownload() {
        isReleased = true
    }

    /// Changes what a download writes for `repo` (an upstream change).
    func setFiles(_ files: [String], forRepo repo: String) {
        filesByRepo[repo] = files
    }

    func download(_ source: ModelSource, progress: @escaping @Sendable (Progress) -> Void) async throws {
        downloadedSources.append(source)
        let files = filesByRepo[source.repo] ?? []
        let behavior: Behavior = behaviors.isEmpty ? .writeAll : behaviors.removeFirst()
        switch behavior {
        case .writeAll:
            try write(files, in: source)
        case .transfer:
            progress(.hubSnapshot(fileCount: files.count, completedFiles: 0, currentFilePercent: 40))
            try write(files, in: source)
        case .transferThenBlock:
            progress(.hubSnapshot(fileCount: files.count, completedFiles: 0, currentFilePercent: 40))
            try await block()
            try write(files, in: source)
        case let .writeAllExcept(skipped):
            try write(files.filter { !skipped.contains($0) }, in: source)
        case let .fail(error):
            throw error
        case let .removeThenFail(removed, error):
            try remove(removed, in: source)
            throw error
        case .offline:
            return
        case let .writeThenBlock(first):
            try write(first, in: source)
            try await block()
            try write(files, in: source)
        }
        progress(.hubSnapshot(fileCount: files.count, completedFiles: files.count))
    }

    private func block() async throws {
        blockedDownloadStarted = true
        while !isReleased {
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func write(_ files: [String], in source: ModelSource) throws {
        for file in files {
            try writeFile(at: repoDirectory(source).appendingPathComponent(file))
        }
    }

    private func remove(_ files: [String], in source: ModelSource) throws {
        for file in files {
            try FileManager.default.removeItem(at: repoDirectory(source).appendingPathComponent(file))
        }
    }

    private func repoDirectory(_ source: ModelSource) -> URL {
        downloadBase
            .appendingPathComponent("models", isDirectory: true)
            .appendingPathComponent(source.repo, isDirectory: true)
    }
}

// MARK: - Progress

extension Progress {
    /// A `Progress` shaped like the SDK's Hub snapshot report: one unit per
    /// file, each file a child counting to 100, the first `completedFiles`
    /// done and the next at `currentFilePercent` if given. `throughput`
    /// (bytes/s) is set as the SDK sets it while a file transfers.
    static func hubSnapshot(
        fileCount: Int,
        completedFiles: Int,
        currentFilePercent: Int64? = nil,
        throughput: Double? = nil
    ) -> Progress {
        let snapshot = Progress(totalUnitCount: Int64(fileCount))
        for index in 0 ..< fileCount {
            let file = Progress(totalUnitCount: 100, parent: snapshot, pendingUnitCount: 1)
            if index < completedFiles {
                file.completedUnitCount = 100
            } else if index == completedFiles, let currentFilePercent {
                file.completedUnitCount = currentFilePercent
            }
        }
        if let throughput {
            snapshot.setUserInfoObject(throughput, forKey: .throughputKey)
        }
        return snapshot
    }
}

// MARK: - Polling

/// Polls `condition` until it holds or `timeout` passes; returns whether it held.
func eventually(
    timeout: Duration = .seconds(5),
    _ condition: @Sendable () async -> Bool
) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await condition()
}
