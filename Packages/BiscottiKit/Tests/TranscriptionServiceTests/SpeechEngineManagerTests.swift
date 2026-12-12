import BiscottiTestSupport
import Foundation
import Testing
import Transcription
import TranscriptionService
@testable import DataStore

// MARK: - Helper

@MainActor
private struct ManagerFixture {
    let manager: SpeechEngineManager
    let engine: FakeTranscriber
    let apple: FakeAppleSpeech
    let store: DataStore
}

@MainActor
private func makeManager(
    appleAvailability: AppleSpeechAvailability = .available,
    locales: [String] = ["en_US", "en_GB", "fr_FR"],
    equivalent: String? = "en_US",
    installed: Set<String> = ["en_US"],
    whisperPresent: Bool = false,
    speakerIDPresent: Bool = false,
    coherePresent: Bool = false,
    parakeetPresent: Bool = false,
    diskBytes: Int64? = 100_000_000_000,
    ramGB: Int = 16,
    isJobInFlight: @escaping @MainActor () -> Bool = { false }
) throws -> ManagerFixture {
    let store = try DataStore(storage: .inMemory)
    let engine = FakeTranscriber()
    engine.backing.componentPresent[.whisper] = whisperPresent
    engine.backing.componentPresent[.speakerID] = speakerIDPresent
    engine.backing.componentPresent[.cohere] = coherePresent
    engine.backing.componentPresent[.parakeet] = parakeetPresent
    let apple = FakeAppleSpeech(
        availability: appleAvailability,
        locales: locales,
        equivalent: equivalent,
        installed: installed
    )
    let manager = SpeechEngineManager(
        store: store,
        transcriber: engine,
        apple: apple,
        diskProbe: { diskBytes },
        isJobInFlight: isJobInFlight,
        ramGB: ramGB
    )
    return ManagerFixture(manager: manager, engine: engine, apple: apple, store: store)
}

// MARK: - Refresh

@Suite("SpeechEngineManager -- refresh")
@MainActor
struct SpeechEngineManagerRefreshTests {
    @Test("refresh populates all state from available Apple + Whisper present")
    func refreshPopulatesAllState() async throws {
        let fix = try makeManager(
            whisperPresent: true,
            speakerIDPresent: true
        )

        await fix.manager.refresh()

        if case .available = fix.manager.appleAvailability {} else {
            Issue.record("Expected .available, got \(fix.manager.appleAvailability)")
        }
        #expect(fix.manager.appleLocale == "en_US")
        #expect(fix.manager.apple == .downloaded)
        #expect(fix.manager.whisper == .downloaded)
        #expect(fix.manager.speakerID == .downloaded)
        // RAM = 16 -> recommended is Cohere
        #expect(fix.manager.recommended == .cohere)
        // No explicit selection -> follows recommended
        #expect(fix.manager.selection == nil)
        #expect(fix.manager.target == .cohere)
        #expect(!fix.manager.appleLocales.isEmpty)
    }

    @Test("refresh with requiresOSUpdate clears Apple state")
    func refreshRequiresOSUpdate() async throws {
        let fix = try makeManager(
            appleAvailability: .requiresOSUpdate(currentMajor: 15),
            locales: []
        )

        await fix.manager.refresh()

        #expect(fix.manager.appleLocales.isEmpty)
        #expect(fix.manager.recommended == .cohere)
        #expect(fix.manager.target == .cohere)
        #expect(fix.manager.apple == .notDownloaded)
    }

    @Test("refresh keeps in-flight download states untouched")
    func refreshKeepsInFlightDownloads() async throws {
        let fix = try makeManager(whisperPresent: true)

        fix.manager.whisper = .downloading(fraction: 0.5)
        await fix.manager.refresh()

        #expect(fix.manager.whisper == .downloading(fraction: 0.5))
    }

    @Test("refresh reads stored locale when valid")
    func refreshReadsStoredLocale() async throws {
        let fix = try makeManager(
            locales: ["en_US", "en_GB", "fr_FR"],
            installed: ["en_GB"]
        )

        try await fix.store.updateSettings { $0.appleSpeechLocale = "en_GB" }
        await fix.manager.refresh()

        #expect(fix.manager.appleLocale == "en_GB")
        #expect(fix.manager.apple == .downloaded)
    }

    @Test("new user with no selection targets recommended engine")
    func newUserTargetsRecommended() async throws {
        let fix = try makeManager(installed: ["en_US"])

        await fix.manager.refresh()

        #expect(fix.manager.isReady(.apple))
        #expect(fix.manager.selection == nil)
        #expect(fix.manager.target == .cohere)
        #expect(fix.manager.summaryLabel == "Cohere Nano")
        #expect(fix.manager.jobConfig().engine == .cohere)
    }

    @Test("persistTargetIfUnset persists recommended engine for a new user")
    func persistTargetIfUnsetWritesRecommended() async throws {
        let fix = try makeManager()

        await fix.manager.refresh()
        await fix.manager.persistTargetIfUnset()

        #expect(fix.manager.selection == .cohere)
        let settings = try await fix.store.settings()
        #expect(settings.sttEngineSelection == "cohere")
    }

    @Test("persistTargetIfUnset does NOT set sttEngineChosenInGeneration")
    func persistTargetIfUnsetDoesNotSetChosenFlag() async throws {
        let fix = try makeManager()

        await fix.manager.refresh()
        await fix.manager.persistTargetIfUnset()

        #expect(fix.manager.sttEngineChosenInGeneration == 0)
        let settings = try await fix.store.settings()
        #expect(settings.sttEngineChosenInGeneration == 0)
    }

