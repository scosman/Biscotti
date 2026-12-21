import AppCore
import BiscottiTestSupport
import DataStore
import Foundation
import Testing
@testable import SettingsUI

// MARK: - Automatic Markdown export settings

@Suite("SettingsViewModel -- automatic Markdown export")
@MainActor
struct SettingsAutoExportTests {
    /// Mutable counter the panel closure can write to from the main actor.
    @MainActor
    final class PanelCallCounter {
        var count = 0
    }

    /// Builds a view model whose folder panel returns `result` and counts calls.
    private static func makeViewModel(
        fix: CoreFixture,
        panelResult: URL?,
        panelCalls: PanelCallCounter = PanelCallCounter()
    ) -> SettingsViewModel {
        SettingsViewModel(
            core: fix.core,
            presentDirectoryPanel: {
                panelCalls.count += 1
                return panelResult
            }
        )
    }

    @Test("autoExportMarkdownDirectory defaults to nil")
    func defaultsToNil() throws {
        let fix = try makeCoreFixture()
        defer { fix.cleanup() }
        let viewModel = SettingsViewModel(core: fix.core)
        #expect(viewModel.autoExportMarkdownDirectory == nil)
    }

    @Test("load reads the saved folder from the store")
    func loadReadsFromStore() async throws {
        let fix = try makeCoreFixture()
        defer { fix.cleanup() }
        try await fix.store.updateSettings { $0.autoExportMarkdownDirectory = "/tmp/notes" }

        let viewModel = SettingsViewModel(core: fix.core)
        await viewModel.load()
        #expect(viewModel.autoExportMarkdownDirectory == "/tmp/notes")
    }

    @Test("setAutoExportMarkdownDirectory persists the path and posts the notification")
    func setPersistsAndPosts() async throws {
        let fix = try makeCoreFixture()
        defer { fix.cleanup() }
        let viewModel = SettingsViewModel(core: fix.core)

        var received = false
        let token = NotificationCenter.default.addObserver(
            forName: .autoExportMarkdownDirectoryDidChange,
            object: nil,
            queue: .main
        ) { _ in received = true }
        defer { NotificationCenter.default.removeObserver(token) }

        await viewModel.setAutoExportMarkdownDirectory("/tmp/notes")

        #expect(viewModel.autoExportMarkdownDirectory == "/tmp/notes")
        #expect(received)
        #expect(try await fix.store.settings().autoExportMarkdownDirectory == "/tmp/notes")
    }

    @Test("setAutoExportMarkdownDirectory(nil) clears the saved folder")
    func setNilClears() async throws {
        let fix = try makeCoreFixture()
        defer { fix.cleanup() }
        let viewModel = SettingsViewModel(core: fix.core)
        await viewModel.setAutoExportMarkdownDirectory("/tmp/notes")

        await viewModel.setAutoExportMarkdownDirectory(nil)

        #expect(viewModel.autoExportMarkdownDirectory == nil)
        #expect(try await fix.store.settings().autoExportMarkdownDirectory == nil)
    }

    @Test("chooseAutoExportDirectory saves the picked folder's path")
    func chooseSavesPickedFolder() async throws {
        let fix = try makeCoreFixture()
        defer { fix.cleanup() }
        let picked = URL(fileURLWithPath: "/tmp/picked-folder", isDirectory: true)
        let viewModel = Self.makeViewModel(fix: fix, panelResult: picked)

        await viewModel.chooseAutoExportDirectory()

        #expect(viewModel.autoExportMarkdownDirectory == picked.path)
        #expect(try await fix.store.settings().autoExportMarkdownDirectory == picked.path)
    }

    @Test("chooseAutoExportDirectory does nothing when the panel is cancelled")
    func chooseCancelledKeepsValue() async throws {
        let fix = try makeCoreFixture()
        defer { fix.cleanup() }
        let calls = PanelCallCounter()
        let viewModel = Self.makeViewModel(fix: fix, panelResult: nil, panelCalls: calls)
        await viewModel.setAutoExportMarkdownDirectory("/tmp/existing")

        await viewModel.chooseAutoExportDirectory()

        #expect(calls.count == 1)
        #expect(viewModel.autoExportMarkdownDirectory == "/tmp/existing")
        #expect(try await fix.store.settings().autoExportMarkdownDirectory == "/tmp/existing")
    }

    @Test("turnOffAutoExport clears the saved folder")
    func turnOffClears() async throws {
        let fix = try makeCoreFixture()
        defer { fix.cleanup() }
        let viewModel = SettingsViewModel(core: fix.core)
        await viewModel.setAutoExportMarkdownDirectory("/tmp/notes")

        await viewModel.turnOffAutoExport()

        #expect(viewModel.autoExportMarkdownDirectory == nil)
        #expect(try await fix.store.settings().autoExportMarkdownDirectory == nil)
    }
}
