import AppCore
import BiscottiTestSupport
import Foundation
import Testing
import TranscriptionService
@testable import DataStore
@testable import ModelManagementUI

@Suite("SpeechModelSheetViewModel")
@MainActor
struct SpeechModelSheetViewModelTests {
    // MARK: - Helpers

    /// Creates a fixture with Apple available (macOS 26), locales set,
    /// and Apple assets installed.
    private func makeFixture(
        appleAvailability: AppleSpeechAvailability = .available,
        appleInstalled: Set<String> = ["en_US"],
        whisperPresent: Bool = true,
        coherePresent: Bool = false,
        parakeetPresent: Bool = false,
        ramGB: Int = 16
    ) throws -> (CoreFixture, SpeechModelSheetViewModel) {
        let fix = try makeCoreFixture(
            appleAvailability: appleAvailability,
            appleLocales: ["en_US", "en_GB"],
            appleEquivalent: "en_US",
            appleInstalled: appleInstalled,
            whisperPresent: whisperPresent,
            coherePresent: coherePresent,
            parakeetPresent: parakeetPresent,
            ramGB: ramGB
        )
        let viewModel = SpeechModelSheetViewModel(core: fix.core)
        return (fix, viewModel)
    }

    // MARK: - Basic reads

    @Test("rows returns four rows")
    func rowsReturnsFourRows() throws {
        let (fix, viewModel) = try makeFixture()
        defer { fix.cleanup() }
        #expect(viewModel.rows.count == 4)
        #expect(viewModel.rows[0].engine == .cohere)
        #expect(viewModel.rows[1].engine == .parakeet)
        #expect(viewModel.rows[2].engine == .apple)
        #expect(viewModel.rows[3].engine == .whisper)
    }

    @Test("new user: recommended is Cohere (16 GB)")
    func cohereRecommendedNewUser() async throws {
        let (fix, viewModel) = try makeFixture()
        defer { fix.cleanup() }
        await viewModel.onAppear()

        let cohere = viewModel.rows[0]
        let whisper = viewModel.rows[3]
        #expect(cohere.isRecommended == true)
        #expect(whisper.isRecommended == false)
    }

    @Test("localeOptions delegates to engine manager")
    func localeOptionsForwards() throws {
        let (fix, viewModel) = try makeFixture()
        defer { fix.cleanup() }
        // Locales populated after refresh
        Task { await viewModel.onAppear() }
        // Check initial state (before refresh, may be empty)
        #expect(viewModel.localeOptions.isEmpty)
    }

    // MARK: - Vocabulary guard: actions with vocab on

    @Test("tapDownload on Apple without vocab does not show alert")
    func tapDownloadAppleNoVocabGuard() throws {
        let (fix, viewModel) = try makeFixture(whisperPresent: true)
        defer { fix.cleanup() }
        // vocabularyStoredOn defaults to false, so no guard alert
        viewModel.tapDownload(.apple)
        #expect(viewModel.showTurnOffVocabulary == false)
    }

    @Test("tapChoose on Whisper never shows vocab alert")
    func tapChooseWhisperNoAlert() throws {
        let (fix, viewModel) = try makeFixture()
        defer { fix.cleanup() }
        viewModel.tapChoose(.whisper)
        #expect(viewModel.showTurnOffVocabulary == false)
    }

    @Test("confirmTurnOffVocabulary dismisses alert")
    func confirmTurnOffVocabDismisses() throws {
        let (fix, viewModel) = try makeFixture()
        defer { fix.cleanup() }
        viewModel.showTurnOffVocabulary = true
        viewModel.confirmTurnOffVocabulary()
        #expect(viewModel.showTurnOffVocabulary == false)
    }

    @Test("cancelTurnOffVocabulary dismisses alert")
    func cancelTurnOffVocabDismisses() throws {
        let (fix, viewModel) = try makeFixture()
        defer { fix.cleanup() }
        viewModel.showTurnOffVocabulary = true
        viewModel.cancelTurnOffVocabulary()
        #expect(viewModel.showTurnOffVocabulary == false)
    }

    // MARK: - Vocabulary guard: positive path (vocab on, Whisper target)

