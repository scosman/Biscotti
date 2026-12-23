import BiscottiTestSupport
import DataStore
import Foundation
import Testing
@testable import AppCore

@Suite("AppCore -- meeting prompt style")
struct MeetingPromptStyleWiringTests {
    @Test("onLaunch turns the on-screen prompt on by default")
    @MainActor
    func defaultUsesOverlay() async throws {
        let fix = try makeCoreFixture(testName: "PromptStyleDefault")
        defer { fix.cleanup() }
        try await fix.store.updateSettings { $0.onboardingComplete = true }

        await fix.core.onLaunch()

        #expect(fix.core.notifications.presentsOffersAsOverlay)
    }

    @Test("onLaunch keeps notifications when the user chose them")
    @MainActor
    func storedNotificationStyle() async throws {
        let fix = try makeCoreFixture(testName: "PromptStyleStored")
        defer { fix.cleanup() }
        try await fix.store.updateSettings { settings in
            settings.onboardingComplete = true
            settings.meetingPromptStyle = .notification
        }

        await fix.core.onLaunch()

        #expect(!fix.core.notifications.presentsOffersAsOverlay)
    }

    @Test("changing the style in Settings switches surface without a relaunch")
    @MainActor
    func changeAppliesLive() async throws {
        let fix = try makeCoreFixture(testName: "PromptStyleLive")
        defer { fix.cleanup() }
        try await fix.store.updateSettings { $0.onboardingComplete = true }
        await fix.core.onLaunch()
        #expect(fix.core.notifications.presentsOffersAsOverlay)

        try await fix.store.updateSettings { $0.meetingPromptStyle = .notification }
        NotificationCenter.default.post(name: .meetingPromptStyleDidChange, object: nil)

        for _ in 0 ..< 200 where fix.core.notifications.presentsOffersAsOverlay {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!fix.core.notifications.presentsOffersAsOverlay)
    }
}