    @Test("refresh leaves an onboarded user's empty selection unset")
    func refreshDoesNotPinOnboardedUser() async throws {
        let fix = try makeManager(whisperPresent: true)

        try await fix.store.updateSettings { $0.onboardingComplete = true }
        await fix.manager.refresh()

        #expect(fix.manager.selection == nil)
        #expect(fix.manager.target == .cohere)
        let settings = try await fix.store.settings()
        #expect(settings.sttEngineSelection == "")
    }

    @Test("refresh reads sttEngineChosenInGeneration from store")
    func refreshReadsChosenInGeneration() async throws {
        let fix = try makeManager()

        try await fix.store.updateSettings { $0.sttEngineChosenInGeneration = 1 }
        await fix.manager.refresh()

        #expect(fix.manager.sttEngineChosenInGeneration == 1)
    }

    @Test("refresh populates Cohere and Parakeet download states")
    func refreshPopulatesFluidStates() async throws {
        let fix = try makeManager(
            coherePresent: true,
            parakeetPresent: true
        )

        await fix.manager.refresh()

        #expect(fix.manager.cohere == .downloaded)
        #expect(fix.manager.parakeet == .downloaded)
    }

    @Test("refresh keeps in-flight Cohere download untouched")
    func refreshKeepsFluidInFlight() async throws {
        let fix = try makeManager(coherePresent: true)

        fix.manager.cohere = .downloading(fraction: 0.3)
        await fix.manager.refresh()

        #expect(fix.manager.cohere == .downloading(fraction: 0.3))
    }
}

// MARK: - Selection

@Suite("SpeechEngineManager -- selection")
@MainActor
struct SpeechEngineManagerSelectionTests {
    @Test("choose requires isReady")
    func chooseRequiresReady() async throws {
        let fix = try makeManager()

        await fix.manager.refresh()
        // Whisper not downloaded, choose should be refused
        await fix.manager.choose(.whisper)

        #expect(fix.manager.selection != .whisper)
    }

    @Test("choose sets selection when ready and persists")
    func chooseSetsSelectionWhenReady() async throws {
        let fix = try makeManager()

        await fix.manager.refresh()
        // Apple is downloaded after refresh (en_US in installed set)
        #expect(fix.manager.isReady(.apple))
        await fix.manager.choose(.apple)

        #expect(fix.manager.selection == .apple)
        let settings = try await fix.store.settings()
        #expect(settings.sttEngineSelection == "apple")
    }

    @Test("choose sets sttEngineChosenInGeneration to current generation")
    func chooseSetsChosenInGeneration() async throws {
        let fix = try makeManager()

        await fix.manager.refresh()
        await fix.manager.choose(.apple)

        #expect(fix.manager.sttEngineChosenInGeneration == SpeechEnginePolicy.currentModelGeneration)
        let settings = try await fix.store.settings()
        #expect(settings.sttEngineChosenInGeneration == SpeechEnginePolicy.currentModelGeneration)
    }

    @Test("target falls back from unavailable apple to recommended")
    func targetFallsBackFromUnavailableApple() async throws {
        let fix = try makeManager(
            appleAvailability: .requiresOSUpdate(currentMajor: 15),
            locales: [],
            whisperPresent: true
        )

        // Pre-set selection to apple in store
        try await fix.store.updateSettings { $0.sttEngineSelection = "apple" }
        await fix.manager.refresh()

        #expect(fix.manager.selection == .apple)
        // Target falls back because Apple is unavailable -> recommended (cohere)
        #expect(fix.manager.target == .cohere)
    }

    @Test("choose Cohere sets selection when ready")
    func chooseCohereWhenReady() async throws {
        let fix = try makeManager(coherePresent: true)

        await fix.manager.refresh()
        #expect(fix.manager.isReady(.cohere))
        await fix.manager.choose(.cohere)

        #expect(fix.manager.selection == .cohere)
        #expect(fix.manager.target == .cohere)
    }

    @Test("choose Parakeet sets selection when ready")
    func chooseParakeetWhenReady() async throws {
        let fix = try makeManager(parakeetPresent: true)

        await fix.manager.refresh()
        #expect(fix.manager.isReady(.parakeet))
        await fix.manager.choose(.parakeet)

        #expect(fix.manager.selection == .parakeet)
        #expect(fix.manager.target == .parakeet)
    }
}

// MARK: - Download

@Suite("SpeechEngineManager -- download")
@MainActor
struct SpeechEngineManagerDownloadTests {
    @Test("download whisper succeeds and sets selection")
    func downloadWhisperSucceeds() async throws {
        let fix = try makeManager()

        await fix.manager.refresh()
        await fix.manager.download(.whisper)

        #expect(fix.manager.whisper == .downloaded)
        #expect(fix.manager.selection == .whisper)
        #expect(fix.engine.backing.ensureModelsCalled == true)
        #expect(fix.engine.backing.shutdownCalled == true)

        let settings = try await fix.store.settings()
        #expect(settings.sttEngineSelection == "whisper")
    }

