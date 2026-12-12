import Foundation
import Testing
@testable import Transcription

// MARK: - Overlapping engine calls

@Suite("InProcessTranscriptionEngine - overlapping model work")
struct EngineModelWorkTests {
    private let files = ModelCacheFixture.speakerFiles

    /// Starts a speaker-ID download on `engine` in a new task.
    private func startSpeakerDownload(_ engine: InProcessTranscriptionEngine) -> Task<Void, Error> {
        Task { try await engine.ensureModelsDownloaded(components: [.speakerID], status: { _ in }, progress: nil) }
    }

    /// Runs two overlapping repairs of a partial install (the first download
    /// blocks part-way) and checks the second never deletes what the first
    /// is writing: it waits, finds the source complete, and only runs the
    /// SDK's update download.
    ///
    /// - Parameter waitUntilSecondIsQueued: Returns once the second call is
    ///   waiting for the first.
    private func checkOverlappingRepair(
        first: InProcessTranscriptionEngine,
        second: InProcessTranscriptionEngine,
        fixture: ModelCacheFixture,
        waitUntilSecondIsQueued: () async -> Void
    ) async throws {
        try fixture.write(Array(files.dropFirst()), in: .speakerID)
        // The first download re-writes the segmenter folder minus its first
        // file, then blocks: a concurrent repair would see that file missing
        // and delete the folder.
        let inFlight = files[1]
        await fixture.downloader.enqueue(.writeThenBlock([inFlight]))
        let firstCall = startSpeakerDownload(first)
        #expect(await eventually { await fixture.downloader.blockedDownloadStarted })

        let secondCall = startSpeakerDownload(second)
        await waitUntilSecondIsQueued()
        #expect(fixture.exists(inFlight, in: .speakerID))

        await fixture.downloader.releaseBlockedDownload()
        try await firstCall.value
        try await secondCall.value
        // The repair, then the second call's update check (no second repair).
        #expect(await fixture.downloader.downloadedSources.count == 2)
        #expect(!fixture.records.isBreakerTripped(for: .speakerID, sdkVersion: ArgmaxSDK.version))
        #expect(await second.modelsPresent(components: [.speakerID]))
    }

    @Test("overlapping calls on one engine repair once and never delete an in-flight download")
    func overlappingCallsOnOneEngine() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let engine = fixture.makeEngine()

