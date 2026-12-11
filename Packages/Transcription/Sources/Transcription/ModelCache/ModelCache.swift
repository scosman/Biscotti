import Foundation
import os.log
import Synchronization

/// Keeps downloaded models complete, working around the SDK accepting a
/// partial download as a valid cache.
///
/// The SDK's cache check (`ModelDownloader.resolveRepo`) only requires each
/// pattern folder to be non-empty, and its offline snapshot hashes only the
/// files that are present; it never compares against the repo's file list.
/// An interrupted download is therefore accepted on every launch and CoreML
/// fails at load ([argmax-oss-swift#491](https://github.com/argmaxinc/argmax-oss-swift/issues/491)).
///
/// A source is in one of three states:
/// - **complete**: our manifest is present and every file it lists exists.
///   Checked offline. The SDK download still runs (WhisperKit picks up
///   upstream model updates; SpeakerKit's cache check keeps its valid local
///   copy), but a failure there (e.g. offline) is logged and the complete
///   local copy is kept, unless the failed update left a listed file missing.
/// - **incomplete**: a file the manifest or a fresh listing expects is
///   missing. Only a fresh listing (which also shows the Hub is reachable)
///   decides what to repair; this is the only state that deletes anything.
///   Without a listing (offline), nothing is deleted: the SDK download runs,
///   and if files the manifest lists are still missing the call fails with
///   a retriable error (no breaker), rather than succeeding on a partial copy.
/// - **unknown**: no manifest and no listing (offline, Hub error, or a
///   listing that matches none of the source's folders). Nothing is deleted
///   and no manifest is written; the SDK's own download runs as it would
///   without this type. If a model folder is still empty afterwards (e.g. an
///   interrupted repair deleted it), the call fails with a retriable error.
///
/// Repair deletes only the folders holding missing files, and only where the
/// SDK would otherwise skip them (``ModelSource/sdkSkipsNonEmptyFolders``),
/// runs the SDK download once, and verifies against the listing. If files
/// are still missing after an SDK download that ran online, and a second
/// listing names them too (so neither an offline download nor an upstream
/// change is mistaken for it), the detector disagrees with the SDK (drift),
/// so a persistent circuit breaker turns repair off for that component
/// until the user deletes the models or the SDK version changes.
/// Each call does at most one delete and one download per source and never
/// retries, and repair only runs when a caller asks to download, so there is
/// no download loop.
///
/// Every download, repair and delete holds the component's cross-process
/// lock (``ModelCacheFileLock``). Load paths never download: they build the
/// SDK objects read-only from ``componentDirectory(_:)``.
///
/// A download is announced (``ensureDownloaded(_:onDownload:)``'s
/// `onDownload`) only when one is expected or bytes are moving, so the
/// update check that every transcription job runs on a complete model stays
/// silent.
struct ModelCache {
    /// What ``ensureDownloaded(_:onDownload:)`` did.
    enum Outcome: Equatable {
        /// Complete before the call (per manifest, or a listing check that
        /// adopted the files by writing one) and the model files on disk are
        /// unchanged as far as the listing shows. The SDK download step may
        /// have run (and may have failed, e.g. offline).
        case alreadyComplete
        /// Complete before the call; the SDK download brought the files in
        /// line with a changed upstream listing and the manifest was rewritten.
        case updated
        /// Missing files (all of them, on a fresh install) were downloaded and
        /// the result verified against the listing (or, with no listing,
        /// against the existing manifest).
        case downloaded
        /// The state was unknown (no manifest, no listing) or the breaker is
        /// tripped, so the SDK's own download ran without a listing to verify
        /// it against.
        case deferredToSDK

        /// Whether files on disk changed in a way a loaded model should pick up.
        var replacedFiles: Bool {
            self == .updated || self == .downloaded
        }
    }

    private static let log = Logger(
        subsystem: "net.scosman.biscotti",
        category: "ModelCache"
    )

    /// Base directory handed to the SDK; models land in `<downloadBase>/models/<repo>/`.
    let downloadBase: URL
    let lister: any ModelFileListing
    let downloader: any ModelSourceDownloading

