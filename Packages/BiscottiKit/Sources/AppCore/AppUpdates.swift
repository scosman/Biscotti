import Foundation

/// What the user sees about app updates: the Settings row text and the
/// update-available dot on the Settings sidebar item.
public enum UpdateStatus: Sendable, Equatable {
    /// No check has finished this session.
    case idle

    /// The last check found nothing newer than the running version.
    case upToDate

    /// A newer release is available. `version` is its display version.
    case updateAvailable(version: String)

    /// The last check failed (offline, bad feed, bad signature, ...).
    case failed

    /// Whether a newer release is on offer.
    public var isUpdateAvailable: Bool {
        if case .updateAvailable = self { return true }
        return false
    }
}

/// The updater the app plugs in (Sparkle, in the app target). It owns
/// the network checks and the download / install UI; `AppUpdates` only
/// tells it when to start and when the user asked for a check.
@MainActor
public protocol AppUpdateDriver: AnyObject {
    /// Starts scheduled background checks. Called at most once.
    func start()

    /// Runs a user-initiated check and shows the updater's own UI for it.
    func checkForUpdates()

    /// Whether the updater checks on its schedule. The updater persists
    /// this itself.
    var automaticallyChecksForUpdates: Bool { get set }
}

/// App-update state for the UI, fed by an `AppUpdateDriver`.
///
/// The driver is attached by the app after `AppCore` is built, because
/// its updater delegate reports back into this model. Without a driver
/// (tests, previews, a build with no signing key) every action is a
/// no-op and the UI hides its update controls.
///
/// **Privacy:** the updater fetches the appcast and the DMG from
/// github.com (release assets, served from GitHub's download hosts).
/// System profiling is off, no server of ours is involved, and we
/// collect nothing.
@MainActor @Observable
public final class AppUpdates {
    /// The result of the last check. The UI binds to this.
    public private(set) var status: UpdateStatus = .idle

    /// Mirrors the driver's automatic-check setting.
    public private(set) var automaticChecksEnabled = false

    /// The running app's version for display (e.g. `"v1.2.0"`), or `nil`
    /// when the bundle has no parseable version.
    public let currentVersionDisplay: String?

    private var driver: (any AppUpdateDriver)?
    @ObservationIgnored private var startRequested = false
    @ObservationIgnored private var driverStarted = false

    /// - Parameter currentVersion: The marketing version. Defaults to
    ///   `CFBundleShortVersionString` from the main bundle.
    public init(
        currentVersion: String? = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
    ) {
        currentVersionDisplay = currentVersion
            .flatMap { SemanticVersion($0) }?
            .displayString
    }

    // MARK: - Wiring

    /// Whether an updater is attached. The UI hides update controls
    /// when it is not.
    public var isUpdaterAvailable: Bool {
        driver != nil
    }

    /// Plugs in the updater. Starts it right away if `start()` was
    /// already requested.
    public func attach(_ driver: any AppUpdateDriver) {
        self.driver = driver
        automaticChecksEnabled = driver.automaticallyChecksForUpdates
        startDriverIfRequested()
    }

    /// Starts scheduled checks. `AppCore` calls this once onboarding is
    /// done, so no update alert interrupts onboarding. Idempotent.
    public func start() {
        startRequested = true
        startDriverIfRequested()
    }

    // MARK: - User actions

    /// User-initiated check. The updater shows its own progress, "up to
    /// date", and install UI. Starts the updater first if needed (the
    /// user asked, so onboarding is no reason to wait).
    public func checkForUpdates() {
        guard let driver else { return }
        startRequested = true
        startDriverIfRequested()
        driver.checkForUpdates()
    }

    /// Turns scheduled checks on or off.
    public func setAutomaticChecksEnabled(_ enabled: Bool) {
        guard let driver else { return }
        driver.automaticallyChecksForUpdates = enabled
        automaticChecksEnabled = enabled
    }

    // MARK: - Updater events (forwarded by the app's updater delegate)

    /// The updater found a newer valid release. `version` is its
    /// marketing version, shown in the same `v1.2.3` form as ours.
    public func didFindUpdate(version: String) {
        let display = SemanticVersion(version)?.displayString ?? version
        status = .updateAvailable(version: display)
    }

    /// The updater finished a check with nothing newer to offer.
    public func didNotFindUpdate() {
        status = .upToDate
    }

    /// The user chose "Skip This Version": the updater won't offer it
    /// again unless they check by hand, so stop showing the dot.
    public func didSkipUpdate() {
        status = .upToDate
    }

    /// The updater aborted a check or an update.
    ///
    /// Sparkle reports "no update found" through this path too
    /// (`SUNoUpdateError`), so that maps to up to date. Any other abort
    /// while an update is known (download failed, install cancelled)
    /// keeps the update on offer, since the user can retry it. Otherwise
    /// the check failed.
    public func didAbort(errorDomain: String, code: Int) {
        if UpdaterErrorCodes.isNoUpdateFound(domain: errorDomain, code: code) {
            status = .upToDate
            return
        }
        if case .updateAvailable = status { return }
        status = .failed
    }

    // MARK: - Derived state

    /// Whether an update is available (drives the Settings sidebar dot).
    public var isUpdateAvailable: Bool {
        status.isUpdateAvailable
    }

    // MARK: - Private

    private func startDriverIfRequested() {
        guard startRequested, !driverStarted, let driver else { return }
        driverStarted = true
        driver.start()
    }
}

/// Sparkle's error identifiers that `AppUpdates` interprets. Mirrored
/// here (from Sparkle's `SUErrors.h`) so AppCore needs no Sparkle import.
public enum UpdaterErrorCodes {
    /// `SUSparkleErrorDomain`.
    public static let sparkleDomain = "SUSparkleErrorDomain"

    /// `SUNoUpdateError`: the check found nothing newer.
    public static let noUpdate = 1001

    static func isNoUpdateFound(domain: String, code: Int) -> Bool {
        domain == sparkleDomain && code == noUpdate
    }
}

/// Validates the updater configuration in the app's Info.plist, so a
/// build without a real signing key runs with updates off instead of
/// showing Sparkle's "updater failed to start" alert.
public enum UpdaterConfiguration {
    /// The `SUPublicEDKey` value committed until the maintainer pastes
    /// the real key from Sparkle's `generate_keys`.
    public static let placeholderPublicKey = "REPLACE_WITH_SPARKLE_PUBLIC_ED_KEY"

    /// Whether `info` has a feed URL and a real EdDSA public key (base64
    /// of the 32-byte Ed25519 key, not the placeholder).
    public static func isConfigured(info: [String: Any]?) -> Bool {
        guard let info,
              let feed = info["SUFeedURL"] as? String,
              let feedURL = URL(string: feed),
              feedURL.scheme == "https",
              let key = info["SUPublicEDKey"] as? String,
              key != placeholderPublicKey,
              let keyData = Data(base64Encoded: key)
        else { return false }
        return keyData.count == 32
    }
}
