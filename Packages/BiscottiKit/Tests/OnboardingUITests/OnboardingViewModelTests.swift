import BiscottiTestSupport
import Calendar
import DataStore
import Permissions
import Testing
import TranscriptionService
@testable import OnboardingUI

@Suite("OnboardingViewModel")
@MainActor
struct OnboardingViewModelTests {
    // MARK: - Step advancement

    @Test("advances through all steps when calendar authorized")
    func advancesThroughAllSteps() async throws {
        let fixture = try makeCoreFixture(
            calendarAuthStatus: .authorized
        )
        defer { fixture.cleanup() }

        let model = OnboardingViewModel(core: fixture.core)

        #expect(model.currentStep == .welcome)
        await model.advance()
        #expect(model.currentStep == .permissions)
        // Grant calendar so calendarSelection appears
        await model.requestCalendar()
        await model.advance()
        #expect(model.currentStep == .calendarSelection)
        await model.advance()
        #expect(model.currentStep == .modelDownload)
        await model.advance()
        #expect(model.currentStep == .done)
    }

    @Test("advances skipping calendar selection when denied")
    func advancesSkippingCalendarSelection() async throws {
        let fixture = try makeCoreFixture(
            calendarAuthStatus: .denied
        )
        defer { fixture.cleanup() }

        let model = OnboardingViewModel(core: fixture.core)

        #expect(model.currentStep == .welcome)
        await model.advance()
        #expect(model.currentStep == .permissions)
        // Calendar denied -> skip calendarSelection
        await model.advance()
        #expect(model.currentStep == .modelDownload)
        await model.advance()
        #expect(model.currentStep == .done)
    }

    @Test("skip skips permission without requesting")
    func skipSkipsPermission() async throws {
        let fixture = try makeCoreFixture(
            micStatus: .notDetermined,
            micRequestResult: false
        )
        defer { fixture.cleanup() }

        let model = OnboardingViewModel(core: fixture.core)

        await model.advance() // welcome -> permissions
        #expect(model.currentStep == .permissions)
        // microphoneResult starts as .notDetermined (synced from live state)
        // Skip the entire permissions screen without requesting anything
        await model.skip()
        // Permission was not requested -- state reflects live state only
        #expect(model.microphoneResult == .notDetermined)
    }

    @Test("calendar selection shown when granted")
    func calendarSelectionShownWhenGranted() async throws {
        let fixture = try makeCoreFixture(
            calendarAuthStatus: .authorized,
            calendarInfos: [
                CalendarInfo(
                    id: "c1", title: "Work",
                    colorHex: "#0066CC", sourceTitle: "iCloud"
                )
            ]
        )
        defer { fixture.cleanup() }

        let model = OnboardingViewModel(core: fixture.core)

        await model.advance() // welcome -> permissions

        #expect(model.currentStep == .permissions)

        // Request calendar access (already authorized via live state sync)
        await model.requestCalendar()
        #expect(model.calendarResult == .authorized)

        // Advance should go to calendarSelection
        await model.advance()
        #expect(model.currentStep == .calendarSelection)
    }

    @Test("calendar selection skipped when denied")
    func calendarSelectionSkippedWhenDenied() async throws {
        let fixture = try makeCoreFixture(
            calendarAuthStatus: .denied
        )
        defer { fixture.cleanup() }

        let model = OnboardingViewModel(core: fixture.core)

        await model.advance() // welcome -> permissions

        // Calendar is denied, so advance should skip selection
        await model.advance()
        #expect(model.currentStep == .modelDownload)
    }

    @Test("model download is skippable")
    func modelDownloadSkippable() async throws {
        let fixture = try makeCoreFixture(
            calendarAuthStatus: .denied
        )
        defer { fixture.cleanup() }

        let model = OnboardingViewModel(core: fixture.core)

        await model.advance() // welcome -> permissions
        await model.skip() // -> modelDownload (calendar denied, skips calendarSelection)

        #expect(model.currentStep == .modelDownload)
        await model.skip()
        #expect(model.currentStep == .done)
    }

    @Test("startTranscriptionDownload triggers speech engine download")
    func startTranscriptionDownload() async throws {
        let fixture = try makeCoreFixture(
            calendarAuthStatus: .denied
        )
        defer { fixture.cleanup() }

        let model = OnboardingViewModel(core: fixture.core)

        await model.advance() // welcome -> permissions
        await model.skip() // -> modelDownload

        #expect(model.currentStep == .modelDownload)

        await model.startTranscriptionDownload()
        // FakeTranscriber's download succeeds immediately, so
        // the engine should now be downloaded and target ready.
        #expect(model.transcriptionReady == true)
    }

