import AudioCapture
import Foundation
import MeetingCatalog
import Testing
@testable import MeetingDetection

private let safariID = "com.apple.Safari"
private let chromeID = "com.google.Chrome"
private let safari = DetectedApp(bundleID: safariID, displayName: "Safari")

private let browserCatalog = FakeMeetingCatalog(
    meetingBundleIDs: [safariID, "com.apple.WebKit.GPU", chromeID],
    parentMapping: ["com.apple.WebKit.GPU": safariID],
    displayNames: [safariID: "Safari", chromeID: "Google Chrome"]
)

private func safariMic(_ isOn: Bool) -> [AudioProcess] {
    [makeProcess(bundleID: "com.apple.WebKit.GPU", isRunningInput: isOn, isRunningOutput: true)]
}

/// The start/stop events of a call, leaving out the separate
/// "all mic users stopped" stream that drives auto-stop.
private func callEvents(_ events: [DetectionEvent]) -> [DetectionEvent] {
    events.filter { event in
        switch event {
        case .started, .stopped: true
        case .allMicUsersStopped, .micUsersResumed: false
        }
    }
}

// MARK: - Detector: meeting tab as an in-call signal

@Suite("MeetingDetection — meeting tab signal")
@MainActor
struct MeetingTabSignalTests {
    @Test("A browser with a meeting page open is detected without the mic")
    func tabAloneStarts() async {
        let source = FakeActivitySource()
        let detector = makeImmediateDetector(catalog: browserCatalog, source: source)
        let collector = EventCollector()
        collector.start(from: detector)
        detector.start()

        detector.setBrowsersWithMeetingTab([safariID])
        await collector.waitForEvents(count: 1)

        #expect(collector.events == [.started(app: safari)])
        detector.stop()
        collector.cancel()
    }

    @Test("Closing the meeting page ends the detection")
    func closingTabStops() async {
        let source = FakeActivitySource()
        let detector = makeImmediateDetector(catalog: browserCatalog, source: source)
        let collector = EventCollector()
        collector.start(from: detector)
        detector.start()

        detector.setBrowsersWithMeetingTab([safariID])
        await collector.waitForEvents(count: 1)
        detector.setBrowsersWithMeetingTab([])
        await collector.waitForEvents(count: 2)

        #expect(collector.events == [.started(app: safari), .stopped(app: safari)])
        detector.stop()
        collector.cancel()
    }

    @Test("A meeting page plus the mic is one meeting, not two")
    func tabAndMicStartOnce() async {
        let source = FakeActivitySource()
        let detector = makeImmediateDetector(catalog: browserCatalog, source: source)
        let collector = EventCollector()
        collector.start(from: detector)
        detector.start()

        detector.setBrowsersWithMeetingTab([safariID])
        await collector.waitForEvents(count: 1)
        source.emit(safariMic(true))
        await collector.settle()

        #expect(collector.events == [.started(app: safari)])
        detector.stop()
        collector.cancel()
    }

    @Test("Muting does not end a meeting whose page is still open")
    func mutingKeepsMeeting() async {
        let source = FakeActivitySource()
        let detector = makeImmediateDetector(catalog: browserCatalog, source: source)
        let collector = EventCollector()
        collector.start(from: detector)
        detector.start()

        source.emit(safariMic(true))
        await collector.waitForEvents(count: 1)
        detector.setBrowsersWithMeetingTab([safariID])
        source.emit(safariMic(false))
        await collector.settle()

        #expect(callEvents(collector.events) == [.started(app: safari)])
        #expect(detector.hasBrowserWithMeetingTab)
        detector.stop()
        collector.cancel()
    }

    @Test("The mic keeps a meeting going after its page is gone")
    func micKeepsMeetingAfterTabCloses() async {
        let source = FakeActivitySource()
        let detector = makeImmediateDetector(catalog: browserCatalog, source: source)
        let collector = EventCollector()
        collector.start(from: detector)
        detector.start()

        source.emit(safariMic(true))
        detector.setBrowsersWithMeetingTab([safariID])
        await collector.waitForEvents(count: 1)
        detector.setBrowsersWithMeetingTab([])
        await collector.settle()

        #expect(collector.events == [.started(app: safari)])
        detector.stop()
        collector.cancel()
    }