    @Test("download sets sttEngineChosenInGeneration to current generation")
    func downloadSetsChosenInGeneration() async throws {
        let fix = try makeManager()

        await fix.manager.refresh()
        await fix.manager.download(.whisper)

        #expect(fix.manager.sttEngineChosenInGeneration == SpeechEnginePolicy.currentModelGeneration)
        let settings = try await fix.store.settings()
        #expect(settings.sttEngineChosenInGeneration == SpeechEnginePolicy.currentModelGeneration)
    }

    @Test("download blocked when already in flight")
    func downloadBlockedWhenInFlight() async throws {
        let fix = try makeManager(
            installed: [] // Not installed so download would be needed
        )

        await fix.manager.refresh()
        // Simulate an in-flight whisper download
        fix.manager.whisper = .downloading(fraction: nil)
        #expect(fix.manager.isAnyDownloadInFlight == true)

        // Try to download apple while whisper is in flight
        await fix.manager.download(.apple)

        // Apple install should not have been called
        #expect(fix.apple.installCallCount == 0)
    }

    @Test("a Speaker ID download started while a Whisper download saves its selection is refused")
    func speakerIDRefusedWhileWhisperSavesSelection() async throws {
        let fix = try makeManager()
        await fix.manager.refresh()

        // Both tasks queue on the main actor in this order. The Whisper
        // download runs first and suspends saving its selection (a hop to the
        // DataStore actor); the Speaker ID download runs in that gap, before
        // the Whisper download resumes.
        let whisperDownload = Task { await fix.manager.download(.whisper) }
        let speakerIDDownload = Task { await fix.manager.downloadSpeakerID() }
        await whisperDownload.value
        await speakerIDDownload.value

        #expect(fix.engine.backing.ensureModelsCallCount == 1)
        #expect(fix.engine.backing.lastComponents == [.whisper])
        #expect(fix.engine.backing.shutdownCallCount == 1)
        #expect(fix.manager.whisper == .downloaded)
        #expect(fix.manager.speakerID == .notDownloaded)
    }

    @Test("a download started while refresh checks the disk keeps its in-flight state, so a second download is refused")
    func refreshKeepsDownloadStartedDuringCheck() async throws {
        let fix = try makeManager()
        await fix.manager.refresh()
        let presentGate = FakeCallGate()
        let downloadGate = FakeCallGate()
        defer {
            presentGate.release()
            downloadGate.release()
        }

        // Refresh pauses in its Whisper check, which reads "not downloaded".
        fix.engine.backing.modelsPresentGate = presentGate
        let refresh = Task { await fix.manager.refresh() }
        try await pollUntil { presentGate.isEntered }
        try #require(presentGate.isEntered)

        // A Whisper download starts meanwhile and pauses in the engine.
        fix.engine.backing.ensureModelsGate = downloadGate
        let whisperDownload = Task { await fix.manager.download(.whisper) }
        try await pollUntil { downloadGate.isEntered }
        try #require(downloadGate.isEntered)

        presentGate.release()
        await refresh.value
        #expect(fix.manager.whisper == .downloading(fraction: nil))

        await fix.manager.downloadSpeakerID()
        #expect(fix.engine.backing.ensureModelsCallCount == 1)
        #expect(fix.manager.speakerID == .notDownloaded)

        downloadGate.release()
        await whisperDownload.value
        #expect(fix.manager.whisper == .downloaded)
    }

    @Test("a download that finishes while refresh checks the disk keeps its downloaded state")
    func refreshKeepsDownloadFinishedDuringCheck() async throws {
        let fix = try makeManager()
        await fix.manager.refresh()
        let presentGate = FakeCallGate()
        defer { presentGate.release() }

        // Refresh pauses in its Whisper check, which reads "not downloaded".
        fix.engine.backing.modelsPresentGate = presentGate
        let refresh = Task { await fix.manager.refresh() }
        try await pollUntil { presentGate.isEntered }
        try #require(presentGate.isEntered)

        // A Whisper download runs to completion meanwhile.
        await fix.manager.download(.whisper)
        #expect(fix.manager.whisper == .downloaded)

        presentGate.release()
        await refresh.value
        #expect(fix.manager.whisper == .downloaded)
    }

    @Test("download blocked when not enough disk space")
    func downloadBlockedWhenLowDisk() async throws {
        let fix = try makeManager(
            diskBytes: 500 * 1_048_576 // 500 MB, less than 750 MB minimum
        )

        await fix.manager.refresh()
        #expect(fix.manager.hasEnoughDisk(for: .whisper) == false)
        await fix.manager.download(.whisper)

        #expect(fix.manager.whisper == .notDownloaded)
    }

    @Test("download failure sets failed state")
    func downloadFailureSetsFailedState() async throws {
        let fix = try makeManager()

        await fix.manager.refresh()
        fix.engine.backing.ensureModelsError = NSError(
            domain: "test", code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Network timeout"]
        )
        await fix.manager.download(.whisper)

        if case let .failed(message) = fix.manager.whisper {
            #expect(message == "Network timeout")
        } else {
            Issue.record("Expected .failed, got \(fix.manager.whisper)")
        }
    }

    @Test("download apple calls installAssets on provider")
    func downloadAppleCallsInstallAssets() async throws {
        let fix = try makeManager(
            installed: [] // Not yet installed
        )

        await fix.manager.refresh()
        await fix.manager.download(.apple)

        #expect(fix.apple.installCallCount == 1)
        #expect(fix.manager.apple == .downloaded)
        #expect(fix.manager.selection == .apple)
    }