    @Test("completeOnboarding calls core.completeOnboarding")
    func completePersistsFlag() async throws {
        let fixture = try makeCoreFixture()
        defer { fixture.cleanup() }

        // Mark onboarding as not complete initially
        try await fixture.store.updateSettings { settings in
            settings.onboardingComplete = false
        }

        let model = OnboardingViewModel(core: fixture.core)
        await model.completeOnboarding()

        // Verify the flag is persisted
        let settings = try await fixture.store.settings()
        #expect(settings.onboardingComplete == true)
    }

    @Test("progress index maps correctly for each step")
    func progressIndexMapsCorrectly() async throws {
        let fixture = try makeCoreFixture(
            calendarAuthStatus: .authorized
        )
        defer { fixture.cleanup() }

        let model = OnboardingViewModel(core: fixture.core)

        #expect(model.progressIndex == 0) // welcome
        await model.advance()
        #expect(model.progressIndex == 1) // permissions
        await model.requestCalendar()
        await model.advance()
        #expect(model.progressIndex == 2) // calendarSelection
        await model.advance()
        #expect(model.progressIndex == 3) // modelDownload
        await model.advance()
        #expect(model.progressIndex == 4) // done
    }

    @Test("progress jumps 40% to 80% when calendar not granted")
    func progressJumpsWhenCalendarNotGranted() async throws {
        let fixture = try makeCoreFixture(
            calendarAuthStatus: .denied
        )
        defer { fixture.cleanup() }

        let model = OnboardingViewModel(core: fixture.core)

        await model.advance() // welcome -> permissions
        #expect(model.progressIndex == 1) // 40%
        await model.advance() // -> modelDownload (skipping calendarSelection)
        #expect(model.progressIndex == 3) // 80%
    }

    // MARK: - Calendar selection

    @Test("calendar grouping works correctly")
    func calendarGrouping() {
        let infos = [
            CalendarInfo(
                id: "c1", title: "Work",
                colorHex: "#0066CC", sourceTitle: "iCloud"
            ),
            CalendarInfo(
                id: "c2", title: "Family",
                colorHex: "#33CC33", sourceTitle: "iCloud"
            ),
            CalendarInfo(
                id: "c3", title: "Team",
                colorHex: "#CC0000", sourceTitle: "Google"
            )
        ]
        let groups = OnboardingViewModel.groupCalendars(infos)
        #expect(groups.count == 2)
        #expect(groups[0].sourceTitle == "Google")
        #expect(groups[1].sourceTitle == "iCloud")
        #expect(groups[1].calendars.count == 2)
    }

    @Test("all calendars enabled when nil")
    func calendarAllEnabledWhenNil() throws {
        let fixture = try makeCoreFixture()
        defer { fixture.cleanup() }

        let model = OnboardingViewModel(core: fixture.core)
        #expect(model.isCalendarEnabled("any-id") == true)
    }

    @Test("total steps is 5")
    func totalStepsIs5() throws {
        let fixture = try makeCoreFixture()
        defer { fixture.cleanup() }

        let model = OnboardingViewModel(core: fixture.core)
        #expect(model.totalSteps == 5)
    }

    // MARK: - Replay reset

    @Test("resetForReplay resets step and all per-step state")
    func resetForReplayResetsEverything() async throws {
        let fixture = try makeCoreFixture(
            calendarAuthStatus: .denied
        )
        defer { fixture.cleanup() }

        let model = OnboardingViewModel(core: fixture.core)

        // Advance partway through the wizard
        await model.advance() // welcome -> permissions
        await model.skip() // -> modelDownload

        #expect(model.currentStep == .modelDownload)

        // Reset
        model.resetForReplay()

        #expect(model.currentStep == .welcome)
        #expect(model.microphoneResult == .notDetermined)
        #expect(model.systemAudioResult == .notRequested)
        #expect(model.calendarResult == .notDetermined)
        #expect(model.notificationsGranted == false)
        #expect(model.calendarGroups.isEmpty)
        #expect(model.enabledCalendarIDs == nil)
        #expect(model.isPreparingModelStep == false)
        #expect(model.showVariantSheet == false)
        #expect(model.showSpeechSheet == false)
        #expect(model.showConnectCalendarSheet == false)
    }
}

// MARK: - Calendar reload on foreground