    @Test("A page that closes before the start debounce never notifies")
    func briefTabDoesNotStart() async {
        let source = FakeActivitySource()
        let detector = makeNeverDetector(catalog: browserCatalog, source: source)
        let collector = EventCollector()
        collector.start(from: detector)
        detector.start()

        detector.setBrowsersWithMeetingTab([safariID])
        detector.setBrowsersWithMeetingTab([])
        await collector.settle()

        #expect(collector.events.isEmpty)
        detector.stop()
        collector.cancel()
    }

    @Test("The signal is ignored until the detector is started")
    func ignoredBeforeStart() async {
        let source = FakeActivitySource()
        let detector = makeImmediateDetector(catalog: browserCatalog, source: source)
        let collector = EventCollector()
        collector.start(from: detector)

        detector.setBrowsersWithMeetingTab([safariID])
        await collector.settle()

        #expect(collector.events.isEmpty)
        collector.cancel()
    }
}

// MARK: - Monitor

/// Answers tab reads from a script the test controls.
private final class FakeTabReader: BrowserTabReading, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [String: BrowserTabsResult] = [:]
    private var asked: [String] = []

    func set(_ result: BrowserTabsResult, for browser: String) {
        lock.withLock { answers[browser] = result }
    }

    var askedBrowsers: [String] {
        lock.withLock { asked }
    }

    func openTabs(inBrowser bundleID: String) async -> BrowserTabsResult {
        lock.withLock {
            asked.append(bundleID)
            return answers[bundleID] ?? .tabs([])
        }
    }
}

@MainActor
private struct MonitorFixture {
    let reader = FakeTabReader()
    let source = FakeActivitySource()
    let detector: MeetingDetector
    let collector = EventCollector()
    let monitor: BrowserMeetingTabMonitor

    init() {
        detector = makeImmediateDetector(catalog: browserCatalog, source: source)
        // NeverClock: the polling loop scans once and then parks, so each
        // test steps the monitor itself with `scanOnce()`.
        monitor = BrowserMeetingTabMonitor(
            detector: detector,
            reader: reader,
            catalog: BundledMeetingCatalog(),
            browsers: [safariID, chromeID],
            clock: AnyClock(NeverClock())
        )
        collector.start(from: detector)
        detector.start()
    }

    func tearDown() {
        monitor.setEnabled(false)
        detector.stop()
        collector.cancel()
    }
}

private let meetPage = "https://meet.google.com/abc-defg-hij"

/// A reader whose first read parks until the test releases it, to model a
/// scan that is still in flight when monitoring changes.
private final class GatedTabReader: BrowserTabReading, @unchecked Sendable {
    private let lock = NSLock()
    private var gate: CheckedContinuation<Void, Never>?
    private var parkedOnce = false
    private var asked: [String] = []
    private let answer: BrowserTabsResult

    init(answer: BrowserTabsResult) {
        self.answer = answer
    }

    var askedBrowsers: [String] {
        lock.withLock { asked }
    }

    var isParked: Bool {
        lock.withLock { gate != nil }
    }

    func release() {
        lock.withLock { gate.take() }?.resume()
    }

    func openTabs(inBrowser bundleID: String) async -> BrowserTabsResult {
        let shouldPark = lock.withLock {
            asked.append(bundleID)
            if parkedOnce { return false }
            parkedOnce = true
            return true
        }
        if shouldPark {
            await withCheckedContinuation { continuation in
                lock.withLock { gate = continuation }
            }
        }
        return answer
    }
}

@Suite("BrowserMeetingTabMonitor — scans in flight")
@MainActor
struct StaleScanTests {
    private struct Rig {
        let monitor: BrowserMeetingTabMonitor
        let detector: MeetingDetector
        let collector: EventCollector
    }

