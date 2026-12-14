import AppCore
import Foundation
import Sparkle

/// Sparkle glue: runs the standard updater and forwards its delegate
/// callbacks into `AppUpdates`, which drives the Settings row, the
/// Settings dot, and the "Check for Updates…" menu items.
///
/// Configuration lives in Info.plist (`SUFeedURL`, `SUPublicEDKey`,
/// daily automatic checks, system profiling off). Release steps:
/// `specs/releasing.md`.
@MainActor
final class SparkleUpdateDriver: NSObject, AppUpdateDriver, SPUUpdaterDelegate,
    @preconcurrency SPUStandardUserDriverDelegate
{
    private weak var updates: AppUpdates?
    private var controller: SPUStandardUpdaterController?

    /// Returns `nil` when Info.plist has no usable feed URL or EdDSA key
    /// (e.g. the placeholder key), so the app runs with updates off
    /// instead of Sparkle's "updater failed to start" alert.
    init?(updates: AppUpdates, info: [String: Any]? = Bundle.main.infoDictionary) {
        guard UpdaterConfiguration.isConfigured(info: info) else { return nil }
        self.updates = updates
        super.init()
        // Not started here: `AppUpdates.start()` starts it after onboarding.
        controller = SPUStandardUpdaterController(
            startingUpdater: false,
            updaterDelegate: self,
            userDriverDelegate: self
        )
    }

    // MARK: - AppUpdateDriver

    func start() {
        controller?.startUpdater()
    }

    func checkForUpdates() {
        controller?.checkForUpdates(nil)
    }

    var automaticallyChecksForUpdates: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set { controller?.updater.automaticallyChecksForUpdates = newValue }
    }

    // MARK: - SPUUpdaterDelegate

    func updater(_: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        updates?.didFindUpdate(version: item.displayVersionString)
    }

    func updaterDidNotFindUpdate(_: SPUUpdater) {
        updates?.didNotFindUpdate()
    }

    func updater(
        _: SPUUpdater,
        userDidMake choice: SPUUserUpdateChoice,
        forUpdate _: SUAppcastItem,
        state _: SPUUserUpdateState
    ) {
        if choice == .skip {
            updates?.didSkipUpdate()
        }
    }

    func updater(_: SPUUpdater, didAbortWithError error: any Error) {
        let nsError = error as NSError
        updates?.didAbort(errorDomain: nsError.domain, code: nsError.code)
    }

    // MARK: - SPUStandardUserDriverDelegate (gentle reminders)

    // Biscotti spends most of its life as a menu-bar (accessory) app, where
    // Sparkle warns unless gentle reminders are supported. Scheduled updates
    // found while the app is not in focus are not popped up over other apps;
    // the Settings dot (set from `didFindValidUpdate`) is the reminder, and
    // its "Update" button opens Sparkle's alert via `checkForUpdates()`.

    var supportsGentleScheduledUpdateReminders: Bool {
        true
    }

    func standardUserDriverShouldHandleShowingScheduledUpdate(
        _: SUAppcastItem,
        andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        immediateFocus
    }

    func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state _: SPUUserUpdateState
    ) {
        guard !handleShowingUpdate else { return }
        updates?.didFindUpdate(version: update.displayVersionString)
    }
}