    /// The argmax-oss-swift version in use; scopes the circuit breaker.
    var sdkVersion = ArgmaxSDK.version

    /// Time between attempts to take the cross-process lock.
    var lockPollInterval: Duration = .milliseconds(250)

    /// The production cache at ``ModelStorage/downloadBase``, using the SDK.
    static func live(downloadBase: URL = ModelStorage.downloadBase) -> ModelCache {
        ModelCache(
            downloadBase: downloadBase,
            lister: HubModelFileLister(downloadBase: downloadBase),
            downloader: SDKModelDownloader(downloadBase: downloadBase)
        )
    }

    var modelsDirectory: URL {
        downloadBase.appendingPathComponent("models", isDirectory: true)
    }

    var records: ModelCacheRecords {
        ModelCacheRecords(directory: modelsDirectory.appendingPathComponent(".biscotti", isDirectory: true))
    }

    /// Where the Hub client writes `source`'s repo (`<downloadBase>/models/<repo>`).
    func repoDirectory(_ source: ModelSource) -> URL {
        modelsDirectory.appendingPathComponent(source.repo, isDirectory: true)
    }

    /// The directory holding all of `source`'s files: the model folder for
    /// WhisperKit (its repo holds other variants), the whole repo for SpeakerKit.
    func componentDirectory(_ source: ModelSource) -> URL {
        switch source.kind {
        case let .whisper(model):
            repoDirectory(source).appendingPathComponent(model, isDirectory: true)
        case .speakerID:
            repoDirectory(source)
        }
    }

    // MARK: - Download

    /// Makes sure `source` is downloaded, repairing a partial download and
    /// letting the SDK fetch upstream updates for a complete one.
    ///
    /// Holds the component's cross-process lock throughout, so another
    /// process cannot delete files this call is downloading (or the reverse).
    ///
    /// - Parameter onDownload: Called when this call downloads: before any
    ///   network work when the source is known offline to be missing files
    ///   (fresh install, partial download), before the SDK download when a
    ///   listing shows files missing or the state is unknown, and otherwise
    ///   (a complete source's update check, or a filled install while repair
    ///   is off) only once the SDK starts
    ///   transferring bytes. Never called for a complete source whose update
    ///   check transfers nothing. May be called more than once, from any thread.
    /// - Throws: `CancellationError` if cancelled (also when the SDK download
    ///   returns once cancelled); ``ModelCacheError/lockUnavailable(_:)``;
    ///   the SDK's download error (never when the source was already
    ///   complete); or ``TranscriptionError/downloadFailed(_:)`` if files are
    ///   still missing after the download (tripping the breaker only on
    ///   confirmed drift, see ``verifyDownload(of:expected:sdkRanOnline:)``),
    ///   a failed update check left a file missing, or a folder cannot be deleted.
    @discardableResult
    func ensureDownloaded(
        _ source: ModelSource,
        onDownload: @escaping @Sendable () -> Void = {}
    ) async throws -> Outcome {
        let lock = try await takeLock(for: source.component)
        defer { lock.release() }

        let manifest = records.manifest(for: source)
        if let manifest, missing(manifest.files, of: source).isEmpty {
            return try await refresh(source, from: manifest, onDownload: onDownload)
        }
        // A manifest naming a missing file, or empty folders: a download is
        // certain. Filled folders without a manifest may be complete; the
        // listing below decides (with repair off, only an SDK transfer announces).
        if manifest != nil || !hasFilledFolders(source) {
            onDownload()
        }
        if records.isBreakerTripped(for: source.component, sdkVersion: sdkVersion) {
            Self.log.notice("\(source.label, privacy: .public): repair is off after an earlier verification mismatch; using the SDK download as-is")
            try await runSDKDownload(source, onDownload: onDownload)
            return .deferredToSDK
        }
        guard let expected = try await expectedFiles(of: source) else {
            onDownload()
            try await runSDKDownload(source, onDownload: onDownload)
            return try verifyWithoutListing(source, manifest: manifest)
        }

        let missingBefore = missing(expected, of: source)
        guard !missingBefore.isEmpty else {
            return try await refresh(source, from: writeManifest(expected, for: source), onDownload: onDownload)
        }
        Self.log.notice("\(source.label, privacy: .public): \(missingBefore.count) file(s) missing; repairing (\(Self.summary(of: missingBefore), privacy: .public))")
        onDownload()
        if source.sdkSkipsNonEmptyFolders {
            try removeFolders(holding: missingBefore, of: source)
        }
        let sdkRanOnline = try await runSDKDownload(source, onDownload: onDownload)
        try await verifyDownload(of: source, expected: expected, sdkRanOnline: sdkRanOnline)
        return .downloaded
    }