    @Test("download Cohere succeeds")
    func downloadCohereSucceeds() async throws {
        let fix = try makeManager()

        await fix.manager.refresh()
        await fix.manager.download(.cohere)

        #expect(fix.manager.cohere == .downloaded)
        #expect(fix.manager.selection == .cohere)
        #expect(fix.engine.backing.shutdownCalled == true)
    }

    @Test("download Cohere blocked when not enough disk")
    func downloadCohereBlockedLowDisk() async throws {
        let fix = try makeManager(diskBytes: 100 * 1_048_576)

        await fix.manager.refresh()
        #expect(fix.manager.hasEnoughDisk(for: .cohere) == false)
        await fix.manager.download(.cohere)

        #expect(fix.manager.cohere == .notDownloaded)
    }

    @Test("download Parakeet succeeds")
    func downloadParakeetSucceeds() async throws {
        let fix = try makeManager()

        await fix.manager.refresh()
        await fix.manager.download(.parakeet)

        #expect(fix.manager.parakeet == .downloaded)
        #expect(fix.manager.selection == .parakeet)
    }

    @Test("download Fluid engine sets preparing on status match")
    func downloadFluidPreparing() async throws {
        let fix = try makeManager()
        fix.engine.backing.statusMessages = ["Preparing speech-to-text model"]

        await fix.manager.refresh()
        await fix.manager.download(.cohere)

        // After download completes, state is downloaded (preparing was transient)
        #expect(fix.manager.cohere == .downloaded)
    }

    @Test("download Cohere observes mid-flight determinate progress")
    func downloadCohereWithProgress() async throws {
        let fix = try makeManager()
        fix.engine.backing.progressFractions = [0.25, 0.5, 0.75]
        fix.engine.backing.ensureModelsShouldBlock = true

        await fix.manager.refresh()

        // Start download concurrently so we can observe mid-flight state.
        let task = Task { @MainActor in
            await fix.manager.download(.cohere)
        }

        // Wait for the fake to block (it has emitted all fractions and
        // is waiting for the resume signal).
        while fix.engine.backing.ensureModelsResume == nil {
            try await Task.sleep(for: .milliseconds(5))
        }

        // Let MainActor drain the fire-and-forget progress-update tasks.
        try await Task.sleep(for: .milliseconds(50))

        // Mid-flight: state should reflect the last emitted fraction.
        if case let .downloading(fraction) = fix.manager.cohere {
            #expect(fraction == 0.75, "Expected last emitted fraction 0.75, got \(String(describing: fraction))")
        } else {
            Issue.record("Expected .downloading, got \(fix.manager.cohere)")
        }

        // Unblock and await completion.
        fix.engine.backing.ensureModelsResume?()
        await task.value
        #expect(fix.manager.cohere == .downloaded)
    }

    @Test("download Parakeet observes mid-flight determinate progress")
    func downloadParakeetWithProgress() async throws {
        let fix = try makeManager()
        fix.engine.backing.progressFractions = [0.1, 0.5]
        fix.engine.backing.ensureModelsShouldBlock = true

        await fix.manager.refresh()

        let task = Task { @MainActor in
            await fix.manager.download(.parakeet)
        }

        while fix.engine.backing.ensureModelsResume == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        try await Task.sleep(for: .milliseconds(50))

        if case let .downloading(fraction) = fix.manager.parakeet {
            #expect(fraction == 0.5, "Expected last emitted fraction 0.5, got \(String(describing: fraction))")
        } else {
            Issue.record("Expected .downloading, got \(fix.manager.parakeet)")
        }

        fix.engine.backing.ensureModelsResume?()
        await task.value
        #expect(fix.manager.parakeet == .downloaded)
    }

    @Test("download Whisper does not use progress (stays indeterminate)")
    func downloadWhisperNoProgress() async throws {
        let fix = try makeManager()
        fix.engine.backing.ensureModelsShouldBlock = true

        await fix.manager.refresh()

        let task = Task { @MainActor in
            await fix.manager.download(.whisper)
        }

        while fix.engine.backing.ensureModelsResume == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        try await Task.sleep(for: .milliseconds(50))

        // Whisper download: no progress fractions emitted → stays indeterminate.
        if case let .downloading(fraction) = fix.manager.whisper {
            #expect(fraction == nil, "Expected nil fraction for Whisper, got \(String(describing: fraction))")
        } else {
            Issue.record("Expected .downloading, got \(fix.manager.whisper)")
        }

        fix.engine.backing.ensureModelsResume?()
        await task.value
        #expect(fix.manager.whisper == .downloaded)
    }
}

// MARK: - Delete

@Suite("SpeechEngineManager -- delete")
@MainActor
struct SpeechEngineManagerDeleteTests {
    @Test("delete whisper sets notDownloaded")
    func deleteWhisperWorks() async throws {
        let fix = try makeManager(whisperPresent: true)

        await fix.manager.refresh()
        #expect(fix.manager.whisper == .downloaded)

        await fix.manager.delete(.whisper)
        #expect(fix.manager.whisper == .notDownloaded)
    }