@Suite("OnboardingViewModel -- calendar reload")
@MainActor
struct OnboardingCalendarReloadTests {
    @Test("reloadCalendars fetches calendars when on calendarSelection step")
    func reloadCalendarsOnCalendarStep() async throws {
        let fixture = try makeCoreFixture(
            calendarAuthStatus: .authorized,
            calendarInfos: []
        )
        defer { fixture.cleanup() }

        let model = OnboardingViewModel(core: fixture.core)

        // Navigate to calendar selection step
        await model.advance() // welcome -> permissions
        await model.requestCalendar()
        await model.advance() // permissions -> calendarSelection

        #expect(model.currentStep == .calendarSelection)
        #expect(model.calendarGroups.isEmpty)

        // Simulate adding a calendar externally
        fixture.fakeEventStore.calendarInfos = [
            CalendarInfo(
                id: "c1", title: "Work",
                colorHex: "#0066CC", sourceTitle: "Google"
            )
        ]

        await model.reloadCalendars()

        #expect(model.calendarGroups.count == 1)
        #expect(model.calendarGroups[0].calendars[0].title == "Work")
    }

    @Test("reloadCalendars is a no-op when not on calendarSelection step")
    func reloadCalendarsNoOpOnOtherSteps() async throws {
        let fixture = try makeCoreFixture(
            calendarAuthStatus: .denied
        )
        defer { fixture.cleanup() }

        let model = OnboardingViewModel(core: fixture.core)

        // Stay on welcome step
        #expect(model.currentStep == .welcome)

        // Even if there are calendars available, reload should not fetch
        fixture.fakeEventStore.calendarInfos = [
            CalendarInfo(
                id: "c1", title: "Work",
                colorHex: "#0066CC", sourceTitle: "Google"
            )
        ]

        await model.reloadCalendars()
        #expect(model.calendarGroups.isEmpty)
    }
}

// MARK: - Persist target on advance (functional spec §4.3)

@Suite("OnboardingViewModel -- persist target on advance")
@MainActor
struct OnboardingPersistTargetTests {
    @Test("advance from modelDownload persists target when selection is empty")
    func advancePersistsTarget() async throws {
        let fixture = try makeCoreFixture(
            calendarAuthStatus: .denied,
            modelDownloaded: true,
            whisperPresent: true,
            speakerIDPresent: true
        )
        defer { fixture.cleanup() }

        let model = OnboardingViewModel(core: fixture.core)
        await model.advance() // welcome -> permissions
        await model.skip() // -> modelDownload

        // No explicit selection has been made
        #expect(fixture.speechEngines.selection == nil)

        // Advance (Continue) should persist the target
        await model.advance()
        #expect(model.currentStep == .done)
        #expect(fixture.speechEngines.selection != nil)
    }

    @Test("skip from modelDownload does not persist target")
    func skipDoesNotPersistTarget() async throws {
        let fixture = try makeCoreFixture(calendarAuthStatus: .denied)
        defer { fixture.cleanup() }

        let model = OnboardingViewModel(core: fixture.core)
        await model.advance() // welcome -> permissions
        await model.skip() // -> modelDownload

        // No explicit selection
        #expect(fixture.speechEngines.selection == nil)

        // Skip should NOT persist the target
        await model.skip()
        #expect(model.currentStep == .done)
        #expect(fixture.speechEngines.selection == nil)
    }

    @Test("advance does not overwrite existing selection")
    func advanceDoesNotOverwriteExisting() async throws {
        let fixture = try makeCoreFixture(
            calendarAuthStatus: .denied,
            modelDownloaded: true,
            whisperPresent: true,
            speakerIDPresent: true
        )
        defer { fixture.cleanup() }

        // Pre-set an explicit selection via the store
        try await fixture.store.updateSettings { $0.sttEngineSelection = "whisper" }
        await fixture.speechEngines.refresh()

        let model = OnboardingViewModel(core: fixture.core)
        await model.advance() // welcome -> permissions
        await model.skip() // -> modelDownload

        #expect(fixture.speechEngines.selection != nil)

        // Advance should not change the existing selection
        await model.advance()
        #expect(model.currentStep == .done)

        let settings = try await fixture.store.settings()
        #expect(settings.sttEngineSelection == "whisper")
    }
}

// MARK: - Onboarding model line labels

@Suite("OnboardingViewModel -- onboarding model line labels")
@MainActor
struct OnboardingModelLineLabelTests {
    @Test("transcriptionLineText prepends Model: to summary label")
    func transcriptionLineTextPrependsModelPrefix() async throws {
        let fixture = try makeCoreFixture(calendarAuthStatus: .denied)
        defer { fixture.cleanup() }

        let model = OnboardingViewModel(core: fixture.core)
        await model.advance()
        await model.skip()

        #expect(model.transcriptionLineText == "Model: \(fixture.speechEngines.summaryLabel)")
        #expect(model.transcriptionLineText.hasPrefix("Model: "))
    }