    /// Runs the SDK download, calling `onDownload` once the SDK reports
    /// bytes moving (see ``showsTransfer(_:)``).
    ///
    /// - Returns: Whether the SDK reported any progress, i.e. its Hub
    ///   snapshot ran online. In v1.1.1 an online snapshot always reports at
    ///   least once (at the very end); the offline one never does (it only
    ///   validates the files already present). The SDK takes the offline
    ///   path when `NWPathMonitor` says the network is down, and SpeakerKit's
    ///   `resolveRepo` also takes it whenever every pattern folder is
    ///   non-empty. Repair deletes the folders holding missing files first,
    ///   so after a repair only the network state decides.
    /// - Throws: The SDK's error, or `CancellationError` once the task is
    ///   cancelled even if the SDK returned (its offline snapshot never checks).
    @discardableResult
    private func runSDKDownload(_ source: ModelSource, onDownload: @escaping @Sendable () -> Void) async throws -> Bool {
        let reported = ProgressReportFlag()
        try await downloader.download(source) { progress in
            reported.set()
            if Self.showsTransfer(progress) {
                onDownload()
            }
        }
        try Task.checkCancellation()
        return reported.isSet
    }

    /// Whether a Hub snapshot `Progress` report means bytes are moving.
    ///
    /// The SDK's snapshot (`HubApi.snapshot`, v1.1.1) reports progress only
    /// while a file transfers: a file already up to date returns before any
    /// report. It sets a file's share complete when that file is done, and
    /// the per-file throughput (`.throughputKey`) only while one transfers.
    /// It also reports once at the very end, every file complete, whether or
    /// not anything transferred; that report alone is not a transfer.
    static func showsTransfer(_ progress: Progress) -> Bool {
        progress.userInfo[.throughputKey] != nil
            || progress.completedUnitCount < progress.totalUnitCount
    }

    /// Runs the SDK download for a source that is complete per `manifest`, so
    /// upstream updates arrive (WhisperKit lists and snapshots online;
    /// SpeakerKit's own cache check keeps a valid local copy without network).
    ///
    /// Never trips the breaker. A failed download (e.g. offline) is logged
    /// and the complete local copy kept; the call fails only on cancellation,
    /// or if that failure left a listed file missing (the SDK deletes a file
    /// it is replacing before moving the new copy in, and does not restore it
    /// if the move fails): then with a retriable error, so the next call
    /// repairs it. After a successful WhisperKit download, the manifest is
    /// rewritten if the listing changed and every listed file is on disk.
    /// SpeakerKit skips that listing (see the comment below).
    ///
    /// Silent unless the SDK transfers bytes (an upstream update): then
    /// `onDownload` is called as the transfer starts.
    private func refresh(
        _ source: ModelSource,
        from manifest: ModelManifest,
        onDownload: @escaping @Sendable () -> Void
    ) async throws -> Outcome {
        do {
            try await runSDKDownload(source, onDownload: onDownload)
        } catch {
            try Self.rethrowIfCancelled(error)
            let lost = missing(manifest.files, of: source)
            guard lost.isEmpty else {
                Self.log.error("\(source.label, privacy: .public): update check failed (\(error.localizedDescription, privacy: .public)) and left \(lost.count) file(s) missing (\(Self.summary(of: lost), privacy: .public))")
                throw TranscriptionError.downloadFailed(
                    "\(source.label) update failed and left files missing; try again (\(Self.summary(of: lost)))"
                )
            }
            Self.log.info("\(source.label, privacy: .public): update check failed (\(error.localizedDescription, privacy: .public)); keeping the complete local copy")
            return .alreadyComplete
        }
        // SpeakerKit's download keeps a valid local copy without fetching
        // additions, so a listing here could only log that, on every job.
        guard !source.sdkSkipsNonEmptyFolders else { return .alreadyComplete }
        guard let expected = try await expectedFiles(of: source), expected != manifest.files else {
            return .alreadyComplete
        }
        let notFetched = missing(expected, of: source)
        guard notFetched.isEmpty else {
            // The SDK reported success yet left listed files out; the local
            // copy is complete per its manifest, so keep it rather than delete it.
            Self.log.notice("\(source.label, privacy: .public): the listing has \(notFetched.count) file(s) the SDK did not fetch; keeping the complete local copy (\(Self.summary(of: notFetched), privacy: .public))")
            return .alreadyComplete
        }
        Self.log.notice("\(source.label, privacy: .public): upstream file list changed; manifest updated")
        writeManifest(expected, for: source)
        return .updated
    }

