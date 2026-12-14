import AppCore
import BiscottiTestSupport
import Testing
@testable import SettingsUI

@Suite("Settings -- app updates row")
@MainActor
struct SettingsAppUpdatesTests {
    // MARK: - Subtitle

    @Test("subtitle for each status with an updater")
    func subtitles() {
        func subtitle(_ status: UpdateStatus, _ version: String? = "v1.2.0") -> String {
            SettingsView.updateSubtitle(status: status, currentVersion: version, isUpdaterAvailable: true)
        }
        #expect(subtitle(.idle) == "Current version: v1.2.0")
        #expect(subtitle(.upToDate) == "You're up to date: v1.2.0")
        #expect(subtitle(.updateAvailable(version: "v1.3.0")) == "Update available: v1.3.0")
        #expect(subtitle(.failed) == "Update check failed. Current version: v1.2.0")
        #expect(subtitle(.upToDate, nil) == "You're up to date.")
        #expect(subtitle(.failed, nil) == "Update check failed. Current version unknown")
    }

    @Test("subtitle says updates are off when no updater is configured")
    func subtitleWithoutUpdater() {
        let text = SettingsView.updateSubtitle(
            status: .idle, currentVersion: "v1.2.0", isUpdaterAvailable: false
        )
        #expect(text == "Current version: v1.2.0. Updates are not set up in this build.")
    }

    // MARK: - View model forwarding

    @Test("view model forwards status, availability, and actions to AppUpdates")
    func forwarding() throws {
        let fix = try makeCoreFixture()
        defer { fix.cleanup() }
        let viewModel = SettingsViewModel(core: fix.core)
        #expect(viewModel.isUpdaterAvailable == false)

        let driver = FakeUpdateDriver(automaticallyChecksForUpdates: true)
        fix.core.appUpdates.attach(driver)
        #expect(viewModel.isUpdaterAvailable)
        #expect(viewModel.automaticUpdateChecksEnabled)

        viewModel.checkForUpdates()
        #expect(driver.checkCount == 1)

        viewModel.setAutomaticUpdateChecksEnabled(false)
        #expect(driver.automaticallyChecksForUpdates == false)
        #expect(viewModel.automaticUpdateChecksEnabled == false)

        fix.core.appUpdates.didFindUpdate(version: "1.3.0")
        #expect(viewModel.updateStatus == .updateAvailable(version: "v1.3.0"))
    }
}