    @Test("delete blocked while job in flight")
    func deleteBlockedWhileJobInFlight() async throws {
        var jobInFlight = true
        let fix = try makeManager(
            whisperPresent: true,
            isJobInFlight: { jobInFlight }
        )

        await fix.manager.refresh()
        #expect(fix.manager.whisper == .downloaded)

        await fix.manager.delete(.whisper)
        #expect(fix.manager.whisper == .downloaded)

        // Now allow delete
        jobInFlight = false
        await fix.manager.delete(.whisper)
        #expect(fix.manager.whisper == .notDownloaded)
    }

    @Test("after deleting whisper, selection falls back")
    func deleteWhisperFallsBack() async throws {
        let fix = try makeManager(
            whisperPresent: true,
            coherePresent: true
        )

        await fix.manager.refresh()
        // Select whisper explicitly
        await fix.manager.choose(.whisper)
        #expect(fix.manager.selection == .whisper)

        await fix.manager.delete(.whisper)

        #expect(fix.manager.whisper == .notDownloaded)
        // Should fall back to recommended (cohere) since it's ready
        #expect(fix.manager.selection == .cohere)
    }

    @Test("delete Cohere sets notDownloaded")
    func deleteCohereWorks() async throws {
        let fix = try makeManager(coherePresent: true)

        await fix.manager.refresh()
        #expect(fix.manager.cohere == .downloaded)

        await fix.manager.delete(.cohere)
        #expect(fix.manager.cohere == .notDownloaded)
    }

    @Test("delete Parakeet sets notDownloaded")
    func deleteParakeetWorks() async throws {
        let fix = try makeManager(parakeetPresent: true)

        await fix.manager.refresh()
        #expect(fix.manager.parakeet == .downloaded)

        await fix.manager.delete(.parakeet)
        #expect(fix.manager.parakeet == .notDownloaded)
    }

    @Test("delete Apple is refused")
    func deleteAppleRefused() async throws {
        let fix = try makeManager()

        await fix.manager.refresh()
        #expect(fix.manager.apple == .downloaded)

        await fix.manager.delete(.apple)
        #expect(fix.manager.apple == .downloaded)
    }

    @Test("delete Cohere falls back to recommended")
    func deleteCohereWithFallback() async throws {
        let fix = try makeManager(
            coherePresent: true,
            parakeetPresent: true
        )

        await fix.manager.refresh()
        await fix.manager.choose(.cohere)
        #expect(fix.manager.target == .cohere)

        await fix.manager.delete(.cohere)

        // Recommended is cohere (16 GB) but cohere is deleted; falls back to
        // first ready in sheet order that isn't cohere -> parakeet
        #expect(fix.manager.selection == .parakeet)
    }
}

// MARK: - Locale

@Suite("SpeechEngineManager -- locale")
@MainActor
struct SpeechEngineManagerLocaleTests {
    @Test("setAppleLocale persists and re-checks assets")
    func setAppleLocalePersistsAndReChecks() async throws {
        let fix = try makeManager(
            installed: ["en_US"] // en_GB is NOT installed
        )

        await fix.manager.refresh()
        #expect(fix.manager.appleLocale == "en_US")
        #expect(fix.manager.apple == .downloaded)

        await fix.manager.setAppleLocale("en_GB")

        #expect(fix.manager.appleLocale == "en_GB")
        #expect(fix.manager.apple == .notDownloaded) // en_GB not installed
        let settings = try await fix.store.settings()
        #expect(settings.appleSpeechLocale == "en_GB")
    }

    @Test("setAppleLocale rejects unknown locale")
    func rejectsUnknownLocale() async throws {
        let fix = try makeManager()

        await fix.manager.refresh()
        let originalLocale = fix.manager.appleLocale

        await fix.manager.setAppleLocale("xx_ZZ")

        #expect(fix.manager.appleLocale == originalLocale)
    }
}

// MARK: - Derived

@Suite("SpeechEngineManager -- derived")
@MainActor
struct SpeechEngineManagerDerivedTests {
    @Test("effectiveCustomVocabulary true only when target is vocabulary-capable AND preference on")
    func effectiveCustomVocabulary() async throws {
        let fix = try makeManager(whisperPresent: true)

        await fix.manager.refresh()
        await fix.manager.choose(.whisper)

        // Whisper target + preference on -> true
        #expect(fix.manager.effectiveCustomVocabulary(storedPreference: true) == true)
        // Whisper target + preference off -> false
        #expect(fix.manager.effectiveCustomVocabulary(storedPreference: false) == false)

        // Switch to Apple target
        await fix.manager.choose(.apple)
        // Apple target + preference on -> false (Apple not vocab capable)
        #expect(fix.manager.effectiveCustomVocabulary(storedPreference: true) == false)
    }

    @Test("effectiveCustomVocabulary true for Parakeet target")
    func effectiveVocabTrueForParakeet() async throws {
        let fix = try makeManager(parakeetPresent: true)

        await fix.manager.refresh()
        await fix.manager.choose(.parakeet)

        #expect(fix.manager.effectiveCustomVocabulary(storedPreference: true) == true)
        #expect(fix.manager.effectiveCustomVocabulary(storedPreference: false) == false)
    }

    @Test("effectiveCustomVocabulary false for Cohere target")
    func effectiveVocabFalseForCohere() async throws {
        let fix = try makeManager(coherePresent: true)

        await fix.manager.refresh()
        await fix.manager.choose(.cohere)

        #expect(fix.manager.effectiveCustomVocabulary(storedPreference: true) == false)
    }