    /// The files the repo lists for `source`, or `nil` when the state is
    /// unknown (listing failed or matched nothing in the source's folders).
    private func expectedFiles(of source: ModelSource) async throws -> [String]? {
        let listed: [String]
        do {
            listed = try await lister.listFiles(repo: source.repo, revision: source.revision, matching: source.patterns)
        } catch {
            try Self.rethrowIfCancelled(error)
            Self.log.info("\(source.label, privacy: .public): file listing unavailable (\(error.localizedDescription, privacy: .public))")
            return nil
        }
        let expected = source.expectedFiles(from: listed)
        if expected.isEmpty {
            Self.log.info("\(source.label, privacy: .public): file listing matched none of its folders")
            return nil
        }
        return expected
    }

    /// Checks a download the SDK reported as successful (`expected` is the
    /// listing it was repairing against). Trips the breaker, so later calls
    /// stop repairing, only on confirmed drift: the SDK download ran online
    /// and a fresh listing still names files that were in `expected` and are
    /// missing. Anything short of that fails the call with a retriable error.
    private func verifyDownload(of source: ModelSource, expected: [String], sdkRanOnline: Bool) async throws {
        let missingAfter = missing(expected, of: source)
        guard !missingAfter.isEmpty else {
            writeManifest(expected, for: source)
            return
        }
        // An SDK snapshot that went offline (the network dropped after our
        // listing) validates only the files present and reports success,
        // which looks just like drift. "No progress" means offline here only
        // because repair deleted the folders holding missing files, so
        // SpeakerKit's non-empty-folder shortcut cannot apply (see
        // ``runSDKDownload(_:onDownload:)``).
        guard sdkRanOnline else {
            Self.log.error("\(source.label, privacy: .public): files still missing after a download that ran offline; not turning repair off (\(Self.summary(of: missingAfter), privacy: .public))")
            throw Self.offlineRepairFailure(source, detail: Self.summary(of: missingAfter))
        }
        // List again before blaming the SDK: upstream may have changed.
        guard let relisted = try await expectedFiles(of: source) else {
            Self.log.error("\(source.label, privacy: .public): files still missing after download and the file list is now unavailable; not turning repair off (\(Self.summary(of: missingAfter), privacy: .public))")
            throw Self.offlineRepairFailure(source, detail: Self.summary(of: missingAfter))
        }
        let stillMissing = missing(relisted, of: source)
        guard !stillMissing.isEmpty else {
            writeManifest(relisted, for: source)
            return
        }
        // A file only the second listing names was added upstream after the
        // SDK listed the repo: not drift.
        let expectedSet = Set(expected)
        let confirmed = stillMissing.filter(expectedSet.contains)
        guard !confirmed.isEmpty else {
            Self.log.error("\(source.label, privacy: .public): the file list changed during the download; not turning repair off (\(Self.summary(of: stillMissing), privacy: .public))")
            throw TranscriptionError.downloadFailed(
                "\(source.label) files changed upstream during the download; try again (\(Self.summary(of: stillMissing)))"
            )
        }
        Self.log.fault("\(source.label, privacy: .public): files still missing after a successful SDK download; turning repair off for SDK \(sdkVersion, privacy: .public). Missing: \(confirmed.joined(separator: ", "), privacy: .public)")
        let record = RepairBreakerRecord(sdkVersion: sdkVersion, missingFiles: confirmed, trippedAt: Date())
        do {
            try records.removeManifest(for: source.component)
            try records.tripBreaker(record, for: source.component)
        } catch {
            Self.log.error("\(source.label, privacy: .public): could not record the repair breaker: \(error.localizedDescription, privacy: .public)")
        }
        throw TranscriptionError.downloadFailed(
            "\(source.label) files still missing after download (\(Self.summary(of: confirmed)))"
        )
    }