    private func makeRig(reader: GatedTabReader) -> Rig {
        let detector = makeImmediateDetector(catalog: browserCatalog, source: FakeActivitySource())
        let monitor = BrowserMeetingTabMonitor(
            detector: detector,
            reader: reader,
            catalog: BundledMeetingCatalog(),
            browsers: [safariID, chromeID],
            clock: AnyClock(NeverClock())
        )
        let collector = EventCollector()
        collector.start(from: detector)
        detector.start()
        return Rig(monitor: monitor, detector: detector, collector: collector)
    }

    private func waitUntilParked(_ reader: GatedTabReader) async {
        for _ in 0 ..< 500 where !reader.isParked {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test("A scan that outlives monitoring reads no further browser and reports nothing")
    func scanStoppedByDisable() async {
        let reader = GatedTabReader(answer: .tabs([meetPage]))
        let rig = makeRig(reader: reader)
        let (monitor, detector, collector) = (rig.monitor, rig.detector, rig.collector)

        monitor.setEnabled(true)
        await waitUntilParked(reader)
        monitor.setEnabled(false)
        reader.release()
        await collector.settle()

        #expect(reader.askedBrowsers == [safariID])
        #expect(collector.events.isEmpty)
        #expect(!detector.hasBrowserWithMeetingTab)
        detector.stop()
        collector.cancel()
    }

    @Test("A scan from an earlier session is dropped after monitoring is turned back on")
    func scanFromOldSessionDropped() async {
        let reader = GatedTabReader(answer: .tabs([meetPage]))
        let rig = makeRig(reader: reader)
        let (monitor, detector, collector) = (rig.monitor, rig.detector, rig.collector)

        monitor.setEnabled(true)
        await waitUntilParked(reader)
        let askedBeforeToggle = reader.askedBrowsers.count
        monitor.setEnabled(false)
        monitor.setEnabled(true)
        // The new session scans both browsers (its reads are not gated).
        for _ in 0 ..< 500 where reader.askedBrowsers.count < askedBeforeToggle + 2 {
            try? await Task.sleep(for: .milliseconds(5))
        }
        let askedByNewSession = reader.askedBrowsers.count

        reader.release()
        await collector.settle()

        // The released scan stopped at its first read: nothing more asked.
        #expect(reader.askedBrowsers.count == askedByNewSession)
        monitor.setEnabled(false)
        detector.stop()
        collector.cancel()
    }
}

@Suite("BrowserMeetingTabMonitor")
@MainActor
struct BrowserMeetingTabMonitorTests {
    @Test("A Google Meet tab is reported to the detector")
    func meetTabDetected() async {
        let fix = MonitorFixture()
        fix.reader.set(.tabs(["https://example.com/", meetPage]), for: safariID)
        fix.monitor.setEnabled(true)

        await fix.monitor.scanOnce()
        await fix.collector.waitForEvents(count: 1)

        #expect(fix.collector.events == [.started(app: safari)])
        fix.tearDown()
    }

    @Test("Ordinary pages, and the Meet home page, are not meetings")
    func ordinaryTabsIgnored() async {
        let fix = MonitorFixture()
        fix.reader.set(
            .tabs(["https://example.com/", "https://meet.google.com/", "https://meet.google.com/landing"]),
            for: safariID
        )
        fix.monitor.setEnabled(true)

        await fix.monitor.scanOnce()
        await fix.collector.settle()

        #expect(fix.collector.events.isEmpty)
        fix.tearDown()
    }

    @Test("A meeting link inside another page's address is not a meeting")
    func embeddedLinkIgnored() async {
        let fix = MonitorFixture()
        fix.reader.set(
            .tabs([
                "https://www.google.com/search?q=https://meet.google.com/abc-defg-hij",
                "https://example.com/redirect?next=https%3A%2F%2Fmeet.google.com%2Fabc-defg-hij",
                "https://example.com/?u=https://meet.google.com/abc-defg-hij",
                "https://example.com/#https://zoom.us/j/123456789",
                "view-source:https://meet.google.com/abc-defg-hij"
            ]),
            for: safariID
        )
        fix.monitor.setEnabled(true)

        await fix.monitor.scanOnce()
        await fix.collector.settle()

        #expect(fix.collector.events.isEmpty)
        fix.tearDown()
    }

    @Test("A meeting page with extra parameters is still a meeting")
    func meetingPageWithQuery() async {
        let fix = MonitorFixture()
        fix.reader.set(.tabs(["HTTPS://Meet.Google.com/abc-defg-hij?authuser=0&hs=179"]), for: safariID)
        fix.monitor.setEnabled(true)

        await fix.monitor.scanOnce()
        await fix.collector.waitForEvents(count: 1)

        #expect(fix.collector.events == [.started(app: safari)])
        fix.tearDown()
    }

    @Test("Every supported browser is asked")
    func asksEachBrowser() async {
        let fix = MonitorFixture()
        fix.monitor.setEnabled(true)

        await fix.monitor.scanOnce()

        #expect(Set(fix.reader.askedBrowsers) == [safariID, chromeID])
        fix.tearDown()
    }

    @Test("Closing the tab ends the detection")
    func closedTabStops() async {
        let fix = MonitorFixture()
        fix.reader.set(.tabs([meetPage]), for: safariID)
        fix.monitor.setEnabled(true)
        await fix.monitor.scanOnce()
        await fix.collector.waitForEvents(count: 1)

        fix.reader.set(.tabs([]), for: safariID)
        await fix.monitor.scanOnce()
        await fix.collector.waitForEvents(count: 2)

        #expect(fix.collector.events == [.started(app: safari), .stopped(app: safari)])
        fix.tearDown()
    }

    @Test("A failed read keeps the previous answer")
    func unavailableKeepsPrevious() async {
        let fix = MonitorFixture()
        fix.reader.set(.tabs([meetPage]), for: safariID)
        fix.monitor.setEnabled(true)
        await fix.monitor.scanOnce()
        await fix.collector.waitForEvents(count: 1)

        fix.reader.set(.unavailable, for: safariID)
        await fix.monitor.scanOnce()
        await fix.collector.settle()

        #expect(fix.collector.events == [.started(app: safari)])
        fix.tearDown()
    }

    @Test("A browser that stays unreadable stops holding its meeting open")
    func persistentFailureClearsSignal() async {
        let fix = MonitorFixture()
        fix.reader.set(.tabs([meetPage]), for: safariID)
        fix.monitor.setEnabled(true)
        await fix.monitor.scanOnce()
        await fix.collector.waitForEvents(count: 1)

        fix.reader.set(.unavailable, for: safariID)
        for _ in 1 ..< BrowserMeetingTabMonitor.maxConsecutiveFailures {
            await fix.monitor.scanOnce()
        }
        await fix.collector.settle()
        #expect(fix.collector.events == [.started(app: safari)])

        await fix.monitor.scanOnce()
        await fix.collector.waitForEvents(count: 2)

        #expect(fix.collector.events == [.started(app: safari), .stopped(app: safari)])
        fix.tearDown()
    }

    @Test("A successful read resets the failure count")
    func successResetsFailures() async {
        let fix = MonitorFixture()
        fix.reader.set(.tabs([meetPage]), for: safariID)
        fix.monitor.setEnabled(true)
        await fix.monitor.scanOnce()
        await fix.collector.waitForEvents(count: 1)

        for _ in 0 ..< 4 {
            fix.reader.set(.unavailable, for: safariID)
            for _ in 1 ..< BrowserMeetingTabMonitor.maxConsecutiveFailures {
                await fix.monitor.scanOnce()
            }
            fix.reader.set(.tabs([meetPage]), for: safariID)
            await fix.monitor.scanOnce()
        }
        await fix.collector.settle()

        #expect(fix.collector.events == [.started(app: safari)])
        fix.tearDown()
    }

    @Test("A browser that never answers is not a meeting")
    func unavailableFromTheStart() async {
        let fix = MonitorFixture()
        fix.reader.set(.unavailable, for: safariID)
        fix.monitor.setEnabled(true)

        await fix.monitor.scanOnce()
        await fix.collector.settle()

        #expect(fix.collector.events.isEmpty)
        fix.tearDown()
    }

    @Test("Turning the monitor off drops the signal")
    func disablingDropsSignal() async {
        let fix = MonitorFixture()
        fix.reader.set(.tabs([meetPage]), for: safariID)
        fix.monitor.setEnabled(true)
        await fix.monitor.scanOnce()
        await fix.collector.waitForEvents(count: 1)

        fix.monitor.setEnabled(false)
        await fix.collector.waitForEvents(count: 2)

        #expect(!fix.monitor.isEnabled)
        #expect(fix.collector.events == [.started(app: safari), .stopped(app: safari)])
        fix.detector.stop()
        fix.collector.cancel()
    }

    @Test("A scan while the monitor is off changes nothing")
    func scanWhileDisabledIsInert() async {
        let fix = MonitorFixture()
        fix.reader.set(.tabs([meetPage]), for: safariID)

        await fix.monitor.scanOnce()
        await fix.collector.settle()

        #expect(fix.collector.events.isEmpty)
        fix.tearDown()
    }
}

// MARK: - AppleScript reader helpers

@Suite("AppleScriptBrowserTabReader")
struct AppleScriptBrowserTabReaderTests {
    @Test("Only bundle-ID characters are accepted")
    func bundleIDValidation() {
        #expect(AppleScriptBrowserTabReader.isBundleID("com.apple.Safari"))
        #expect(AppleScriptBrowserTabReader.isBundleID("com.electron.8x8---virtual-office"))
        #expect(!AppleScriptBrowserTabReader.isBundleID(""))
        #expect(!AppleScriptBrowserTabReader.isBundleID("com.apple.Safari\" to quit"))
        #expect(!AppleScriptBrowserTabReader.isBundleID("com.apple Safari"))
        #expect(!AppleScriptBrowserTabReader.isBundleID("com.apple.Safari\n"))
    }

    @Test("A bundle ID that is not one is refused without running a script")
    func invalidBundleIDIsUnavailable() async {
        let reader = AppleScriptBrowserTabReader()
        #expect(await reader.openTabs(inBrowser: "x\" to quit") == .unavailable)
    }

    @Test("A browser that is not running has no tabs")
    func notRunningHasNoTabs() async {
        let reader = AppleScriptBrowserTabReader()
        #expect(await reader.openTabs(inBrowser: "com.example.not-installed-browser") == .tabs([]))
    }

    @Test("The script addresses the browser by bundle ID")
    func scriptTargetsBundleID() {
        let script = AppleScriptBrowserTabReader.script(forBrowser: "com.apple.Safari")
        #expect(script.contains("tell application id \"com.apple.Safari\""))
        #expect(script.contains("if application id \"com.apple.Safari\" is running then"))
    }

    @Test("Output is split into one address per line")
    func parsesOutput() {
        let output = "https://example.com/a,b\n\n  https://meet.google.com/abc-defg-hij \nmissing value\n"
        #expect(AppleScriptBrowserTabReader.addresses(inOutput: output) == [
            "https://example.com/a,b",
            "https://meet.google.com/abc-defg-hij"
        ])
        #expect(AppleScriptBrowserTabReader.addresses(inOutput: "").isEmpty)
    }
}

@Suite("BrowserMeetingTabMonitor — supported browsers")
struct SupportedBrowsersTests {
    @Test("Every scriptable browser is on the detector's watchlist")
    func supportedBrowsersAreMeetingApps() {
        let catalog = BundledMeetingCatalog()
        for browser in BrowserMeetingTabMonitor.supportedBrowsers {
            #expect(catalog.isMeetingApp(bundleID: browser), "\(browser) is not in the catalog")
            #expect(catalog.displayName(forBundleID: browser) != nil)
            #expect(AppleScriptBrowserTabReader.isBundleID(browser))
        }
    }

    @Test("Firefox is detected by the mic only")
    func firefoxIsNotScripted() {
        #expect(!BrowserMeetingTabMonitor.supportedBrowsers.contains("org.mozilla.firefox"))
    }
}