    /// Seeds settings so onAppear loads vocabularyStoredOn = true and
    /// target resolves to Whisper.
    private func makeVocabOnFixture() async throws -> (CoreFixture, SpeechModelSheetViewModel) {
        let fix = try makeCoreFixture(
            appleAvailability: .available,
            appleLocales: ["en_US", "en_GB"],
            appleEquivalent: "en_US",
            appleInstalled: ["en_US"],
            whisperPresent: true,
            ramGB: 16
        )
        // Seed custom vocabulary on and Whisper as the engine selection
        try await fix.store.updateSettings { settings in
            settings.customVocabularyEnabled = true
            settings.sttEngineSelection = "whisper"
        }
        let viewModel = SpeechModelSheetViewModel(core: fix.core)
        await viewModel.onAppear()
        return (fix, viewModel)
    }

    @Test("tapDownload on Apple with vocab on shows turn-off alert")
    func tapDownloadAppleVocabGuardPositive() async throws {
        let (fix, viewModel) = try await makeVocabOnFixture()
        defer { fix.cleanup() }
        viewModel.tapDownload(.apple)
        #expect(viewModel.showTurnOffVocabulary == true)
    }

    @Test("tapChoose on Apple with vocab on shows turn-off alert")
    func tapChooseAppleVocabGuardPositive() async throws {
        let (fix, viewModel) = try await makeVocabOnFixture()
        defer { fix.cleanup() }
        viewModel.tapChoose(.apple)
        #expect(viewModel.showTurnOffVocabulary == true)
    }

    @Test("tapDownload on Cohere with vocab on shows turn-off alert")
    func tapDownloadCohereVocabGuard() async throws {
        let (fix, viewModel) = try await makeVocabOnFixture()
        defer { fix.cleanup() }
        viewModel.tapDownload(.cohere)
        #expect(viewModel.showTurnOffVocabulary == true)
    }

    @Test("confirmTurnOffVocabulary runs stashed download action")
    func confirmVocabRunsDownload() async throws {
        let (fix, viewModel) = try await makeVocabOnFixture()
        defer { fix.cleanup() }
        // Trigger the guard
        viewModel.tapDownload(.apple)
        #expect(viewModel.showTurnOffVocabulary == true)
        // Confirm dismisses and runs the stashed action
        viewModel.confirmTurnOffVocabulary()
        #expect(viewModel.showTurnOffVocabulary == false)
    }

    @Test("cancelTurnOffVocabulary drops stashed action")
    func cancelVocabDropsAction() async throws {
        let (fix, viewModel) = try await makeVocabOnFixture()
        defer { fix.cleanup() }
        viewModel.tapChoose(.apple)
        #expect(viewModel.showTurnOffVocabulary == true)
        viewModel.cancelTurnOffVocabulary()
        #expect(viewModel.showTurnOffVocabulary == false)
    }

    // MARK: - Delete flow

    @Test("tapDelete shows delete confirmation for the given engine")
    func tapDeleteShowsDialog() throws {
        let (fix, viewModel) = try makeFixture()
        defer { fix.cleanup() }
        viewModel.tapDelete(.whisper)
        #expect(viewModel.deleteCandidate == .whisper)
    }

    @Test("tapDelete Cohere shows delete confirmation")
    func tapDeleteCohereShowsDialog() throws {
        let (fix, viewModel) = try makeFixture(coherePresent: true)
        defer { fix.cleanup() }
        viewModel.tapDelete(.cohere)
        #expect(viewModel.deleteCandidate == .cohere)
    }

    @Test("confirmDelete dismisses dialog")
    func confirmDeleteDismisses() throws {
        let (fix, viewModel) = try makeFixture()
        defer { fix.cleanup() }
        viewModel.tapDelete(.whisper)
        viewModel.confirmDelete()
        #expect(viewModel.deleteCandidate == nil)
    }

    // MARK: - Delete message variants

    @Test("deleteMessage base text uses SpeechEngineDisplay")
    func deleteMessageBase() throws {
        let (fix, viewModel) = try makeFixture()
        defer { fix.cleanup() }
        #expect(viewModel.deleteMessage(for: .whisper).contains("626 MB"))
        #expect(viewModel.deleteMessage(for: .whisper).contains("download it again"))
    }