    /// Checks an SDK download that had no listing to check against (offline,
    /// Hub error), using what is known offline: the files an earlier
    /// complete download's `manifest` lists, or else the check for an
    /// install without one (``hasFilledFolders(_:)``).
    ///
    /// Anything missing fails the call with a retriable error, without
    /// deleting anything or tripping the breaker: SpeakerKit's offline cache
    /// check accepts a partial folder, and the job would otherwise fail later
    /// at load. With no manifest, a source that passes the folder check is
    /// ``Outcome/deferredToSDK`` (state unknown).
    private func verifyWithoutListing(_ source: ModelSource, manifest: ModelManifest?) throws -> Outcome {
        guard let manifest else {
            guard hasFilledFolders(source) else {
                Self.log.error("\(source.label, privacy: .public): model folders still empty after download and the file list is unavailable; cannot repair until online")
                throw Self.offlineRepairFailure(source, detail: nil)
            }
            return .deferredToSDK
        }
        let stillMissing = missing(manifest.files, of: source)
        guard !stillMissing.isEmpty else { return .downloaded }
        Self.log.error("\(source.label, privacy: .public): \(stillMissing.count) file(s) missing and the file list is unavailable; cannot repair until online (\(Self.summary(of: stillMissing), privacy: .public))")
        throw Self.offlineRepairFailure(source, detail: Self.summary(of: stillMissing))
    }

    /// The retriable error for files still missing after a download that had
    /// no listing to repair against, or that did not reach the Hub.
    private static func offlineRepairFailure(_ source: ModelSource, detail: String?) -> TranscriptionError {
        let message = "\(source.label) files are missing and could not be re-downloaded; check the network and try again"
        return .downloadFailed(detail.map { "\(message) (\($0))" } ?? message)
    }

    /// Records that `files` are all present. Best effort: without a manifest
    /// the next download call re-checks against the listing.
    @discardableResult
    private func writeManifest(_ files: [String], for source: ModelSource) -> ModelManifest {
        let manifest = ModelManifest(
            repo: source.repo,
            revision: source.revision,
            patterns: source.patterns,
            files: files,
            sdkVersion: sdkVersion,
            writtenAt: Date()
        )
        do {
            try records.writeManifest(manifest, for: source.component)
        } catch {
            Self.log.error("\(source.label, privacy: .public): could not write the model manifest: \(error.localizedDescription, privacy: .public)")
        }
        return manifest
    }

    /// Deletes each folder that holds a missing file, so the SDK's cache
    /// check fails and it re-downloads. Never touches anything outside
    /// ``modelsDirectory``.
    private func removeFolders(holding missingFiles: [String], of source: ModelSource) throws {
        let folders = Set(missingFiles.compactMap(source.folder(containing:)))
        for folder in folders.sorted() {
            let url = repoDirectory(source).appendingPathComponent(folder, isDirectory: true)
            do {
                try removeInsideModelsDirectory(url)
            } catch {
                throw TranscriptionError.downloadFailed(
                    "Could not remove incomplete model folder \(folder): \(error.localizedDescription)"
                )
            }
        }
    }