        try await checkOverlappingRepair(first: engine, second: engine, fixture: fixture) {
            #expect(await eventually { await engine.queuedModelWorkCount == 1 })
        }
    }

    @Test("two engines sharing the cache (as the XPC worker's connections do) are serialized by the file lock")
    func overlappingCallsOnTwoEngines() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }

        let lockFile = fixture.records.lockFile(for: .speakerID)

        try await checkOverlappingRepair(first: fixture.makeEngine(), second: fixture.makeEngine(), fixture: fixture) {
            #expect(await eventually { ModelCacheFileLock.waiterCount(on: lockFile) == 1 })
        }
    }

    @Test("overlapping calls for different components both get their component")
    func overlappingDifferentComponents() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let engine = fixture.makeEngine()
        await fixture.downloader.enqueue(.writeThenBlock([]))

        let whisperCall = Task {
            try await engine.ensureModelsDownloaded(components: [.whisper], status: { _ in }, progress: nil)
        }
        #expect(await eventually { await fixture.downloader.blockedDownloadStarted })
        let speakerCall = startSpeakerDownload(engine)
        #expect(await eventually { await engine.queuedModelWorkCount == 1 })
        await fixture.downloader.releaseBlockedDownload()
        try await whisperCall.value
        try await speakerCall.value

        #expect(await fixture.downloader.downloadedSources.map(\.component) == [.whisper, .speakerID])
        #expect(await engine.modelsPresent(components: [.whisper, .speakerID]))
    }

    @Test("a cancelled call throws CancellationError and does not fail the call queued behind it")
    func cancelledPredecessorDoesNotFailSuccessor() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let engine = fixture.makeEngine()
        await fixture.downloader.enqueue(.writeThenBlock([]))

        let firstCall = startSpeakerDownload(engine)
        #expect(await eventually { await fixture.downloader.blockedDownloadStarted })
        let secondCall = startSpeakerDownload(engine)
        #expect(await eventually { await engine.queuedModelWorkCount == 1 })
        firstCall.cancel()

        await #expect(throws: CancellationError.self) { try await firstCall.value }
        try await secondCall.value
        #expect(await engine.modelsPresent(components: [.speakerID]))
    }

    @Test("a call cancelled while queued behind another stops before any disk, lock or network work")
    func cancelledWhileQueuedDoesNoWork() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let engine = fixture.makeEngine()
        await fixture.downloader.enqueue(.writeThenBlock([]))
        let firstCall = startSpeakerDownload(engine)
        #expect(await eventually { await fixture.downloader.blockedDownloadStarted })
        let listings = await fixture.lister.callCount

        let queuedCall = startSpeakerDownload(engine)
        #expect(await eventually { await engine.queuedModelWorkCount == 1 })
        queuedCall.cancel()
        await fixture.downloader.releaseBlockedDownload()

        try await firstCall.value
        await #expect(throws: CancellationError.self) { try await queuedCall.value }
        #expect(await fixture.downloader.downloadedSources.count == 1)
        #expect(await fixture.lister.callCount == listings)
    }

    @Test("a delete cancelled while queued behind another call deletes nothing")
    func deleteCancelledWhileQueuedDeletesNothing() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let engine = fixture.makeEngine()
        try await engine.ensureModelsDownloaded(components: [.speakerID], status: { _ in }, progress: nil)
        await fixture.downloader.enqueue(.writeThenBlock([]))
        let updateCall = startSpeakerDownload(engine)
        #expect(await eventually { await fixture.downloader.blockedDownloadStarted })

        let deleteCall = Task { try await engine.deleteModels([.speakerID]) }
        #expect(await eventually { await engine.queuedModelWorkCount == 1 })
        deleteCall.cancel()
        await fixture.downloader.releaseBlockedDownload()

        try await updateCall.value
        await #expect(throws: CancellationError.self) { try await deleteCall.value }
        #expect(await engine.modelsPresent(components: [.speakerID]))
    }

    @Test("a cancelled download leaves the status at needsDownload, not error")
    func cancellationIsNotAnError() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let engine = fixture.makeEngine()
        await fixture.downloader.enqueue(.writeThenBlock([]))

        let call = startSpeakerDownload(engine)
        #expect(await eventually { await fixture.downloader.blockedDownloadStarted })
        call.cancel()

        await #expect(throws: CancellationError.self) { try await call.value }
        #expect(await engine.status() == .needsDownload)
    }

    @Test("a cancelled update check returns to the status it started from, so loaded models stay ready")
    func cancelledUpdateCheckKeepsReady() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        try await fixture.makeEngine().ensureModelsDownloaded(components: [.speakerID], status: { _ in }, progress: nil)
        let engine = fixture.makeEngine(initialStatus: .ready)
        await fixture.downloader.enqueue(.transferThenBlock)

        let call = startSpeakerDownload(engine)
        #expect(await eventually { await fixture.downloader.blockedDownloadStarted })
        call.cancel()

        await #expect(throws: CancellationError.self) { try await call.value }
        #expect(await engine.status() == .ready)
    }

    @Test("a download cancelled after an earlier failure ends at needsDownload, not the old error")
    func cancelledAfterErrorEndsAtNeedsDownload() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let engine = fixture.makeEngine()
        await fixture.downloader.enqueue(.fail(FakeSeamError(message: "offline")), .writeThenBlock([]))
        await #expect(throws: TranscriptionError.self) {
            try await engine.ensureModelsDownloaded(components: [.speakerID], status: { _ in }, progress: nil)
        }
        guard case .error = await engine.status() else {
            Issue.record("Expected status .error after the failed download")
            return
        }

        let call = startSpeakerDownload(engine)
        #expect(await eventually { await fixture.downloader.blockedDownloadStarted })
        call.cancel()

        await #expect(throws: CancellationError.self) { try await call.value }
        #expect(await engine.status() == .needsDownload)
    }

    @Test("a failed update check on complete models does not fail the download call")
    func failedUpdateCheckDoesNotFail() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let engine = fixture.makeEngine()
        try await engine.ensureModelsDownloaded(components: [.speakerID], status: { _ in }, progress: nil)
        await fixture.downloader.enqueue(.fail(FakeSeamError(message: "offline")))

        try await engine.ensureModelsDownloaded(components: [.speakerID], status: { _ in }, progress: nil)

        #expect(await engine.modelsPresent(components: [.speakerID]))
        if case .error = await engine.status() {
            Issue.record("An offline update check must not move the status to error")
        }
    }

    @Test("the lock is per component: a blocked Whisper download does not hold up Speaker ID elsewhere")
    func perComponentLocks() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        await fixture.downloader.enqueue(.writeThenBlock([]))
        let whisperCall = Task {
            try await fixture.makeEngine().ensureModelsDownloaded(components: [.whisper], status: { _ in }, progress: nil)
        }
        #expect(await eventually { await fixture.downloader.blockedDownloadStarted })

        // Another engine (another connection or process) gets Speaker ID meanwhile.
        let speakerFinished = Flag()
        let speakerCall = Task {
            try await fixture.makeEngine().ensureModelsDownloaded(components: [.speakerID], status: { _ in }, progress: nil)
            await speakerFinished.set()
        }
        // Bounded, so a regression (Speaker ID waiting for Whisper's lock)
        // fails here instead of hanging; Whisper is released either way.
        let finishedWhileWhisperBlocked = await eventually { await speakerFinished.isSet }
        await fixture.downloader.releaseBlockedDownload()
        let speakerResult = await speakerCall.result
        try await whisperCall.value
        try speakerResult.get()

        #expect(finishedWhileWhisperBlocked)
        #expect(fixture.makeCache().isPresent(.speakerID))
    }

    @Test("a manifest showing a missing file reads as not present, and the next download repairs it")
    func missingFileIsRepairedOnNextDownload() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let engine = fixture.makeEngine()
        try await engine.ensureModelsDownloaded(components: [.speakerID], status: { _ in }, progress: nil)
        try fixture.remove(files[0], in: .speakerID)
        #expect(await !engine.modelsPresent(components: [.speakerID]))

        let collector = StatusCollector()
        try await engine.ensureModelsDownloaded(components: [.speakerID], status: { collector.append($0) }, progress: nil)

        #expect(await engine.modelsPresent(components: [.speakerID]))
        #expect(collector.values == ["Downloading speaker ID model"])
        #expect(await fixture.downloader.downloadedSources.count == 2)
    }

    @Test("a verification failure surfaces as downloadFailed and moves the status to error")
    func verificationFailureSurfaces() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let engine = fixture.makeEngine()
        await fixture.downloader.enqueue(.writeAllExcept([files[0]]))

        await #expect(throws: TranscriptionError.self) {
            try await engine.ensureModelsDownloaded(components: [.speakerID], status: { _ in }, progress: nil)
        }

        guard case let .error(error) = await engine.status(), case .downloadFailed = error else {
            Issue.record("Expected status .error(.downloadFailed)")
            return
        }
    }

    @Test("deleteModels removes the component and re-arms repair")
    func deleteModelsReArmsRepair() async throws {
        let fixture = try ModelCacheFixture()
        defer { fixture.cleanUp() }
        let engine = fixture.makeEngine()
        await fixture.downloader.enqueue(.writeAllExcept([files[0]]))
        await #expect(throws: TranscriptionError.self) {
            try await engine.ensureModelsDownloaded(components: [.speakerID], status: { _ in }, progress: nil)
        }

        try await engine.deleteModels([.speakerID])

        #expect(await !engine.modelsPresent(components: [.speakerID]))
        #expect(!fixture.records.isBreakerTripped(for: .speakerID, sdkVersion: ArgmaxSDK.version))
        try await engine.ensureModelsDownloaded(components: [.speakerID], status: { _ in }, progress: nil)
        #expect(await engine.modelsPresent(components: [.speakerID]))
    }
}

