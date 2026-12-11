import BiscottiTestSupport
import Foundation
import Testing
import Transcription
import TranscriptionService
@testable import DataStore
@testable import SettingsUI

@Suite("SettingsViewModel -- vocabulary engine gating")
@MainActor
struct SettingsVocabularyEngineTests {
    // MARK: - Effective display

    @Test("customVocabularyDisplayed is false when target is Apple")
    func displayedFalseWhenApple() async throws {
        let fix = try makeCoreFixture(
            appleAvailability: .available,
            appleLocales: ["en_US"],
            appleEquivalent: "en_US",
            appleInstalled: ["en_US"],
            testName: "SettingsVocabEngine"
        )
        defer { fix.cleanup() }

        await fix.speechEngines.refresh()
        await fix.speechEngines.choose(.apple)

        // Enable the stored preference
        try await fix.store.updateSettings {
            $0.customVocabularyEnabled = true
        }

        let viewModel = SettingsViewModel(core: fix.core)
        await viewModel.load()

        // Stored preference is on, but target is Apple -> displayed is false
        #expect(viewModel.customVocabularyEnabled == true)
        #expect(viewModel.customVocabularyDisplayed == false)
    }

    @Test("customVocabularyDisplayed is true when target is Whisper")
    func displayedTrueWhenWhisper() async throws {
        let fix = try makeCoreFixture(
            whisperPresent: true,
            ramGB: 8,
            testName: "SettingsVocabEngine"
        )
        defer { fix.cleanup() }

        await fix.speechEngines.refresh()
        await fix.speechEngines.choose(.whisper)

        // Enable the stored preference
        try await fix.store.updateSettings {
            $0.customVocabularyEnabled = true
        }

        let viewModel = SettingsViewModel(core: fix.core)
        await viewModel.load()

        #expect(viewModel.customVocabularyEnabled == true)
        #expect(viewModel.customVocabularyDisplayed == true)
    }

    @Test("customVocabularyDisplayed is false for Cohere target")
    func displayedFalseWhenCohere() async throws {
        let fix = try makeCoreFixture(
            coherePresent: true,
            testName: "SettingsVocabEngine"
        )
        defer { fix.cleanup() }

        await fix.speechEngines.refresh()
        await fix.speechEngines.choose(.cohere)

        try await fix.store.updateSettings {
            $0.customVocabularyEnabled = true
        }

        let viewModel = SettingsViewModel(core: fix.core)
        await viewModel.load()

        #expect(viewModel.customVocabularyDisplayed == false)
    }

    // MARK: - Alert gating

    @Test("requestCustomVocabularyEnabled shows alert when target is not vocab-capable")
    func alertShownWhenNotCapable() async throws {
        let fix = try makeCoreFixture(
            appleAvailability: .available,
            appleLocales: ["en_US"],
            appleEquivalent: "en_US",
            appleInstalled: ["en_US"],
            testName: "SettingsVocabEngine"
        )
        defer { fix.cleanup() }

        await fix.speechEngines.refresh()
        await fix.speechEngines.choose(.apple)

        let viewModel = SettingsViewModel(core: fix.core)
        await viewModel.load()

        await viewModel.requestCustomVocabularyEnabled(true)

        #expect(viewModel.showRequiresVocabularyEngineAlert == true)
        // Did not actually enable
        #expect(viewModel.customVocabularyEnabled == false)
    }

    @Test("requestCustomVocabularyEnabled passes through when target is Whisper")
    func noAlertWhenWhisper() async throws {
        let fix = try makeCoreFixture(
            whisperPresent: true,
            ramGB: 8,
            testName: "SettingsVocabEngine"
        )
        defer { fix.cleanup() }

        await fix.speechEngines.refresh()
        await fix.speechEngines.choose(.whisper)

        let viewModel = SettingsViewModel(core: fix.core)
        await viewModel.load()

        await viewModel.requestCustomVocabularyEnabled(true)

        #expect(viewModel.showRequiresVocabularyEngineAlert == false)
        #expect(viewModel.customVocabularyEnabled == true)
    }

    @Test("requestCustomVocabularyEnabled shows alert for Cohere target")
    func alertShownWhenCohere() async throws {
        let fix = try makeCoreFixture(
            coherePresent: true,
            testName: "SettingsVocabEngine"
        )
        defer { fix.cleanup() }

        await fix.speechEngines.refresh()
        await fix.speechEngines.choose(.cohere)

        let viewModel = SettingsViewModel(core: fix.core)
        await viewModel.load()

        await viewModel.requestCustomVocabularyEnabled(true)

        #expect(viewModel.showRequiresVocabularyEngineAlert == true)
        #expect(viewModel.customVocabularyEnabled == false)
    }

    // MARK: - Switch to vocabulary engine