    @Test("transcriptionLineText shows Apple Speech with language in parentheses")
    func transcriptionLineTextApple() async throws {
        let fixture = try makeCoreFixture(
            calendarAuthStatus: .denied,
            appleAvailability: .available,
            appleLocales: ["en_US"],
            appleEquivalent: "en_US",
            appleInstalled: ["en_US"]
        )
        defer { fixture.cleanup() }
        try await fixture.selectSpeechEngine(.apple)

        let model = OnboardingViewModel(core: fixture.core)
        await model.advance()
        await model.skip()

        #expect(model.transcriptionLineText.contains("Apple Speech"))
        #expect(model.transcriptionLineText.contains("only)"))
        #expect(model.transcriptionLineText.hasPrefix("Model: "))
    }

    @Test("new user with Apple ready still targets recommended engine")
    func newUserWithAppleReadyTargetsRecommended() async throws {
        let fixture = try makeCoreFixture(
            calendarAuthStatus: .denied,
            appleAvailability: .available,
            appleLocales: ["en_US"],
            appleEquivalent: "en_US",
            appleInstalled: ["en_US"]
        )
        defer { fixture.cleanup() }

        let model = OnboardingViewModel(core: fixture.core)
        await model.advance()
        await model.skip()

        #expect(fixture.speechEngines.selection == nil)
        // Default target is now the recommended engine (Cohere for 16 GB)
        #expect(model.transcriptionLineText == "Model: Cohere Nano")
        #expect(model.transcriptionRowState() == .idle(sizeCaption: "510 MB"))
    }

    @Test("transcriptionLineText shows recommended engine name")
    func transcriptionLineTextDefault() async throws {
        let fixture = try makeCoreFixture(calendarAuthStatus: .denied)
        defer { fixture.cleanup() }

        let model = OnboardingViewModel(core: fixture.core)
        await model.advance()
        await model.skip()

        #expect(model.transcriptionLineText == "Model: Cohere Nano")
    }

    @Test("languageLineText prepends Model: to display name")
    func languageLineTextPrependsModelPrefix() throws {
        let fixture = try makeCoreFixture(calendarAuthStatus: .denied)
        defer { fixture.cleanup() }

        let model = OnboardingViewModel(core: fixture.core)
        let displayName = model.languageTargetDisplayName
        let lineText = model.languageLineText

        if let displayName {
            #expect(lineText == "Model: \(displayName)")
        } else {
            #expect(lineText == nil)
        }
    }

    @Test("languageLineText is nil when no target display name")
    func languageLineTextNilWhenNoTarget() throws {
        let fixture = try makeCoreFixture(
            calendarAuthStatus: .denied,
            hardwareRAMBytes: 1 // extreme low RAM, but catalog still returns something
        )
        defer { fixture.cleanup() }

        let model = OnboardingViewModel(core: fixture.core)
        // If recommendedModelID returns nil (unlikely with catalog), lineText is nil
        if model.languageTargetDisplayName == nil {
            #expect(model.languageLineText == nil)
        }
        // Otherwise it has the prefix
        if let lineText = model.languageLineText {
            #expect(lineText.hasPrefix("Model: "))
        }
    }

    // MARK: - Model generation stamping

    @Test("advance past modelDownload stamps generation so upgrade prompt hides")
    func advancePastModelDownloadStampsGeneration() async throws {
        let fixture = try makeCoreFixture(
            calendarAuthStatus: .denied,
            whisperPresent: true,
            speakerIDPresent: true,
            ramGB: 16
        )
        defer { fixture.cleanup() }

        let model = OnboardingViewModel(core: fixture.core)

        // Before completing onboarding, generation is 0
        await fixture.speechEngines.refresh()
        #expect(fixture.speechEngines.sttEngineChosenInGeneration == 0)

        // Advance through all steps: welcome -> permissions -> modelDownload -> done
        await model.advance() // welcome -> permissions
        await model.advance() // permissions -> modelDownload (calendar denied)
        #expect(model.currentStep == .modelDownload)
        await model.advance() // modelDownload -> done

        // After advancing past modelDownload, generation should be stamped
        #expect(fixture.speechEngines.sttEngineChosenInGeneration == SpeechEnginePolicy.currentModelGeneration)
        #expect(fixture.speechEngines.showUpgradePrompt == false)
    }
}