// MARK: - Locks

@Suite("ModelCacheFileLock")
struct ModelCacheFileLockTests {
    private func makeLockFile() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("ModelCacheFileLockTests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("cache.lock")
    }

    private func cleanUp(_ file: URL) {
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }

    @Test("a second holder waits until the first releases")
    func secondHolderWaits() async throws {
        let file = makeLockFile()
        defer { cleanUp(file) }
        let first = try await ModelCacheFileLock.acquire(file, pollInterval: .milliseconds(5))
        let secondAcquired = Flag()

        let second = Task {
            let lock = try await ModelCacheFileLock.acquire(file, pollInterval: .milliseconds(5))
            await secondAcquired.set()
            lock.release()
        }
        #expect(await eventually { ModelCacheFileLock.waiterCount(on: file) == 1 })
        #expect(await !secondAcquired.isSet)

        first.release()
        try await second.value
        #expect(await secondAcquired.isSet)
        #expect(ModelCacheFileLock.waiterCount(on: file) == 0)
    }

    @Test("a cancelled waiter gives up without taking or leaking the lock")
    func cancelledWaiterGivesUp() async throws {
        let file = makeLockFile()
        defer { cleanUp(file) }
        let first = try await ModelCacheFileLock.acquire(file, pollInterval: .milliseconds(5))

        let waiter = Task {
            let lock = try await ModelCacheFileLock.acquire(file, pollInterval: .milliseconds(5))
            lock.release()
        }
        #expect(await eventually { ModelCacheFileLock.waiterCount(on: file) == 1 })
        waiter.cancel()

        await #expect(throws: CancellationError.self) { try await waiter.value }
        #expect(ModelCacheFileLock.waiterCount(on: file) == 0)
        first.release()
        let next = try await ModelCacheFileLock.acquire(file, pollInterval: .milliseconds(5))
        next.release()
    }