    @Test("jobConfig returns correct config per engine")
    func jobConfigPerEngine() async throws {
        let fix = try makeManager(
            whisperPresent: true,
            coherePresent: true,
            parakeetPresent: true
        )

        await fix.manager.refresh()

        // Cohere target (default for 16 GB)
        await fix.manager.choose(.cohere)
        #expect(fix.manager.jobConfig().engine == .cohere)

        // Whisper
        await fix.manager.choose(.whisper)
        #expect(fix.manager.jobConfig().engine == .whisper)

        // Apple
        await fix.manager.choose(.apple)
        #expect(fix.manager.jobConfig().engine == .apple)

        // Parakeet
        await fix.manager.choose(.parakeet)
        #expect(fix.manager.jobConfig().engine == .parakeet)
    }

    @Test("jobComponents returns required set per engine")
    func jobComponentsPerEngine() async throws {
        let fix = try makeManager(
            whisperPresent: true,
            coherePresent: true
        )

        await fix.manager.refresh()

        // Cohere target
        await fix.manager.choose(.cohere)
        #expect(fix.manager.jobComponents() == .required(for: .cohere))

        // Whisper target
        await fix.manager.choose(.whisper)
        #expect(fix.manager.jobComponents() == .required(for: .whisper))

        // Apple target
        await fix.manager.choose(.apple)
        #expect(fix.manager.jobComponents() == [.speakerID])
    }

    @Test("isReady checks both availability and download state")
    func isReadyChecks() async throws {
        let fix = try makeManager(
            installed: ["en_US"],
            whisperPresent: false,
            coherePresent: true
        )

        await fix.manager.refresh()

        // Apple: available + downloaded -> ready
        #expect(fix.manager.isReady(.apple) == true)
        // Whisper: not downloaded -> not ready
        #expect(fix.manager.isReady(.whisper) == false)
        // Cohere: downloaded -> ready
        #expect(fix.manager.isReady(.cohere) == true)
        // Parakeet: not downloaded -> not ready
        #expect(fix.manager.isReady(.parakeet) == false)
    }

    @Test("isAnyDownloadInFlight detects downloading state")
    func isAnyDownloadInFlight() async throws {
        let fix = try makeManager()

        await fix.manager.refresh()
        #expect(fix.manager.isAnyDownloadInFlight == false)

        fix.manager.speakerID = .downloading(fraction: 0.3)
        #expect(fix.manager.isAnyDownloadInFlight == true)
    }

    @Test("isAnyDownloadInFlight detects preparing state")
    func isAnyDownloadInFlightPreparing() async throws {
        let fix = try makeManager()

        await fix.manager.refresh()
        fix.manager.cohere = .preparing
        #expect(fix.manager.isAnyDownloadInFlight == true)
    }

    @Test("isVocabularyCapable returns true for Whisper and Parakeet")
    func vocabularyCapability() throws {
        let fix = try makeManager()

        #expect(fix.manager.isVocabularyCapable(.whisper) == true)
        #expect(fix.manager.isVocabularyCapable(.apple) == false)
        #expect(fix.manager.isVocabularyCapable(.cohere) == false)
        #expect(fix.manager.isVocabularyCapable(.parakeet) == true)
    }

    @Test("vocabularyEngine returns Parakeet when recommended is not vocab-capable")
    func vocabularyEngineIsParakeet() throws {
        let fix = try makeManager()

        // Recommended is Cohere (16 GB), not vocab-capable; Parakeet is
        // vocab-capable and always runnable on Apple Silicon -> Parakeet
        #expect(fix.manager.vocabularyEngine == .parakeet)
    }

    @Test("summaryLabel for each engine")
    func summaryLabels() async throws {
        let fix = try makeManager(
            whisperPresent: true,
            coherePresent: true,
            parakeetPresent: true
        )

        await fix.manager.refresh()

        // Default target is cohere (16 GB recommended)
        #expect(fix.manager.summaryLabel == "Cohere Nano")

        await fix.manager.choose(.whisper)
        #expect(fix.manager.summaryLabel == "Whisper")

        await fix.manager.choose(.parakeet)
        #expect(fix.manager.summaryLabel == "Parakeet")

        await fix.manager.choose(.apple)
        #expect(fix.manager.summaryLabel.contains("Apple Speech"))
    }

    @Test("hasEnoughDisk per engine")
    func hasEnoughDiskPerEngine() async throws {
        let fix = try makeManager(diskBytes: 500 * 1_048_576) // 500 MB

        await fix.manager.refresh()

        // Apple is always true
        #expect(fix.manager.hasEnoughDisk(for: .apple) == true)
        // Whisper needs 750 MB -> not enough
        #expect(fix.manager.hasEnoughDisk(for: .whisper) == false)
        // Cohere needs ~600 MB -> not enough
        #expect(fix.manager.hasEnoughDisk(for: .cohere) == false)
        // Parakeet needs ~650 MB -> not enough
        #expect(fix.manager.hasEnoughDisk(for: .parakeet) == false)
    }
}

// MARK: - Pin and upgrade prompt

@Suite("SpeechEngineManager -- pin and upgrade")
@MainActor
struct SpeechEngineManagerPinTests {
    @Test("pinExistingUserIfNeeded pins when conditions met")
    func pinWhenConditionsMet() async throws {
        let fix = try makeManager(whisperPresent: true)

        await fix.manager.refresh()
        // recommended != .whisper (it's .cohere), selection == nil, whisper ready
        #expect(fix.manager.selection == nil)
        #expect(fix.manager.recommended != .whisper)
        #expect(fix.manager.isReady(.whisper))

        await fix.manager.pinExistingUserIfNeeded(onboardingComplete: true)

        #expect(fix.manager.selection == .whisper)
        #expect(fix.manager.target == .whisper)
    }