    @Test("switchToVocabularyEngine downloads vocab engine and enables vocab")
    func switchDownloadsAndEnables() async throws {
        let fix = try makeCoreFixture(
            appleAvailability: .available,
            appleLocales: ["en_US"],
            appleEquivalent: "en_US",
            appleInstalled: ["en_US"],
            testName: "SettingsVocabEngine"
        )
        defer { fix.cleanup() }

        await fix.speechEngines.refresh()
        await fix.speechEngines.choose(.apple)

        let viewModel = SettingsViewModel(core: fix.core)
        await viewModel.load()
        viewModel.showRequiresVocabularyEngineAlert = true

        await viewModel.switchToVocabularyEngine()

        #expect(viewModel.showRequiresVocabularyEngineAlert == false)
        #expect(viewModel.customVocabularyEnabled == true)
        // Vocabulary engine is Parakeet (recommended=Cohere on 16 GB, not
        // vocab-capable; Parakeet is vocab-capable and always runnable)
        #expect(fix.speechEngines.selection == .parakeet)
    }

    @Test("switchToVocabularyEngine chooses when already downloaded")
    func switchChoosesWhenDownloaded() async throws {
        let fix = try makeCoreFixture(
            appleAvailability: .available,
            appleLocales: ["en_US"],
            appleEquivalent: "en_US",
            appleInstalled: ["en_US"],
            parakeetPresent: true,
            testName: "SettingsVocabEngine"
        )
        defer { fix.cleanup() }

        await fix.speechEngines.refresh()
        await fix.speechEngines.choose(.apple)

        let viewModel = SettingsViewModel(core: fix.core)
        await viewModel.load()

        await viewModel.switchToVocabularyEngine()

        #expect(fix.speechEngines.selection == .parakeet)
        #expect(viewModel.customVocabularyEnabled == true)
    }

    // MARK: - Alert message variants

    @Test("requiresVocabularyEngineAlertMessage when vocab engine is ready")
    func alertMessageWhenVocabEngineReady() async throws {
        let fix = try makeCoreFixture(
            appleAvailability: .available,
            appleLocales: ["en_US"],
            appleEquivalent: "en_US",
            appleInstalled: ["en_US"],
            parakeetPresent: true,
            testName: "SettingsVocabEngine"
        )
        defer { fix.cleanup() }

        await fix.speechEngines.refresh()
        await fix.speechEngines.choose(.apple)

        let viewModel = SettingsViewModel(core: fix.core)
        await viewModel.load()

        #expect(viewModel.requiresVocabularyEngineAlertMessage.contains("Switching uses Parakeet"))
    }

    @Test("requiresVocabularyEngineAlertMessage when vocab engine is not ready")
    func alertMessageWhenVocabEngineNotReady() async throws {
        let fix = try makeCoreFixture(
            appleAvailability: .available,
            appleLocales: ["en_US"],
            appleEquivalent: "en_US",
            appleInstalled: ["en_US"],
            testName: "SettingsVocabEngine"
        )
        defer { fix.cleanup() }

        await fix.speechEngines.refresh()
        await fix.speechEngines.choose(.apple)

        let viewModel = SettingsViewModel(core: fix.core)
        await viewModel.load()

        #expect(viewModel.requiresVocabularyEngineAlertMessage.contains("downloads Parakeet"))
    }

    // MARK: - Dynamic alert title and button text

    @Test("requiresVocabularyEngineAlertTitle contains vocab engine name")
    func alertTitleContainsEngineName() async throws {
        let fix = try makeCoreFixture(
            appleAvailability: .available,
            appleLocales: ["en_US"],
            appleEquivalent: "en_US",
            appleInstalled: ["en_US"],
            testName: "SettingsVocabEngine"
        )
        defer { fix.cleanup() }

        await fix.speechEngines.refresh()
        await fix.speechEngines.choose(.apple)

        let viewModel = SettingsViewModel(core: fix.core)
        await viewModel.load()

        #expect(viewModel.requiresVocabularyEngineAlertTitle.contains("Parakeet"))
    }

    @Test("requiresVocabularyEngineButtonText contains vocab engine name")
    func buttonTextContainsEngineName() async throws {
        let fix = try makeCoreFixture(
            appleAvailability: .available,
            appleLocales: ["en_US"],
            appleEquivalent: "en_US",
            appleInstalled: ["en_US"],
            testName: "SettingsVocabEngine"
        )
        defer { fix.cleanup() }

        await fix.speechEngines.refresh()
        await fix.speechEngines.choose(.apple)

        let viewModel = SettingsViewModel(core: fix.core)
        await viewModel.load()

        #expect(viewModel.requiresVocabularyEngineButtonText.contains("Switch to Parakeet"))
    }
}