    // MARK: - Presence

    /// Whether `source` is on disk, without touching the network.
    ///
    /// With a manifest, every file it lists must exist. Without one (an
    /// install from before manifests, one whose repair was switched off, or
    /// one whose repair download failed), ``hasFilledFolders(_:)`` decides;
    /// the next download call checks it against the listing.
    func isPresent(_ source: ModelSource) -> Bool {
        if let manifest = records.manifest(for: source) {
            return missing(manifest.files, of: source).isEmpty
        }
        return hasFilledFolders(source)
    }

    /// The check for an install without a manifest: every folder the source
    /// fills is non-empty and the source holds a `.mlmodelc`, as before
    /// manifests existed. Hidden files do not count, so this is stricter than
    /// the SDK's `patternsExistLocally` (a folder holding only `.DS_Store`
    /// reads as empty).
    private func hasFilledFolders(_ source: ModelSource) -> Bool {
        let repo = repoDirectory(source)
        let foldersFilled = source.folders.allSatisfy { folder in
            Self.hasVisibleItems(repo.appendingPathComponent(folder, isDirectory: true))
        }
        return foldersFilled && Self.containsCompiledModel(componentDirectory(source))
    }

    /// Repo-relative `files` that do not exist on disk.
    func missing(_ files: [String], of source: ModelSource) -> [String] {
        let repo = repoDirectory(source)
        return files.filter { file in
            !FileManager.default.fileExists(atPath: repo.appendingPathComponent(file).path)
        }
    }
}

// MARK: - Delete

extension ModelCache {
    /// Deletes `source`'s models, manifest and circuit breaker (an explicit
    /// user Delete is what re-arms repair). Waits for the component's lock so
    /// it never deletes files another process is downloading.
    ///
    /// - Throws: ``ModelCacheError`` if the lock cannot be taken or a file
    ///   cannot be deleted, or `CancellationError` if cancelled while waiting.
    func delete(_ source: ModelSource) async throws {
        let lock = try await takeLock(for: source.component)
        defer { lock.release() }
        do {
            try records.removeManifest(for: source.component)
            try records.resetBreaker(for: source.component)
            try removeInsideModelsDirectory(componentDirectory(source))
        } catch let error as ModelCacheError {
            throw error
        } catch {
            throw ModelCacheError.deleteFailed(
                "Could not delete the \(source.label) models: \(error.localizedDescription)"
            )
        }
    }

    /// Deletes everything in the model cache (all models, manifests and
    /// breakers) except the lock files, holding every component's lock.
    ///
    /// The lock files stay: unlinking one while another process holds it
    /// would let the next caller lock a fresh file and run alongside it.
    func deleteAll() async throws {
        var locks: [ModelCacheFileLock] = []
        defer { locks.forEach { $0.release() } }
        // Only lock Hub-managed components (whisper, speakerID). Fluid models
        // (cohere, parakeet) are managed by FluidModelStore, not ModelCache.
        // Always in the same order, so two wipes cannot deadlock.
        let hubComponents: [ModelComponent] = [.speakerID, .whisper]
        for component in hubComponents {
            let lock = try await takeLock(for: component)
            locks.append(lock)
        }
        do {
            for item in try contents(of: modelsDirectory) {
                if item.lastPathComponent == records.directory.lastPathComponent {
                    let recordFiles = try contents(of: item).filter {
                        $0.pathExtension != ModelCacheRecords.lockFileExtension
                    }
                    for recordFile in recordFiles {
                        try FileManager.default.removeItem(at: recordFile)
                    }
                } else {
                    try FileManager.default.removeItem(at: item)
                }
            }
        } catch {
            throw ModelCacheError.deleteFailed("Could not clear the model cache: \(error.localizedDescription)")
        }
    }

    // MARK: - Helpers

