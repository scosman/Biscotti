import AppCore
import BiscottiTestSupport
import DataStore
import Foundation
import Testing
@testable import SettingsUI

@Suite("SettingsViewModel -- meeting prompt style")
@MainActor
struct SettingsMeetingPromptStyleTests {
    @Test("meetingPromptStyle defaults to overlay")
    func defaultStyle() throws {
        let fix = try makeCoreFixture()
        defer { fix.cleanup() }
        let viewModel = SettingsViewModel(core: fix.core)
        #expect(viewModel.meetingPromptStyle == .overlay)
    }

    @Test("load populates the style from the store")
    func loadPopulatesStyle() async throws {
        let fix = try makeCoreFixture()
        defer { fix.cleanup() }
        try await fix.store.updateSettings { $0.meetingPromptStyle = .notification }

        let viewModel = SettingsViewModel(core: fix.core)
        await viewModel.load()

        #expect(viewModel.meetingPromptStyle == .notification)
    }

    @Test("setMeetingPromptStyle persists and posts notification")
    func setStylePersists() async throws {
        let fix = try makeCoreFixture()
        defer { fix.cleanup() }
        let viewModel = SettingsViewModel(core: fix.core)

        var received = false
        let token = NotificationCenter.default.addObserver(
            forName: .meetingPromptStyleDidChange,
            object: nil,
            queue: .main
        ) { _ in received = true }
        defer { NotificationCenter.default.removeObserver(token) }

        await viewModel.setMeetingPromptStyle(.notification)
        #expect(viewModel.meetingPromptStyle == .notification)
        #expect(received)

        let settings = try await fix.store.settings()
        #expect(settings.meetingPromptStyle == .notification)
    }
}
