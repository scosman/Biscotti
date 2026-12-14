import BiscottiTestSupport
import DataStore
import Foundation
import Testing
@testable import AppCore

@Suite("AppUpdates")
@MainActor
struct AppUpdatesTests {
    // MARK: - Without a driver

    @Test("without a driver: idle, no updater, actions are no-ops")
    func noDriver() {
        let updates = AppUpdates(currentVersion: "1.2.0")
        updates.start()
        updates.checkForUpdates()
        updates.setAutomaticChecksEnabled(true)

        #expect(updates.status == .idle)
        #expect(updates.isUpdaterAvailable == false)
        #expect(updates.isUpdateAvailable == false)
        #expect(updates.automaticChecksEnabled == false)
    }

    @Test("current version is shown in v-prefixed form, nil when unparseable")
    func currentVersionDisplay() {
        #expect(AppUpdates(currentVersion: "1.2.0").currentVersionDisplay == "v1.2.0")
        #expect(AppUpdates(currentVersion: "garbage").currentVersionDisplay == nil)
        #expect(AppUpdates(currentVersion: nil).currentVersionDisplay == nil)
    }

    // MARK: - Starting

    @Test("attach mirrors the driver's automatic-check setting and does not start it")
    func attachDoesNotStart() {
        let updates = AppUpdates(currentVersion: "1.2.0")
        let driver = FakeUpdateDriver(automaticallyChecksForUpdates: true)
        updates.attach(driver)

        #expect(updates.isUpdaterAvailable)
        #expect(updates.automaticChecksEnabled)
        #expect(driver.startCount == 0)
    }

    @Test("start before attach starts the driver once it is attached")
    func startBeforeAttach() {
        let updates = AppUpdates(currentVersion: "1.2.0")
        let driver = FakeUpdateDriver()
        updates.start()
        #expect(driver.startCount == 0)

        updates.attach(driver)
        #expect(driver.startCount == 1)
    }

    @Test("start is idempotent")
    func startIdempotent() {
        let updates = AppUpdates(currentVersion: "1.2.0")
        let driver = FakeUpdateDriver()
        updates.attach(driver)
        updates.start()
        updates.start()
        #expect(driver.startCount == 1)
    }

    @Test("a user check starts the driver first, then checks, without restarting it")
    func checkStartsDriver() {
        let updates = AppUpdates(currentVersion: "1.2.0")
        let driver = FakeUpdateDriver()
        updates.attach(driver)

        updates.checkForUpdates()
        updates.checkForUpdates()
        updates.start()

        #expect(driver.startCount == 1)
        #expect(driver.checkCount == 2)
    }

    // MARK: - Automatic checks

    @Test("setAutomaticChecksEnabled writes through to the driver")
    func automaticChecksWriteThrough() {
        let updates = AppUpdates(currentVersion: "1.2.0")
        let driver = FakeUpdateDriver(automaticallyChecksForUpdates: true)
        updates.attach(driver)

        updates.setAutomaticChecksEnabled(false)
        #expect(driver.automaticallyChecksForUpdates == false)
        #expect(updates.automaticChecksEnabled == false)

        updates.setAutomaticChecksEnabled(true)
        #expect(driver.automaticallyChecksForUpdates)
        #expect(updates.automaticChecksEnabled)
    }

    // MARK: - Updater events

    @Test("found update shows the dot with a v-prefixed version")
    func foundUpdate() {
        let updates = AppUpdates(currentVersion: "1.2.0")
        updates.didFindUpdate(version: "1.3.0")
        #expect(updates.status == .updateAvailable(version: "v1.3.0"))
        #expect(updates.isUpdateAvailable)
    }

    @Test("an unparseable found version is shown as-is")
    func foundUpdateRawVersion() {
        let updates = AppUpdates(currentVersion: "1.2.0")
        updates.didFindUpdate(version: "Spring Release")
        #expect(updates.status == .updateAvailable(version: "Spring Release"))
    }

    @Test("no update found is up to date")
    func noUpdate() {
        let updates = AppUpdates(currentVersion: "1.2.0")
        updates.didNotFindUpdate()
        #expect(updates.status == .upToDate)
    }

    @Test("skipping an update clears the dot")
    func skipClearsDot() {
        let updates = AppUpdates(currentVersion: "1.2.0")
        updates.didFindUpdate(version: "1.3.0")
        updates.didSkipUpdate()
        #expect(updates.status == .upToDate)
        #expect(updates.isUpdateAvailable == false)
    }

    @Test("Sparkle's no-update abort is up to date, even after an earlier update")
    func noUpdateAbort() {
        let updates = AppUpdates(currentVersion: "1.2.0")
        updates.didFindUpdate(version: "1.3.0")
        updates.didAbort(
            errorDomain: UpdaterErrorCodes.sparkleDomain,
            code: UpdaterErrorCodes.noUpdate
        )
        #expect(updates.status == .upToDate)
    }