    private func takeLock(for component: ModelComponent) async throws -> ModelCacheFileLock {
        try await ModelCacheFileLock.acquire(records.lockFile(for: component), pollInterval: lockPollInterval)
    }

    private func removeInsideModelsDirectory(_ url: URL) throws {
        let root = modelsDirectory.standardizedFileURL.path
        let target = url.standardizedFileURL.path
        guard target.hasPrefix(root + "/") else {
            throw ModelCacheError.deleteFailed("Refusing to delete \(target): outside the model cache")
        }
        try ModelStorage.removeDirectory(url)
    }

    /// The items in `directory` (hidden ones included), or none if it does not exist.
    private func contents(of directory: URL) throws -> [URL] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    }

    /// Rethrows a cancellation (thrown as one, or any error once the task is
    /// cancelled) so callers see `CancellationError`, not a download failure.
    private static func rethrowIfCancelled(_ error: any Error) throws {
        if error is CancellationError { throw error }
        try Task.checkCancellation()
    }

    private static func hasVisibleItems(_ directory: URL) -> Bool {
        let items = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )
        return !(items ?? []).isEmpty
    }

    private static func containsCompiledModel(_ directory: URL) -> Bool {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return false }
        for case let url as URL in enumerator where url.pathExtension == "mlmodelc" {
            return true
        }
        return false
    }

    /// The first few of `files` for a log line or error message.
    static func summary(of files: [String], limit: Int = 3) -> String {
        let shown = files.prefix(limit).joined(separator: ", ")
        let hidden = files.count - limit
        return hidden > 0 ? "\(shown) and \(hidden) more" : shown
    }
}

extension ModelCache {
    /// An error from ``ensureDownloaded(_:onDownload:)`` as download callers report it.
    enum DownloadFailure: Equatable {
        /// The call was cancelled: report `CancellationError`, not a failure.
        case cancelled
        /// Anything else, as a ``TranscriptionError``. Errors of other types
        /// (the SDK's, ``ModelCacheError``) are wrapped as
        /// ``TranscriptionError/downloadFailed(_:)`` naming the source.
        case failed(TranscriptionError)

        init(_ error: any Error, source: ModelSource) {
            if error is CancellationError || Task.isCancelled {
                self = .cancelled
            } else {
                self = .failed(error as? TranscriptionError
                    ?? .downloadFailed("\(source.label): \(error.localizedDescription)"))
            }
        }

        /// The error to throw: `CancellationError` or the ``TranscriptionError``.
        var error: any Error {
            switch self {
            case .cancelled:
                CancellationError()
            case let .failed(failure):
                failure
            }
        }
    }
}

/// The argmax-oss-swift release this package builds against. Scopes the
/// repair circuit breaker; a unit test keeps it in step with this package's
/// `Package.resolved`.
///
/// The app and ManualTestApp projects are generated and resolve the
/// dependency (`from: "1.1.1"`) on their own, so a build there can pick up a
/// newer SDK than this constant says. That fails safe: the breaker is then
/// scoped to this string rather than the real version, so a new SDK does not
/// re-arm repair until this constant (and `Package.resolved`) are bumped.
enum ArgmaxSDK {
    static let version = "1.1.1"
}

/// Model cache failures that are not about downloading: taking a lock, or
/// deleting models. A download call reports these wrapped in
/// ``TranscriptionError/downloadFailed(_:)``; a Delete reports them as-is.
enum ModelCacheError: Error, LocalizedError, Equatable {
    /// A component's cross-process lock file could not be opened or locked.
    case lockUnavailable(String)
    /// Models or cache records could not be deleted.
    case deleteFailed(String)

    var errorDescription: String? {
        switch self {
        case let .lockUnavailable(detail), let .deleteFailed(detail):
            detail
        }
    }
}

/// Whether an SDK progress callback has fired; set from any thread.
private final class ProgressReportFlag: Sendable {
    private let reported = Mutex(false)

    func set() {
        reported.withLock { $0 = true }
    }

    var isSet: Bool {
        reported.withLock { $0 }
    }
}
