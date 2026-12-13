import AudioCapture
import BiscottiTestSupport
import DataStore
import Foundation
import Permissions
import Recording
import Testing

// MARK: - Test fixture

/// Bundles recording-specific test dependencies.
@MainActor
struct RecordingTestFixture {
    let controller: RecordingController
    let store: DataStore
    let fakeRecorder: FakeRecorder
    let storageRoot: URL
    let permissions: Permissions

    func cleanup() {
        try? FileManager.default.removeItem(at: storageRoot)
    }
}

@MainActor
private func makeFixture(
    micStatus: PermissionState = .authorized,
    micRequestResult: Bool = true,
    startError: (any Error)? = nil,
    probableDenied: Bool = false,
    stateValues: [CaptureState] = [],
    denialCheckDelay: Duration = .seconds(2)
) throws -> RecordingTestFixture {
    let store = try DataStore(storage: .inMemory)
    let micAuth = FakeMicAuthorizer(status: micStatus, requestResult: micRequestResult)
    let permissions = Permissions(
        mic: micAuth,
        systemAudioStore: InMemorySystemAudioPermissionStore()
    )

    let storageRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("RecordingTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: storageRoot, withIntermediateDirectories: true)

    let fakeRecorder = FakeRecorder(
        startError: startError,
        probableDenied: probableDenied,
        stateValues: stateValues
    )

    let controller = RecordingController(
        store: store,
        permissions: permissions,
        storageRoot: storageRoot,
        makeRecorder: { fakeRecorder },
        denialCheckDelay: denialCheckDelay
    )

    return RecordingTestFixture(
        controller: controller,
        store: store,
        fakeRecorder: fakeRecorder,
        storageRoot: storageRoot,
        permissions: permissions
    )
}

// MARK: - Start / Stop tests

@Suite("RecordingController -- start and stop")
struct RecordingStartStopTests {
    @Test("Start creates meeting and links audio refs")
    @MainActor
    func startCreatesMeetingAndLinksAudioRefs() async throws {
        let fix = try makeFixture()
        defer { fix.cleanup() }

        await fix.controller.start()

        #expect(fix.controller.state.isRecording == true)
        #expect(fix.controller.state.meetingID != nil)
        #expect(fix.controller.lastError == nil)
        #expect(fix.fakeRecorder.backing.startCalled == true)

        // Pre-record probe is removed — the real tap surfaces the TCC prompt.
        #expect(fix.fakeRecorder.backing.requestPermissionsCalled == false)

        // Verify meeting was created in the store
        let meetingID = try #require(fix.controller.state.meetingID)
        try await fix.store.read { store in
            let meeting = try #require(try store.meeting(id: meetingID))
            #expect(meeting.title == "Untitled Meeting")
        }

        // Verify audio refs were attached
        try await fix.store.read { store in
            let audioRefs = try store.fetchAllAudioRefs()
            let count = audioRefs.count
            let hasMic = audioRefs.contains(where: { $0.role == .mic })
            let hasSystem = audioRefs.contains(where: { $0.role == .system })
            #expect(count == 2)
            #expect(hasMic)
            #expect(hasSystem)
        }
    }

    @Test("Start with an explicit title uses it for the created meeting")
    @MainActor
    func startWithTitleCreatesTitledMeeting() async throws {
        let fix = try makeFixture()
        defer { fix.cleanup() }

        await fix.controller.start(title: "Named by Caller")

        let meetingID = try #require(fix.controller.state.meetingID)
        try await fix.store.read { store in
            let meeting = try #require(try store.meeting(id: meetingID))
            #expect(meeting.title == "Named by Caller")
        }
    }

    @Test("Start requests mic permission when not determined")
    @MainActor
    func startRequestsMicPermission() async throws {
        let store = try DataStore(storage: .inMemory)
        let micAuth = FakeMicAuthorizer(status: .notDetermined, requestResult: true)
        let permissions = Permissions(
            mic: micAuth,
            systemAudioStore: InMemorySystemAudioPermissionStore()
        )
        let storageRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("RecordingTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: storageRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: storageRoot) }

        let controller = RecordingController(
            store: store,
            permissions: permissions,
            storageRoot: storageRoot,
            makeRecorder: { FakeRecorder() }
        )

        await controller.start()

        #expect(micAuth.backing.requestCalled == true)
        #expect(controller.state.isRecording == true)
    }

    @Test("Start denied mic permission produces error")
    @MainActor
    func startDeniedMicPermission() async throws {
        let fix = try makeFixture(micStatus: .denied, micRequestResult: false)
        defer { fix.cleanup() }

        await fix.controller.start()

        #expect(fix.controller.state.isRecording == false)
        #expect(fix.controller.lastError == .permissionDenied(.microphone))

        let summaries = try await fix.store.meetingSummaries(limit: 10)
        #expect(summaries.isEmpty)
    }

    @Test("Start while already recording produces error")
    @MainActor
    func startAlreadyRecording() async throws {
        let fix = try makeFixture()
        defer { fix.cleanup() }

        await fix.controller.start()
        #expect(fix.controller.state.isRecording == true)

        await fix.controller.start()
        #expect(fix.controller.lastError == .alreadyRecording)
    }

    @Test("Start engine failure surfaces error")
    @MainActor
    func startEngineFailure() async throws {
        let fix = try makeFixture(startError: CaptureError.micEngineFailed("test failure"))
        defer { fix.cleanup() }

        await fix.controller.start()

        #expect(fix.controller.state.isRecording == false)
        #expect(fix.controller.lastError != nil)
        if case let .engineFailed(msg) = fix.controller.lastError {
            #expect(msg.contains("test failure"))
        } else {
            Issue.record("Expected engineFailed error")
        }
    }

    @Test("Start engine failure cleans up meeting and directory")
    @MainActor
    func startEngineFailureCleansUp() async throws {
        let fix = try makeFixture(startError: CaptureError.micEngineFailed("boom"))
        defer { fix.cleanup() }

        await fix.controller.start()

        #expect(fix.controller.state.isRecording == false)

        // Deterministically await the retained cleanup task (no fixed sleep)
        await fix.controller.awaitPendingCleanup()

        // The meeting should be deleted from the store (no orphan)
        let summaries = try await fix.store.meetingSummaries(limit: 10)
        #expect(summaries.isEmpty)

        // The recording directory + marker should be removed
        let contents = try? FileManager.default.contentsOfDirectory(
            at: fix.storageRoot,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        // Only the storage root itself should remain (no meeting subdirectory)
        #expect((contents ?? []).isEmpty)
    }

    @Test("Start with notDetermined mic that denies produces error")
    @MainActor
    func startNotDeterminedMicDenied() async throws {
        let fix = try makeFixture(micStatus: .notDetermined, micRequestResult: false)
        defer { fix.cleanup() }

        await fix.controller.start()

        #expect(fix.controller.state.isRecording == false)
        #expect(fix.controller.lastError == .permissionDenied(.microphone))

        let summaries = try await fix.store.meetingSummaries(limit: 10)
        #expect(summaries.isEmpty)
    }

    @Test("Stop finalizes and returns meeting ID")
    @MainActor
    func stopFinalizesAndReturnsMeetingID() async throws {
        let fix = try makeFixture()
        defer { fix.cleanup() }

        await fix.controller.start()
        let meetingID = fix.controller.state.meetingID

        let returnedID = await fix.controller.stop()

        #expect(returnedID == meetingID)
        #expect(fix.controller.state.isRecording == false)
        #expect(fix.controller.state == .idle)
        #expect(fix.fakeRecorder.backing.stopCalled == true)

        // Marker file should be deleted
        let markerURL = try fix.storageRoot
            .appendingPathComponent(#require(meetingID).uuidString)
            .appendingPathComponent(RecordingController.markerFileName)
        #expect(!FileManager.default.fileExists(atPath: markerURL.path))
    }

    @Test("Stop when not recording returns nil")
    @MainActor
    func stopWhenNotRecording() async throws {
        let fix = try makeFixture()
        defer { fix.cleanup() }

        let result = await fix.controller.stop()
        #expect(result == nil)
    }

    @Test("Concurrent stops finalize once, return the ID once, and all wait for finalization")
    @MainActor
    func concurrentStopsReturnMeetingIDOnce() async throws {
        // Regression: stop() awaited the engine and store before resetting
        // state, so a second stop (double-clicked Stop, hotkey + button)
        // passed the isRecording guard and returned the same meeting ID.
        // AppCore then enqueued two transcriptions for one meeting.
        let fix = try makeFixture()
        defer { fix.cleanup() }

        await fix.controller.start()
        let meetingID = fix.controller.state.meetingID

        // Each caller records whether finalization had finished by the time
        // its own stop() returned. The quit handler relies on this: it awaits
        // stopRecording() before letting the app terminate, so a stop() that
        // returns early would let the app quit mid-save (lost notes/duration).
        let controller = fix.controller
        let first = Task { @MainActor in
            let id = await controller.stop()
            return (id, controller.state == .idle)
        }
        let second = Task { @MainActor in
            let id = await controller.stop()
            return (id, controller.state == .idle)
        }
        let results = await [first.value, second.value]

        let expectedID = try #require(meetingID)
        #expect(results.compactMap(\.0) == [expectedID])
        let allWaited = results.allSatisfy(\.1)
        #expect(allWaited, "every stop() must return only after finalization")
    }

    @Test("Concurrent stops stop the engine once and seed notes once")
    @MainActor
    func concurrentStopsFinalizeOnce() async throws {
        // Regression: both stops ran the full finalization, so the engine
        // was stopped twice and the in-recording notes section was appended
        // to the meeting's notes twice (NotesMarkdown.merged just appends).
        let fix = try makeFixture()
        defer { fix.cleanup() }

        await fix.controller.start()
        let meetingID = try #require(fix.controller.state.meetingID)
        fix.controller.addNote(text: "Only once")

        let controller = fix.controller
        let first = Task { @MainActor in await controller.stop() }
        let second = Task { @MainActor in await controller.stop() }
        _ = await (first.value, second.value)

        #expect(fix.fakeRecorder.backing.stopCallCount == 1)
        let detail = try await fix.store.meetingDetail(id: meetingID)
        let notes = try #require(detail?.notes)
        #expect(notes.components(separatedBy: "Only once").count == 2)
        #expect(notes.components(separatedBy: "### Notes During Meeting").count == 2)
    }

    @Test("A stop after a finished stop acts on the new recording")
    @MainActor
    func stopAfterFinishedStopStopsNewRecording() async throws {
        let fix = try makeFixture()
        defer { fix.cleanup() }

        await fix.controller.start()
        let firstID = try #require(await fix.controller.stop())

        await fix.controller.start()
        let secondID = try #require(fix.controller.state.meetingID)
        #expect(secondID != firstID)

        #expect(await fix.controller.stop() == secondID)
        #expect(fix.controller.state == .idle)
    }

    @Test("A rejected start while recording keeps the in-memory notes")
    @MainActor
    func rejectedStartKeepsNotes() async throws {
        let fix = try makeFixture()
        defer { fix.cleanup() }

        await fix.controller.start()
        fix.controller.addNote(text: "Keep me")

        await fix.controller.start()

        #expect(fix.controller.lastError == .alreadyRecording)
        #expect(fix.controller.notes.map(\.text) == ["Keep me"])
    }

    @Test("Stop clears state to idle")
    @MainActor
    func stopClearsState() async throws {
        let fix = try makeFixture()
        defer { fix.cleanup() }

        await fix.controller.start()
        _ = await fix.controller.stop()

        #expect(fix.controller.state == .idle)
        #expect(fix.controller.state.meetingID == nil)
    }

    @Test("Stop saves the recording duration despite the engine's final elapsed-0 snapshot")
    @MainActor
    func stopSavesDurationDespiteFinalSnapshot() async throws {
        // Regression: finalizeStop stopped the engine with the state pump
        // still running, so the engine's stop-time snapshot (elapsed 0, not
        // recording) reset state.elapsed first and the duration was skipped.
        let fix = try makeFixture(stateValues: [
            CaptureState(isRecording: true, elapsed: 42.5, micLevel: 0, systemLevel: 0, startTimestamp: 0)
        ])
        defer { fix.cleanup() }

        await fix.controller.start()
        try await pollUntil { fix.controller.state.elapsed == 42.5 }

        let meetingID = try #require(await fix.controller.stop())

        let detail = try await fix.store.meetingDetail(id: meetingID)
        #expect(detail?.recordingDuration == 42.5)
    }

    @Test("Auto-title is date-free")
    @MainActor
    func autoTitleFormat() {
        let title = RecordingController.autoTitle()
        #expect(title == "Untitled Meeting")
        // Date must NOT be embedded in the title -- it is shown
        // separately from MeetingDetailData.date metadata.
        #expect(!title.contains("\u{2014}")) // no em dash
    }
}

// MARK: - Notes tests

@Suite("RecordingController -- in-memory notes")
struct RecordingNotesTests {
    @Test("addNote stamps current elapsed and appends")
    @MainActor
    func addNoteStampsElapsed() async throws {
        let captureState = CaptureState(
            isRecording: true,
            elapsed: 42.5,
            micLevel: 0,
            systemLevel: 0,
            startTimestamp: 0
        )
        let fix = try makeFixture(stateValues: [captureState])
        defer { fix.cleanup() }

        await fix.controller.start()

        // Wait for the elapsed pump to deliver
        for _ in 0 ..< 200 {
            if fix.controller.state.elapsed == 42.5 { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        fix.controller.addNote(text: "Test note")

        #expect(fix.controller.notes.count == 1)
        #expect(fix.controller.notes[0].text == "Test note")
        #expect(fix.controller.notes[0].timestamp == 42.5)
    }

    @Test("addNote ignores empty and whitespace-only text")
    @MainActor
    func addNoteIgnoresBlank() async throws {
        let fix = try makeFixture()
        defer { fix.cleanup() }

        await fix.controller.start()

        fix.controller.addNote(text: "")
        fix.controller.addNote(text: "   ")
        fix.controller.addNote(text: "\n\t")

        #expect(fix.controller.notes.isEmpty)
    }

    @Test("addNote trims whitespace from text")
    @MainActor
    func addNoteTrimsWhitespace() async throws {
        let fix = try makeFixture()
        defer { fix.cleanup() }

        await fix.controller.start()
        fix.controller.addNote(text: "  hello world  ")

        #expect(fix.controller.notes.count == 1)
        #expect(fix.controller.notes[0].text == "hello world")
    }

    @Test("updateNote changes text but preserves timestamp")
    @MainActor
    func updateNoteChangesText() async throws {
        let fix = try makeFixture()
        defer { fix.cleanup() }

        await fix.controller.start()
        fix.controller.addNote(text: "Original")

        let noteID = fix.controller.notes[0].id
        let originalTimestamp = fix.controller.notes[0].timestamp

        fix.controller.updateNote(id: noteID, text: "Updated")

        #expect(fix.controller.notes[0].text == "Updated")
        #expect(fix.controller.notes[0].timestamp == originalTimestamp)
        #expect(fix.controller.notes[0].id == noteID)
    }

    @Test("updateNote with unknown ID is a no-op")
    @MainActor
    func updateNoteUnknownID() async throws {
        let fix = try makeFixture()
        defer { fix.cleanup() }

        await fix.controller.start()
        fix.controller.addNote(text: "Keep me")

        fix.controller.updateNote(id: UUID(), text: "Nope")

        #expect(fix.controller.notes.count == 1)
        #expect(fix.controller.notes[0].text == "Keep me")
    }

    @Test("removeNote removes by ID")
    @MainActor
    func removeNote() async throws {
        let fix = try makeFixture()
        defer { fix.cleanup() }

        await fix.controller.start()
        fix.controller.addNote(text: "Note 1")
        fix.controller.addNote(text: "Note 2")
        fix.controller.addNote(text: "Note 3")

        let removeID = fix.controller.notes[1].id
        fix.controller.removeNote(id: removeID)

        #expect(fix.controller.notes.count == 2)
        #expect(fix.controller.notes[0].text == "Note 1")
        #expect(fix.controller.notes[1].text == "Note 3")
    }

    @Test("removeNote with unknown ID is a no-op")
    @MainActor
    func removeNoteUnknownID() async throws {
        let fix = try makeFixture()
        defer { fix.cleanup() }

        await fix.controller.start()
        fix.controller.addNote(text: "Stay")

        fix.controller.removeNote(id: UUID())

        #expect(fix.controller.notes.count == 1)
    }

    @Test("start() clears notes from previous session")
    @MainActor
    func startClearsNotes() async throws {
        let fix = try makeFixture()
        defer { fix.cleanup() }

        await fix.controller.start()
        fix.controller.addNote(text: "Leftover note")
        #expect(fix.controller.notes.count == 1)

        _ = await fix.controller.stop()

        // Start a new session -- notes should be empty
        await fix.controller.start()
        #expect(fix.controller.notes.isEmpty)
    }

    @Test("stop() seeds notes into meeting's notes field")
    @MainActor
    func stopSeedsNotes() async throws {
        let fix = try makeFixture()
        defer { fix.cleanup() }

        await fix.controller.start()
        let meetingID = try #require(fix.controller.state.meetingID)

        fix.controller.addNote(text: "First note")
        fix.controller.addNote(text: "Second note")

        _ = await fix.controller.stop()

        // Verify the meeting's notes field contains the seeded markdown
        let detail = try await fix.store.meetingDetail(id: meetingID)
        let notes = try #require(detail?.notes)
        #expect(notes.contains("### Notes During Meeting"))
        #expect(notes.contains("First note"))
        #expect(notes.contains("Second note"))
        #expect(notes.contains("biscotti://meeting/\(meetingID.uuidString)"))

        // Verify oldest-first ordering in the seeded output
        let firstRange = try #require(notes.range(of: "First note"))
        let secondRange = try #require(notes.range(of: "Second note"))
        #expect(firstRange.lowerBound < secondRange.lowerBound)
    }

    @Test("stop() clears in-memory notes")
    @MainActor
    func stopClearsNotes() async throws {
        let fix = try makeFixture()
        defer { fix.cleanup() }

        await fix.controller.start()
        fix.controller.addNote(text: "Will be cleared")

        _ = await fix.controller.stop()

        #expect(fix.controller.notes.isEmpty)
    }

    @Test("stop() with no notes does not seed meeting notes")
    @MainActor
    func stopNoNotesSkipsSeeding() async throws {
        let fix = try makeFixture()
        defer { fix.cleanup() }

        await fix.controller.start()
        let meetingID = try #require(fix.controller.state.meetingID)

        _ = await fix.controller.stop()

        let detail = try await fix.store.meetingDetail(id: meetingID)
        #expect(detail?.notes == "")
    }

    @Test("stop() appends to existing notes")
    @MainActor
    func stopAppendsToExistingNotes() async throws {
        let fix = try makeFixture()
        defer { fix.cleanup() }

        await fix.controller.start()
        let meetingID = try #require(fix.controller.state.meetingID)

        // Pre-populate the meeting's notes field
        try await fix.store.setNotes("Existing content", for: meetingID)

        fix.controller.addNote(text: "New note")

        _ = await fix.controller.stop()

        let detail = try await fix.store.meetingDetail(id: meetingID)
        let notes = try #require(detail?.notes)
        #expect(notes.hasPrefix("Existing content"))
        #expect(notes.contains("### Notes During Meeting"))
        #expect(notes.contains("New note"))
    }

    @Test("notes maintain insertion order (oldest-first)")
    @MainActor
    func notesInsertionOrder() async throws {
        let fix = try makeFixture()
        defer { fix.cleanup() }

        await fix.controller.start()
        fix.controller.addNote(text: "Alpha")
        fix.controller.addNote(text: "Beta")
        fix.controller.addNote(text: "Gamma")

        #expect(fix.controller.notes.count == 3)
        #expect(fix.controller.notes[0].text == "Alpha")
        #expect(fix.controller.notes[1].text == "Beta")
        #expect(fix.controller.notes[2].text == "Gamma")
    }
}

// MARK: - State, inference, and recovery tests

@Suite("RecordingController -- state and recovery")
struct RecordingStateRecoveryTests {
    @Test("System audio denial inference sets warning but does NOT write permission state")
    @MainActor
    func systemAudioDenialInference() async throws {
        let fix = try makeFixture(probableDenied: true, denialCheckDelay: .milliseconds(50))
        defer { fix.cleanup() }

        await fix.controller.start()
        #expect(fix.controller.state.isRecording == true)

        // Poll until the denial check task completes and sets the warning.
        for _ in 0 ..< 200 {
            if fix.controller.systemAudioWarning == true { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(fix.controller.systemAudioWarning == true)
        // Stage 1: denial check is neutered — no durable permission state written.
        #expect(fix.permissions.systemAudio == .notRequested)
    }

    @Test("System audio authorized inference does NOT write permission state")
    @MainActor
    func systemAudioAuthorizedInference() async throws {
        let fix = try makeFixture(probableDenied: false, denialCheckDelay: .milliseconds(50))
        defer { fix.cleanup() }

        await fix.controller.start()

        // Give the denial check task time to complete.
        try await Task.sleep(for: .milliseconds(200))

        // Stage 1: denial check is neutered — permission state stays .notRequested.
        #expect(fix.controller.systemAudioWarning == false)
        #expect(fix.permissions.systemAudio == .notRequested)
    }

    @Test("Recover orphans reconciles stale markers")
    @MainActor
    func recoverOrphansReconciles() async throws {
        let fix = try makeFixture()
        defer { fix.cleanup() }

        // Simulate a crashed recording
        let meetingID = try await fix.store.createMeeting(title: "Crashed Recording")
        let meetingDir = fix.storageRoot.appendingPathComponent(meetingID.uuidString)
        try FileManager.default.createDirectory(at: meetingDir, withIntermediateDirectories: true)

        let markerURL = meetingDir.appendingPathComponent(RecordingController.markerFileName)
        FileManager.default.createFile(atPath: markerURL.path, contents: nil)

        // Write fake audio files
        let micPath = meetingDir.appendingPathComponent("mic.aac")
        let sysPath = meetingDir.appendingPathComponent("system.aac")
        try Data(repeating: 0xFF, count: 128).write(to: micPath)
        try Data(repeating: 0xAA, count: 256).write(to: sysPath)

        let micRef = AudioFileRef(role: .mic, path: micPath.path, byteSize: 0, isPresent: false)
        let sysRef = AudioFileRef(role: .system, path: sysPath.path, byteSize: 0, isPresent: false)
        try await fix.store.attachAudio([micRef, sysRef], to: meetingID)

        await fix.controller.recoverOrphans()

        #expect(!FileManager.default.fileExists(atPath: markerURL.path))

        try await fix.store.read { store in
            let audioRefs = try store.fetchAllAudioRefs()
            let micRefAfter = audioRefs.first(where: { $0.role == .mic })
            let sysRefAfter = audioRefs.first(where: { $0.role == .system })
            #expect(micRefAfter?.isPresent == true)
            #expect(micRefAfter?.byteSize == 128)
            #expect(sysRefAfter?.isPresent == true)
            #expect(sysRefAfter?.byteSize == 256)
        }
    }

    @Test("Recover orphans is no-op when no markers exist")
    @MainActor
    func recoverOrphansNoMarkers() async throws {
        let fix = try makeFixture()
        defer { fix.cleanup() }

        let meetingDir = fix.storageRoot.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: meetingDir, withIntermediateDirectories: true)

        await fix.controller.recoverOrphans()
    }

    @Test("Storage paths match expected structure")
    @MainActor
    func storagePaths() async throws {
        let fix = try makeFixture()
        defer { fix.cleanup() }

        await fix.controller.start()
        let meetingID = try #require(fix.controller.state.meetingID)

        let expectedMic = fix.storageRoot
            .appendingPathComponent(meetingID.uuidString)
            .appendingPathComponent("mic.aac")
        let expectedSys = fix.storageRoot
            .appendingPathComponent(meetingID.uuidString)
            .appendingPathComponent("system.aac")

        try await fix.store.read { store in
            let audioRefs = try store.fetchAllAudioRefs()
            let micRef = audioRefs.first(where: { $0.role == .mic })
            let sysRef = audioRefs.first(where: { $0.role == .system })
            let micPath = try #require(micRef?.path)
            let sysPath = try #require(sysRef?.path)
            #expect(micPath == expectedMic.path)
            #expect(sysPath == expectedSys.path)
        }
    }

    @Test("Elapsed time pumps from engine state stream")
    @MainActor
    func elapsedTimePumping() async throws {
        let captureState = CaptureState(
            isRecording: true,
            elapsed: 42.5,
            micLevel: 0,
            systemLevel: 0,
            startTimestamp: 0
        )
        let fix = try makeFixture(stateValues: [captureState])
        defer { fix.cleanup() }

        await fix.controller.start()

        // Poll until the state-stream consumer pumps the elapsed value.
        for _ in 0 ..< 200 {
            if fix.controller.state.elapsed == 42.5 { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(fix.controller.state.elapsed == 42.5)
    }

    @Test("Pipeline state and warnings pump from engine state stream; stop resets them")
    @MainActor
    func pumpCopiesPipelineStateAndWarnings() async throws {
        let warnings: CaptureWarnings = [.noMicAudio, .silentSystemAudio]
        let fix = try makeFixture(stateValues: [
            .recording(state: .reconnecting, warnings: warnings)
        ])
        defer { fix.cleanup() }

        await fix.controller.start()
        try await pollUntil { fix.controller.state.warnings == warnings }

        #expect(fix.controller.state.pipelineState == .reconnecting)
        #expect(fix.controller.state.warnings == warnings)

        await fix.controller.stop()

        #expect(fix.controller.state.pipelineState == .recording)
        #expect(fix.controller.state.warnings.isEmpty)
    }

    @Test("Marker file exists during recording")
    @MainActor
    func markerFileDuringRecording() async throws {
        let fix = try makeFixture()
        defer { fix.cleanup() }

        await fix.controller.start()
        let meetingID = try #require(fix.controller.state.meetingID)

        let markerURL = fix.storageRoot
            .appendingPathComponent(meetingID.uuidString)
            .appendingPathComponent(RecordingController.markerFileName)
        #expect(FileManager.default.fileExists(atPath: markerURL.path))
    }
}
