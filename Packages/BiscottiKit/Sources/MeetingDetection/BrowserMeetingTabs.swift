import MeetingCatalog

/// What a browser reports about its open tabs.
public enum BrowserTabsResult: Sendable, Equatable {
    /// The addresses of the open tabs. Empty when the browser is not running
    /// or has no tabs.
    case tabs([String])

    /// The tabs could not be read (permission not granted, the browser did
    /// not answer). The previous answer for that browser stays in force.
    case unavailable
}

/// Reads the addresses of a browser's open tabs. The live implementation
/// asks the browser through Apple Events; tests inject a fake.
public protocol BrowserTabReading: Sendable {
    /// Must not launch the browser: one that is not running has no tabs.
    func openTabs(inBrowser bundleID: String) async -> BrowserTabsResult
}

/// Turns the browser-tab signal on and off. `AppCore` drives it from the
/// user's setting.
@MainActor
public protocol MeetingTabMonitoring: AnyObject {
    func setEnabled(_ enabled: Bool)
}

/// While enabled, looks every few seconds for a meeting page among the open
/// tabs of the supported browsers and tells the `MeetingDetector`, so a
/// meeting joined with the microphone muted is still detected.
///
/// Tab addresses are compared against the catalog's conference-link patterns
/// and then discarded: only "this browser has a meeting page open" is kept.
@MainActor
public final class BrowserMeetingTabMonitor: MeetingTabMonitoring {
    /// Browsers the monitor can ask for their tabs: Safari and the
    /// Chromium-based browsers, which all answer `URL of tabs of windows`.
    /// All are on the detector's watchlist. Firefox is not here: it has no
    /// scripting interface for tabs, so it is detected by the mic alone.
    public nonisolated static let supportedBrowsers = [
        "com.apple.Safari",
        "com.google.Chrome",
        "company.thebrowser.Browser",
        "com.brave.Browser",
        "com.microsoft.edgemac",
        "com.vivaldi.Vivaldi",
        "com.operasoftware.Opera",
        "org.chromium.Chromium",
        "ai.perplexity.comet"
    ]

    public nonisolated static let defaultInterval: Duration = .seconds(5)

    /// How many reads in a row may fail before a browser's meeting page is
    /// no longer assumed to be open. One failed read must not look like the
    /// meeting ending, but a browser that stays unreadable (permission
    /// revoked, not answering) must not hold a meeting open forever.
    public nonisolated static let maxConsecutiveFailures = 3

    private let detector: MeetingDetector
    private let reader: any BrowserTabReading
    private let catalog: any MeetingCatalog
    private let browsers: [String]
    private let clock: AnyClock
    private let interval: Duration

    private var pollTask: Task<Void, Never>?

    /// Last known answer per browser: whether it has a meeting page open.
    private var hasMeetingTab: [String: Bool] = [:]

    /// Reads that failed in a row, per browser.
    private var consecutiveFailures: [String: Int] = [:]

    /// Bumped each time monitoring starts or stops, so a scan can tell that
    /// it outlived the session it belongs to.
    private var session = 0

    public init(
        detector: MeetingDetector,
        reader: any BrowserTabReading,
        catalog: any MeetingCatalog,
        browsers: [String] = BrowserMeetingTabMonitor.supportedBrowsers,
        clock: AnyClock = AnyClock(ContinuousClock()),
        interval: Duration = BrowserMeetingTabMonitor.defaultInterval
    ) {
        self.detector = detector
        self.reader = reader
        self.catalog = catalog
        self.browsers = browsers
        self.clock = clock
        self.interval = interval
    }

    public var isEnabled: Bool {
        pollTask != nil
    }

    public func setEnabled(_ enabled: Bool) {
        if enabled {
            start()
        } else {
            stop()
        }
    }

    /// Reads every supported browser once and updates the detector. Called
    /// by the polling loop; public so tests can step it.
    ///
    /// A scan belongs to the monitoring session it started in. If monitoring
    /// is turned off (or off and on again) while a read is in flight, the
    /// scan stops there: it reads no further browser and its results are
    /// dropped.
    public func scanOnce() async {
        let scanSession = session
        for browser in browsers {
            guard isCurrent(scanSession) else { return }
            let result = await reader.openTabs(inBrowser: browser)
            guard isCurrent(scanSession) else { return }

            switch result {
            case let .tabs(addresses):
                consecutiveFailures[browser] = 0
                hasMeetingTab[browser] = addresses.contains {
                    catalog.isConferencePage(address: $0)
                }
            case .unavailable:
                // Keep the previous answer for a few reads, then give up on
                // it (see `maxConsecutiveFailures`).
                let failures = consecutiveFailures[browser, default: 0] + 1
                consecutiveFailures[browser] = failures
                if failures >= Self.maxConsecutiveFailures {
                    hasMeetingTab[browser] = false
                }
            }
        }
        detector.setBrowsersWithMeetingTab(
            Set(hasMeetingTab.filter(\.value).keys)
        )
    }

    private func isCurrent(_ scanSession: Int) -> Bool {
        isEnabled && scanSession == session
    }

    private func start() {
        guard pollTask == nil else { return }
        session += 1
        let clock = clock
        let interval = interval
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.scanOnce()
                do {
                    try await clock.sleep(for: interval)
                } catch {
                    return
                }
            }
        }
    }

    private func stop() {
        guard pollTask != nil else { return }
        session += 1
        pollTask?.cancel()
        pollTask = nil
        hasMeetingTab.removeAll()
        consecutiveFailures.removeAll()
        detector.setBrowsersWithMeetingTab([])
    }
}