    @Test("pinExistingUserIfNeeded does NOT set sttEngineChosenInGeneration")
    func pinDoesNotSetChosenInGeneration() async throws {
        let fix = try makeManager(whisperPresent: true)

        await fix.manager.refresh()
        await fix.manager.pinExistingUserIfNeeded(onboardingComplete: true)

        #expect(fix.manager.sttEngineChosenInGeneration == 0)
        let settings = try await fix.store.settings()
        #expect(settings.sttEngineChosenInGeneration == 0)
    }

    @Test("pinExistingUserIfNeeded is a no-op when onboarding not complete")
    func pinSkippedWhenNotOnboarded() async throws {
        let fix = try makeManager(whisperPresent: true)

        await fix.manager.refresh()
        await fix.manager.pinExistingUserIfNeeded(onboardingComplete: false)

        #expect(fix.manager.selection == nil)
    }

    @Test("pinExistingUserIfNeeded is a no-op when whisper not ready")
    func pinSkippedWhenWhisperNotReady() async throws {
        let fix = try makeManager(whisperPresent: false)

        await fix.manager.refresh()
        await fix.manager.pinExistingUserIfNeeded(onboardingComplete: true)

        #expect(fix.manager.selection == nil)
    }

    @Test("pinExistingUserIfNeeded is a no-op when selection already exists")
    func pinSkippedWhenSelectionExists() async throws {
        let fix = try makeManager(
            whisperPresent: true,
            coherePresent: true
        )

        await fix.manager.refresh()
        await fix.manager.choose(.cohere)
        await fix.manager.pinExistingUserIfNeeded(onboardingComplete: true)

        // Selection stays cohere (the explicit choice), not whisper
        #expect(fix.manager.selection == .cohere)
    }

    @Test("pinExistingUserIfNeeded is idempotent")
    func pinIdempotent() async throws {
        let fix = try makeManager(whisperPresent: true)

        await fix.manager.refresh()
        await fix.manager.pinExistingUserIfNeeded(onboardingComplete: true)
        #expect(fix.manager.selection == .whisper)

        // Second call is a no-op (selection already exists)
        await fix.manager.pinExistingUserIfNeeded(onboardingComplete: true)
        #expect(fix.manager.selection == .whisper)
    }

    @Test("showUpgradePrompt true when generation is 0 (never seen models)")
    func showUpgradePromptTrue() async throws {
        let fix = try makeManager(whisperPresent: true)

        await fix.manager.refresh()
        await fix.manager.pinExistingUserIfNeeded(onboardingComplete: true)

        // Pinned to whisper, generation still 0
        #expect(fix.manager.target == .whisper)
        #expect(fix.manager.sttEngineChosenInGeneration == 0)
        #expect(fix.manager.showUpgradePrompt == true)
    }

    @Test("showUpgradePrompt false when user has chosen (generation is current)")
    func showUpgradePromptFalseWhenChosen() async throws {
        let fix = try makeManager(whisperPresent: true)

        await fix.manager.refresh()
        await fix.manager.choose(.whisper)

        // Target is whisper but user chose intentionally (generation is current)
        #expect(fix.manager.target == .whisper)
        #expect(fix.manager.sttEngineChosenInGeneration == SpeechEnginePolicy.currentModelGeneration)
        #expect(fix.manager.showUpgradePrompt == false)
    }

    @Test("showUpgradePrompt true even when target is not whisper if generation is 0")
    func showUpgradePromptTrueForAnyEngineAtGen0() async throws {
        let fix = try makeManager(coherePresent: true)

        await fix.manager.refresh()
        // Default target is cohere (recommended). Generation is 0 because
        // no explicit user action has set it.
        #expect(fix.manager.target == .cohere)
        #expect(fix.manager.showUpgradePrompt == true)
    }

    @Test("showUpgradePrompt false when generation is current")
    func showUpgradePromptFalseWhenGenerationCurrent() async throws {
        let fix = try makeManager(coherePresent: true)

        await fix.manager.refresh()
        await fix.manager.choose(.cohere)

        #expect(fix.manager.target == .cohere)
        #expect(fix.manager.showUpgradePrompt == false)
    }

    @Test("handleUpgradePromptTapped sets sttEngineChosenInGeneration to current")
    func handleUpgradePromptSetsFlag() async throws {
        let fix = try makeManager(whisperPresent: true)

        await fix.manager.refresh()
        await fix.manager.pinExistingUserIfNeeded(onboardingComplete: true)
        #expect(fix.manager.showUpgradePrompt == true)

        await fix.manager.handleUpgradePromptTapped()

        #expect(fix.manager.sttEngineChosenInGeneration == SpeechEnginePolicy.currentModelGeneration)
        #expect(fix.manager.showUpgradePrompt == false)
        let settings = try await fix.store.settings()
        #expect(settings.sttEngineChosenInGeneration == SpeechEnginePolicy.currentModelGeneration)
    }