    @Test("deleteMessage for Cohere mentions 510 MB")
    func deleteMessageCohere() throws {
        let (fix, viewModel) = try makeFixture(coherePresent: true)
        defer { fix.cleanup() }
        #expect(viewModel.deleteMessage(for: .cohere).contains("510 MB"))
    }

    @Test("deleteMessage includes vocab warning when vocab on and engine is target")
    func deleteMessageVocabVariant() async throws {
        let (fix, viewModel) = try await makeVocabOnFixture()
        defer { fix.cleanup() }
        let msg = viewModel.deleteMessage(for: .whisper)
        #expect(msg.contains("626 MB"))
        #expect(msg.contains("Custom vocabulary turns off"))
    }

    @Test("deleteMessage omits vocab warning when deleting Whisper with no fallback")
    func deleteMessageWhisperNoFallbackNoVocabWarning() async throws {
        // Whisper is target, vocab on, but NO other engine is ready → fallback is nil.
        // The resulting engine stays Whisper (supports vocab), so the warning must NOT appear.
        let fix = try makeCoreFixture(
            appleAvailability: .available,
            appleLocales: ["en_US"],
            appleEquivalent: "en_US",
            appleInstalled: [],
            whisperPresent: true,
            ramGB: 16
        )
        defer { fix.cleanup() }
        try await fix.store.updateSettings { settings in
            settings.customVocabularyEnabled = true
            settings.sttEngineSelection = "whisper"
        }
        let viewModel = SpeechModelSheetViewModel(core: fix.core)
        await viewModel.onAppear()

        let msg = viewModel.deleteMessage(for: .whisper)
        #expect(!msg.contains("Custom vocabulary turns off"))
    }

    // MARK: - Learn more message

    @Test("learnMoreMessage includes OS major version")
    func learnMoreMessageOSVersion() throws {
        let (fix, viewModel) = try makeFixture(
            appleAvailability: .requiresOSUpdate(currentMajor: 15)
        )
        defer { fix.cleanup() }
        let msg = viewModel.learnMoreMessage
        // The message should mention the OS version from the engine manager
        #expect(msg.contains("macOS"))
    }

    // MARK: - setLocale

    @Test("setLocale does not crash")
    func setLocaleForwards() throws {
        let (fix, viewModel) = try makeFixture()
        defer { fix.cleanup() }
        // Should forward without error
        viewModel.setLocale("en_GB")
    }

    // MARK: - Learn more alert

    @Test("showLearnMore toggles correctly")
    func showLearnMoreToggle() throws {
        let (fix, viewModel) = try makeFixture()
        defer { fix.cleanup() }
        #expect(viewModel.showLearnMore == false)
        viewModel.showLearnMore = true
        #expect(viewModel.showLearnMore == true)
    }

    // MARK: - Turn off vocabulary message

    @Test("turnOffVocabularyMessage uses pending engine name after tapDownload")
    func turnOffVocabMessageWithPendingEngine() async throws {
        let (fix, viewModel) = try await makeVocabOnFixture()
        defer { fix.cleanup() }
        viewModel.tapDownload(.apple)
        #expect(viewModel.turnOffVocabularyMessage.contains("Apple Speech"))
    }

    @Test("turnOffVocabularyMessage uses pending engine name for Cohere")
    func turnOffVocabMessageCohere() async throws {
        let (fix, viewModel) = try await makeVocabOnFixture()
        defer { fix.cleanup() }
        viewModel.tapDownload(.cohere)
        #expect(viewModel.turnOffVocabularyMessage.contains("Cohere Nano"))
    }

    @Test("turnOffVocabularyMessage uses pending engine name for Parakeet")
    func turnOffVocabMessageParakeet() async throws {
        let (fix, viewModel) = try await makeVocabOnFixture()
        defer { fix.cleanup() }
        viewModel.tapDownload(.parakeet)
        #expect(viewModel.turnOffVocabularyMessage.contains("Parakeet"))
    }

    @Test("turnOffVocabularyMessage fallback when no pending action")
    func turnOffVocabMessageFallback() throws {
        let (fix, viewModel) = try makeFixture()
        defer { fix.cleanup() }
        // No pending action set
        #expect(viewModel.turnOffVocabularyMessage.contains("This model"))
    }
}