    @Test("flock errors: busy waits, unsupported file systems proceed unlocked, anything else fails")
    func lockErrorResponses() {
        #expect(ModelCacheFileLock.response(toLockError: EWOULDBLOCK) == .wait)
        #expect(ModelCacheFileLock.response(toLockError: EINTR) == .wait)
        #expect(ModelCacheFileLock.response(toLockError: ENOTSUP) == .proceedUnlocked)
        #expect(ModelCacheFileLock.response(toLockError: EOPNOTSUPP) == .proceedUnlocked)
        #expect(ModelCacheFileLock.response(toLockError: EBADF) == .fail)
        #expect(ModelCacheFileLock.response(toLockError: ENOLCK) == .fail)
    }

    @Test("release is idempotent")
    func releaseIsIdempotent() async throws {
        let file = makeLockFile()
        defer { cleanUp(file) }
        let lock = try await ModelCacheFileLock.acquire(file, pollInterval: .milliseconds(5))
        #expect(!isFree(file))

        lock.release()
        lock.release()

        #expect(isFree(file))
    }

    @Test("dropping a holder without release() releases its lock")
    func deinitReleases() async throws {
        let file = makeLockFile()
        defer { cleanUp(file) }
        try await acquireAndDrop(file)

        #expect(isFree(file))
    }

    private func acquireAndDrop(_ file: URL) async throws {
        let lock = try await ModelCacheFileLock.acquire(file, pollInterval: .milliseconds(5))
        withExtendedLifetime(lock) {
            #expect(!isFree(file))
        }
    }

    /// Whether the lock on `file` is free right now: one non-blocking try on
    /// a separate open file description, so it never waits.
    private func isFree(_ file: URL) -> Bool {
        let descriptor = open(file.path, O_RDWR)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { return false }
        flock(descriptor, LOCK_UN)
        return true
    }
}

@Suite("AsyncSerialLock")
struct AsyncSerialLockTests {
    @Test("holders never overlap, and every waiter eventually runs")
    func mutualExclusion() async {
        let lock = AsyncSerialLock()
        let tracker = OverlapTracker()

        await withTaskGroup(of: Void.self) { group in
            for _ in 0 ..< 20 {
                group.addTask {
                    await lock.acquire()
                    await tracker.enter()
                    try? await Task.sleep(for: .milliseconds(1))
                    await tracker.leave()
                    lock.release()
                }
            }
        }

        #expect(await tracker.maxConcurrent == 1)
        #expect(await tracker.completed == 20)
    }

    @Test("waiters run in arrival order")
    func firstInFirstOut() async {
        let lock = AsyncSerialLock()
        let order = OrderLog()
        await lock.acquire()

        var waiters: [Task<Void, Never>] = []
        for index in 0 ..< 5 {
            waiters.append(Task {
                await lock.acquire()
                await order.append(index)
                lock.release()
            })
            // Each waiter queues before the next one starts.
            #expect(await eventually { lock.waiterCount == index + 1 })
        }
        lock.release()
        for waiter in waiters {
            await waiter.value
        }

        #expect(await order.values == [0, 1, 2, 3, 4])
    }
}

// MARK: - Helpers

private actor Flag {
    private(set) var isSet = false

    func set() {
        isSet = true
    }
}

private actor OverlapTracker {
    private var current = 0
    private(set) var maxConcurrent = 0
    private(set) var completed = 0

    func enter() {
        current += 1
        maxConcurrent = max(maxConcurrent, current)
    }

    func leave() {
        current -= 1
        completed += 1
    }
}

private actor OrderLog {
    private(set) var values: [Int] = []

    func append(_ value: Int) {
        values.append(value)
    }
}