    @Test("markModelGenerationSeen sets generation to current and persists")
    func markModelGenerationSeenSetsGeneration() async throws {
        let fix = try makeManager(whisperPresent: true)

        await fix.manager.refresh()
        #expect(fix.manager.sttEngineChosenInGeneration == 0)

        await fix.manager.markModelGenerationSeen()

        #expect(fix.manager.sttEngineChosenInGeneration == SpeechEnginePolicy.currentModelGeneration)
        #expect(fix.manager.showUpgradePrompt == false)
        let settings = try await fix.store.settings()
        #expect(settings.sttEngineChosenInGeneration == SpeechEnginePolicy.currentModelGeneration)
    }

    @Test("markModelGenerationSeen is a no-op when already current")
    func markModelGenerationSeenNoOpWhenCurrent() async throws {
        let fix = try makeManager()

        await fix.manager.refresh()
        await fix.manager.choose(.apple)
        #expect(fix.manager.sttEngineChosenInGeneration == SpeechEnginePolicy.currentModelGeneration)

        // Calling again is a no-op (guard check)
        await fix.manager.markModelGenerationSeen()
        #expect(fix.manager.sttEngineChosenInGeneration == SpeechEnginePolicy.currentModelGeneration)
    }

    @Test("low RAM recommends Parakeet")
    func lowRAMRecommendsParakeet() async throws {
        let fix = try makeManager(ramGB: 8)

        await fix.manager.refresh()

        #expect(fix.manager.recommended == .parakeet)
        #expect(fix.manager.target == .parakeet)
    }
}

// MARK: - Welcome alert

@Suite("SpeechEngineManager -- welcome alert")
@MainActor
struct SpeechEngineManagerWelcomeAlertTests {
    @Test("showWelcomeAlert true when both counters are 0")
    func showWelcomeAlertBothZero() async throws {
        let fix = try makeManager(whisperPresent: true)

        await fix.manager.refresh()

        #expect(fix.manager.showWelcomeAlert == true)
    }

    @Test("showWelcomeAlert false when welcomeShown is current")
    func showWelcomeAlertFalseAfterShown() async throws {
        let fix = try makeManager(whisperPresent: true)

        try await fix.store.updateSettings {
            $0.sttGenerationWelcomeShown = SpeechEnginePolicy.currentModelGeneration
        }
        await fix.manager.refresh()

        #expect(fix.manager.showWelcomeAlert == false)
    }

    @Test("showWelcomeAlert false when chosenInGeneration is current")
    func showWelcomeAlertFalseWhenUserChose() async throws {
        let fix = try makeManager(whisperPresent: true)

        await fix.manager.refresh()
        await fix.manager.choose(.whisper)

        #expect(fix.manager.sttEngineChosenInGeneration == SpeechEnginePolicy.currentModelGeneration)
        #expect(fix.manager.showWelcomeAlert == false)
    }

    @Test("showWelcomeAlert false for new user after onboarding (chosen stamped)")
    func showWelcomeAlertFalseForNewUser() async throws {
        let fix = try makeManager(whisperPresent: true)

        await fix.manager.refresh()
        // Onboarding stamps the generation counter
        await fix.manager.markModelGenerationSeen()

        #expect(fix.manager.showWelcomeAlert == false)
    }

    @Test("markWelcomeAlertShown stamps sttGenerationWelcomeShown and persists")
    func markWelcomeAlertShownStamps() async throws {
        let fix = try makeManager(whisperPresent: true)

        await fix.manager.refresh()
        #expect(fix.manager.sttGenerationWelcomeShown == 0)

        await fix.manager.markWelcomeAlertShown()

        #expect(fix.manager.sttGenerationWelcomeShown == SpeechEnginePolicy.currentModelGeneration)
        #expect(fix.manager.showWelcomeAlert == false)
        let settings = try await fix.store.settings()
        #expect(settings.sttGenerationWelcomeShown == SpeechEnginePolicy.currentModelGeneration)
    }

    @Test("markWelcomeAlertShown is a no-op when already current")
    func markWelcomeAlertShownNoOpWhenCurrent() async throws {
        let fix = try makeManager()

        try await fix.store.updateSettings {
            $0.sttGenerationWelcomeShown = SpeechEnginePolicy.currentModelGeneration
        }
        await fix.manager.refresh()

        await fix.manager.markWelcomeAlertShown()

        #expect(fix.manager.sttGenerationWelcomeShown == SpeechEnginePolicy.currentModelGeneration)
    }

    @Test("showWelcomeAlert reappears after a future generation bump")
    func showWelcomeAlertReappearsAfterBump() {
        let gen = SpeechEnginePolicy.currentModelGeneration
        // User has seen the current generation alert and chose an engine.
        #expect(
            SpeechEnginePolicy.shouldShowWelcomeAlert(
                welcomeShown: gen, chosenInGeneration: 0, generation: gen
            ) == false
        )
        // Simulate a future bump: generation advances by 1, stored counters
        // are still at the old value → alert should reappear.
        #expect(
            SpeechEnginePolicy.shouldShowWelcomeAlert(
                welcomeShown: gen, chosenInGeneration: 0, generation: gen + 1
            ) == true
        )
    }

    @Test("refresh reads sttGenerationWelcomeShown from store")
    func refreshReadsWelcomeShown() async throws {
        let fix = try makeManager()

        try await fix.store.updateSettings {
            $0.sttGenerationWelcomeShown = 1
        }

        await fix.manager.refresh()

        #expect(fix.manager.sttGenerationWelcomeShown == 1)
    }
}
