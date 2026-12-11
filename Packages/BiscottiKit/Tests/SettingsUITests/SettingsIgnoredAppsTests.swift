import AppCore
import BiscottiTestSupport
import DataStore
import Foundation
import Testing
@testable import SettingsUI

@Suite("SettingsViewModel -- ignored apps")
@MainActor
struct SettingsIgnoredAppsTests {
    // MARK: - Labels

    @Test("count label reads None, 1 app, N apps")
    func countLabel() async throws {
        let fix = try makeCoreFixture()
        defer { fix.cleanup() }
        let viewModel = SettingsViewModel(core: fix.core)

        #expect(viewModel.ignoredAppsCountLabel == "None")
        await viewModel.addIgnoredApp("us.zoom.xos")
        #expect(viewModel.ignoredAppsCountLabel == "1 app")
        await viewModel.addIgnoredApp("com.apple.Safari")
        await viewModel.addIgnoredApp("com.google.Chrome")
        #expect(viewModel.ignoredAppsCountLabel == "3 apps")
    }

    @Test("row subtitle carries the count label")
    func subtitle() async throws {
        let fix = try makeCoreFixture()
        defer { fix.cleanup() }
        let viewModel = SettingsViewModel(core: fix.core)

        #expect(
            viewModel.ignoredAppsSubtitle
                == "These apps won\u{2019}t trigger meeting notifications: None"
        )
        await viewModel.addIgnoredApp("us.zoom.xos")
        #expect(
            viewModel.ignoredAppsSubtitle
                == "These apps won\u{2019}t trigger meeting notifications: 1 app"
        )
    }

    // MARK: - Load / add / remove

    @Test("load populates the ignored list from the store")
    func loadPopulates() async throws {
        let fix = try makeCoreFixture()
        defer { fix.cleanup() }
        try await fix.store.updateSettings {
            $0.ignoredMeetingApps = ["us.zoom.xos", "com.apple.Safari"]
        }

        let viewModel = SettingsViewModel(core: fix.core)
        await viewModel.load()

        #expect(viewModel.ignoredMeetingApps == ["us.zoom.xos", "com.apple.Safari"])
    }

    @Test("add persists in order and posts the change")
    func addPersistsAndPosts() async throws {
        let fix = try makeCoreFixture()
        defer { fix.cleanup() }
        let viewModel = SettingsViewModel(core: fix.core)
        var received = false
        let token = NotificationCenter.default.addObserver(
            forName: .ignoredMeetingAppsDidChange,
            object: nil,
            queue: .main
        ) { _ in received = true }
        defer { NotificationCenter.default.removeObserver(token) }

        await viewModel.addIgnoredApp("us.zoom.xos")
        await viewModel.addIgnoredApp("com.apple.Safari")

        #expect(viewModel.ignoredMeetingApps == ["us.zoom.xos", "com.apple.Safari"])
        #expect(received)
        let settings = try await fix.store.settings()
        #expect(settings.ignoredMeetingApps == ["us.zoom.xos", "com.apple.Safari"])
    }

    @Test("adding an already-ignored app is a no-op")
    func addNoDuplicates() async throws {
        let fix = try makeCoreFixture()
        defer { fix.cleanup() }
        let viewModel = SettingsViewModel(core: fix.core)

        await viewModel.addIgnoredApp("us.zoom.xos")
        await viewModel.addIgnoredApp("us.zoom.xos")

        #expect(viewModel.ignoredMeetingApps == ["us.zoom.xos"])
        let settings = try await fix.store.settings()
        #expect(settings.ignoredMeetingApps == ["us.zoom.xos"])
    }

    @Test("remove persists and posts; removing an absent app changes nothing")
    func removePersistsAndPosts() async throws {
        let fix = try makeCoreFixture()
        defer { fix.cleanup() }
        let viewModel = SettingsViewModel(core: fix.core)
        await viewModel.addIgnoredApp("us.zoom.xos")
        await viewModel.addIgnoredApp("com.apple.Safari")
        var received = false
        let token = NotificationCenter.default.addObserver(
            forName: .ignoredMeetingAppsDidChange,
            object: nil,
            queue: .main
        ) { _ in received = true }
        defer { NotificationCenter.default.removeObserver(token) }

        await viewModel.removeIgnoredApp("us.zoom.xos")
        await viewModel.removeIgnoredApp("com.example.absent")

        #expect(viewModel.ignoredMeetingApps == ["com.apple.Safari"])
        #expect(received)
        let settings = try await fix.store.settings()
        #expect(settings.ignoredMeetingApps == ["com.apple.Safari"])
    }

    @Test("add keeps stored apps the view model has not loaded")
    func addKeepsUnloadedStoredApps() async throws {
        let fix = try makeCoreFixture()
        defer { fix.cleanup() }
        try await fix.store.updateSettings { $0.ignoredMeetingApps = ["us.zoom.xos"] }
        let viewModel = SettingsViewModel(core: fix.core)
        #expect(viewModel.ignoredMeetingApps.isEmpty)

        await viewModel.addIgnoredApp("com.apple.Safari")

        #expect(viewModel.ignoredMeetingApps == ["us.zoom.xos", "com.apple.Safari"])
        let settings = try await fix.store.settings()
        #expect(settings.ignoredMeetingApps == ["us.zoom.xos", "com.apple.Safari"])
    }

    @Test("overlapping edits keep the list and the store in sync")
    func overlappingEditsStayInSync() async throws {
        let fix = try makeCoreFixture()
        defer { fix.cleanup() }
        let viewModel = SettingsViewModel(core: fix.core)
        await viewModel.addIgnoredApp("us.zoom.xos")

        let edits = [
            Task { await viewModel.addIgnoredApp("com.apple.Safari") },
            Task { await viewModel.removeIgnoredApp("us.zoom.xos") },
            Task { await viewModel.addIgnoredApp("com.google.Chrome") }
        ]
        for edit in edits {
            await edit.value
        }

        #expect(Set(viewModel.ignoredMeetingApps) == ["com.apple.Safari", "com.google.Chrome"])
        let settings = try await fix.store.settings()
        #expect(settings.ignoredMeetingApps == viewModel.ignoredMeetingApps)
    }

    // MARK: - Addable audio apps

    @Test("addable apps are the apps using audio, minus ignored ones")
    func addableExcludesIgnored() async throws {
        let fix = try makeCoreFixture()
        defer { fix.cleanup() }
        fix.fakeActivitySource.setCurrentWithoutNotification([
            makeAudioProcess(bundleID: "us.zoom.xos", input: true, output: false, pid: 1),
            makeAudioProcess(bundleID: "com.spotify.client", input: false, output: true, pid: 2),
            makeAudioProcess(bundleID: "net.scosman.biscotti", input: true, output: true, pid: 3)
        ])
        let viewModel = SettingsViewModel(core: fix.core)
        await viewModel.addIgnoredApp("us.zoom.xos")

        await viewModel.refreshAddableAudioApps()

        #expect(viewModel.addableAudioApps == ["com.spotify.client"])
    }

    @Test("ignoring an app moves it out of the addable list; removing brings it back")
    func addAndRemoveMoveBetweenLists() async throws {
        let fix = try makeCoreFixture()
        defer { fix.cleanup() }
        fix.fakeActivitySource.setCurrentWithoutNotification([
            makeAudioProcess(bundleID: "us.zoom.xos", input: true, output: true)
        ])
        let viewModel = SettingsViewModel(core: fix.core)
        await viewModel.refreshAddableAudioApps()
        #expect(viewModel.addableAudioApps == ["us.zoom.xos"])

        await viewModel.addIgnoredApp("us.zoom.xos")
        #expect(viewModel.addableAudioApps.isEmpty)
        #expect(viewModel.ignoredMeetingApps == ["us.zoom.xos"])

        await viewModel.removeIgnoredApp("us.zoom.xos")
        #expect(viewModel.addableAudioApps == ["us.zoom.xos"])
        #expect(viewModel.ignoredMeetingApps.isEmpty)
    }

    @Test("polling picks up new audio apps and stops when cancelled")
    func pollingRefreshesUntilCancelled() async throws {
        let fix = try makeCoreFixture()
        defer { fix.cleanup() }
        let viewModel = SettingsViewModel(core: fix.core)

        let poll = Task { await viewModel.pollAddableAudioApps(every: .milliseconds(20)) }
        fix.fakeActivitySource.setCurrentWithoutNotification([
            makeAudioProcess(bundleID: "com.spotify.client", input: false, output: true)
        ])
        try await pollUntil { viewModel.addableAudioApps == ["com.spotify.client"] }
        #expect(viewModel.addableAudioApps == ["com.spotify.client"])

        poll.cancel()
        await poll.value
        fix.fakeActivitySource.setCurrentWithoutNotification([])
        try await Task.sleep(for: .milliseconds(100))
        #expect(viewModel.addableAudioApps == ["com.spotify.client"])
    }
}