    @Test("an abort with no known update is a failed check")
    func abortFails() {
        let updates = AppUpdates(currentVersion: "1.2.0")
        updates.didAbort(errorDomain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)
        #expect(updates.status == .failed)
    }

    @Test("an abort while an update is known keeps it on offer")
    func abortKeepsKnownUpdate() {
        let updates = AppUpdates(currentVersion: "1.2.0")
        updates.didFindUpdate(version: "1.3.0")
        // SUInstallationCanceledError: the user cancelled the install prompt.
        updates.didAbort(errorDomain: UpdaterErrorCodes.sparkleDomain, code: 4007)
        #expect(updates.status == .updateAvailable(version: "v1.3.0"))
    }

    @Test("the no-update code from another domain is a failure, not up to date")
    func noUpdateCodeOtherDomain() {
        let updates = AppUpdates(currentVersion: "1.2.0")
        updates.didAbort(errorDomain: NSCocoaErrorDomain, code: UpdaterErrorCodes.noUpdate)
        #expect(updates.status == .failed)
    }
}

@Suite("UpdaterConfiguration")
struct UpdaterConfigurationTests {
    /// Base64 of 32 bytes: the shape of a real Ed25519 public key.
    private static let wellFormedKey = Data(repeating: 7, count: 32).base64EncodedString()
    private static let feed = "https://github.com/scosman/Biscotti/releases/latest/download/appcast.xml"

    @Test("a feed URL plus a 32-byte base64 key is configured")
    func configured() {
        #expect(UpdaterConfiguration.isConfigured(info: [
            "SUFeedURL": Self.feed,
            "SUPublicEDKey": Self.wellFormedKey
        ]))
    }

    @Test("the committed placeholder key is not configured")
    func placeholderKey() {
        #expect(!UpdaterConfiguration.isConfigured(info: [
            "SUFeedURL": Self.feed,
            "SUPublicEDKey": UpdaterConfiguration.placeholderPublicKey
        ]))
    }

    @Test("missing, malformed, or wrong-length keys are not configured")
    func badKeys() {
        let badKeys: [Any?] = [
            nil,
            "not base64!",
            Data(repeating: 7, count: 16).base64EncodedString(),
            42
        ]
        for key in badKeys {
            var info: [String: Any] = ["SUFeedURL": Self.feed]
            info["SUPublicEDKey"] = key
            #expect(!UpdaterConfiguration.isConfigured(info: info))
        }
    }

    @Test("a missing or non-HTTPS feed URL is not configured")
    func badFeeds() {
        #expect(!UpdaterConfiguration.isConfigured(info: ["SUPublicEDKey": Self.wellFormedKey]))
        #expect(!UpdaterConfiguration.isConfigured(info: [
            "SUFeedURL": "http://example.com/appcast.xml",
            "SUPublicEDKey": Self.wellFormedKey
        ]))
        #expect(!UpdaterConfiguration.isConfigured(info: nil))
    }

    @Test("the app's Info.plist has the updater settings and a placeholder or well-formed key")
    func committedInfoPlist() throws {
        let plistURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // AppCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // BiscottiKit
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // repo root
            .appendingPathComponent("App/Resources/Info.plist")
        let data = try Data(contentsOf: plistURL)
        let info = try #require(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        )
        #expect(info["SUFeedURL"] as? String == Self.feed)
        #expect(info["SUEnableAutomaticChecks"] as? Bool == true)
        #expect(info["SUScheduledCheckInterval"] as? Int == 86400)
        #expect(info["SUEnableSystemProfiling"] as? Bool == false)
        // A pasted key that is malformed would silently turn updates off.
        let key = info["SUPublicEDKey"] as? String
        #expect(key == UpdaterConfiguration.placeholderPublicKey || UpdaterConfiguration.isConfigured(info: info))
    }
}

@Suite("AppCore -- app updates start after onboarding")
@MainActor
struct AppCoreAppUpdatesTests {
    @Test("onLaunch during onboarding does not start the updater; completing onboarding does")
    func startsAfterOnboarding() async throws {
        let fix = try makeCoreFixture(useFakeScheduler: true, testName: "AppUpdates")
        defer { fix.cleanup() }
        let driver = FakeUpdateDriver()
        fix.core.appUpdates.attach(driver)

        await fix.core.onLaunch()
        #expect(driver.startCount == 0)

        await fix.core.completeOnboarding()
        #expect(driver.startCount == 1)
    }

    @Test("onLaunch after onboarding starts the updater")
    func startsOnLaunchWhenOnboarded() async throws {
        let fix = try makeCoreFixture(useFakeScheduler: true, testName: "AppUpdates")
        defer { fix.cleanup() }
        try await fix.store.updateSettings { $0.onboardingComplete = true }
        let driver = FakeUpdateDriver()
        fix.core.appUpdates.attach(driver)

        await fix.core.onLaunch()
        #expect(driver.startCount == 1)
    }
}
