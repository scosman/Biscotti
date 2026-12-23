import BiscottiTestSupport
import DataStore
import Foundation
import MeetingDetection
import Testing
@testable import AppCore

/// Records what AppCore asks of the browser-tab monitor.
@MainActor
private final class FakeMeetingTabMonitor: MeetingTabMonitoring {
    private(set) var calls: [Bool] = []

    var isEnabled: Bool {
        calls.last ?? false
    }

    func setEnabled(_ enabled: Bool) {
        calls.append(enabled)
    }
}

/// A monitor that, like the real one, drops every meeting page from the
/// detector when it is turned off.
@MainActor
private final class DetectorBackedMonitor: MeetingTabMonitoring {
    private let detector: MeetingDetector

    init(detector: MeetingDetector) {
        self.detector = detector
    }

    func setEnabled(_ enabled: Bool) {
        if !enabled {
            detector.setBrowsersWithMeetingTab([])
        }
    }
}

@Suite("AppCore -- browser tab detection setting")
struct MeetingTabSettingTests {
    @Test("browser tabs are not read by default")
    @MainActor
    func offByDefault() async throws {
        let fix = try makeCoreFixture(testName: "TabsDefault")
        defer { fix.cleanup() }
        let monitor = FakeMeetingTabMonitor()
        fix.core.meetingTabMonitor = monitor
        try await fix.store.updateSettings { $0.onboardingComplete = true }

        await fix.core.onLaunch()

        #expect(!monitor.isEnabled)
    }

    @Test("the stored setting turns tab reading on at launch")
    @MainActor
    func storedSettingEnables() async throws {
        let fix = try makeCoreFixture(testName: "TabsStored")
        defer { fix.cleanup() }
        let monitor = FakeMeetingTabMonitor()
        fix.core.meetingTabMonitor = monitor
        try await fix.store.updateSettings { settings in
            settings.onboardingComplete = true
            settings.detectMeetingTabs = true
        }

        await fix.core.onLaunch()

        #expect(monitor.isEnabled)
    }

    @Test("tab reading stays off while Monitor for Meetings is off")
    @MainActor
    func requiresMonitorForMeetings() async throws {
        let fix = try makeCoreFixture(testName: "TabsNeedMonitor")
        defer { fix.cleanup() }
        let monitor = FakeMeetingTabMonitor()
        fix.core.meetingTabMonitor = monitor
        try await fix.store.updateSettings { settings in
            settings.onboardingComplete = true
            settings.detectMeetingTabs = true
            settings.monitorForMeetings = false
        }

        await fix.core.onLaunch()

        #expect(!monitor.isEnabled)
    }

    @Test("toggling the setting applies without a relaunch")
    @MainActor
    func toggleAppliesLive() async throws {
        let fix = try makeCoreFixture(testName: "TabsLive")
        defer { fix.cleanup() }
        let monitor = FakeMeetingTabMonitor()
        fix.core.meetingTabMonitor = monitor
        try await fix.store.updateSettings { $0.onboardingComplete = true }
        await fix.core.onLaunch()

        try await fix.store.updateSettings { $0.detectMeetingTabs = true }
        NotificationCenter.default.post(name: .detectMeetingTabsDidChange, object: nil)
        try await pollUntil { monitor.isEnabled }
        #expect(monitor.isEnabled)

        try await fix.store.updateSettings { $0.monitorForMeetings = false }
        NotificationCenter.default.post(name: .monitorForMeetingsDidChange, object: nil)
        try await pollUntil { !monitor.isEnabled }

        #expect(!monitor.isEnabled)
    }
}

@Suite("AppCore -- auto-stop with a meeting page open")
struct MeetingTabAutoStopTests {
    private static let safari = "com.apple.Safari"

    /// Launches, detects Safari on the mic, and starts recording.
    @MainActor
    private func startRecordingSafariMeeting(_ fix: CoreFixture) async throws {
        try await fix.store.updateSettings { $0.onboardingComplete = true }
        await fix.core.onLaunch()
        fix.fakeActivitySource.emit([
            makeAudioProcess(bundleID: "com.apple.WebKit.GPU", input: true, output: true)
        ])
        try await pollUntil { fix.core.runState == .detectedPending }
        await fix.core.recordDetectedEvent(eventKey: nil)
        guard case .recording = fix.core.runState else {
            Issue.record("Expected recording state")
            return
        }
    }

    @MainActor
    private func muteSafari(_ fix: CoreFixture) {
        fix.fakeActivitySource.emit([
            makeAudioProcess(bundleID: "com.apple.WebKit.GPU", input: false, output: true)
        ])
    }

    @Test("muting with the meeting page open does not start the countdown")
    @MainActor
    func mutingDefersCountdown() async throws {
        let fix = try makeCoreFixture(
            useFakeScheduler: true, useImmediateDetectorClock: true, testName: "TabMute"
        )
        defer { fix.cleanup() }
        try await startRecordingSafariMeeting(fix)
        fix.detector.setBrowsersWithMeetingTab([Self.safari])

        muteSafari(fix)
        try await Task.sleep(for: .milliseconds(200))

        #expect(fix.core.autoStop == nil)
        #expect(fix.core.recording.state.isRecording)
    }

    @Test("closing the meeting page starts the deferred countdown")
    @MainActor
    func closingPageStartsCountdown() async throws {
        let fix = try makeCoreFixture(
            useFakeScheduler: true, useImmediateDetectorClock: true, testName: "TabClose"
        )
        defer { fix.cleanup() }
        try await startRecordingSafariMeeting(fix)
        fix.detector.setBrowsersWithMeetingTab([Self.safari])
        muteSafari(fix)
        try await Task.sleep(for: .milliseconds(200))
        #expect(fix.core.autoStop == nil)

        fix.detector.setBrowsersWithMeetingTab([])
        try await pollUntil { fix.core.autoStop != nil }

        #expect(fix.core.autoStop?.total == 10)
    }

    @Test("unmuting before the page closes cancels the deferral")
    @MainActor
    func unmutingClearsDeferral() async throws {
        let fix = try makeCoreFixture(
            useFakeScheduler: true, useImmediateDetectorClock: true, testName: "TabUnmute"
        )
        defer { fix.cleanup() }
        try await startRecordingSafariMeeting(fix)
        fix.detector.setBrowsersWithMeetingTab([Self.safari])
        muteSafari(fix)
        try await Task.sleep(for: .milliseconds(200))

        // Back on the mic, then the page closes while still talking.
        fix.fakeActivitySource.emit([
            makeAudioProcess(bundleID: "com.apple.WebKit.GPU", input: true, output: true)
        ])
        try await Task.sleep(for: .milliseconds(200))
        fix.detector.setBrowsersWithMeetingTab([])
        try await Task.sleep(for: .milliseconds(200))

        #expect(fix.core.autoStop == nil)
        #expect(fix.core.recording.state.isRecording)
    }

    @Test("a recording started while muted stops when the meeting page closes")
    @MainActor
    func mutedRecordingStopsWhenPageCloses() async throws {
        let fix = try makeCoreFixture(
            useFakeScheduler: true, useImmediateDetectorClock: true, testName: "TabOnly"
        )
        defer { fix.cleanup() }
        try await fix.store.updateSettings { $0.onboardingComplete = true }
        await fix.core.onLaunch()

        // Detected by the page alone: nobody ever takes the mic.
        fix.detector.setBrowsersWithMeetingTab([Self.safari])
        try await pollUntil { fix.core.runState == .detectedPending }
        await fix.core.recordDetectedEvent(eventKey: nil)
        guard case .recording = fix.core.runState else {
            Issue.record("Expected recording state")
            return
        }
        #expect(fix.core.autoStop == nil)

        fix.detector.setBrowsersWithMeetingTab([])
        try await pollUntil { fix.core.autoStop != nil }

        #expect(fix.core.autoStop?.total == 10)
    }

    @Test("a meeting page that comes back cancels the countdown")
    @MainActor
    func returningPageCancelsCountdown() async throws {
        let fix = try makeCoreFixture(
            useFakeScheduler: true, useImmediateDetectorClock: true, testName: "TabReturn"
        )
        defer { fix.cleanup() }
        try await startRecordingSafariMeeting(fix)
        fix.detector.setBrowsersWithMeetingTab([Self.safari])
        muteSafari(fix)
        try await Task.sleep(for: .milliseconds(200))
        fix.detector.setBrowsersWithMeetingTab([])
        try await pollUntil { fix.core.autoStop != nil }
        #expect(fix.core.autoStop != nil)

        fix.detector.setBrowsersWithMeetingTab([Self.safari])
        try await pollUntil { fix.core.autoStop == nil }

        #expect(fix.core.autoStop == nil)
        #expect(fix.core.recording.state.isRecording)
    }

    @Test("Keep Recording is not undone by the page's delayed stop")
    @MainActor
    func keepRecordingSurvivesLateStop() async throws {
        let fix = try makeCoreFixture(
            useFakeScheduler: true, useImmediateDetectorClock: true, testName: "TabKeep"
        )
        defer { fix.cleanup() }
        try await fix.store.updateSettings { $0.onboardingComplete = true }
        await fix.core.onLaunch()

        // Recording starts with a meeting page open and nobody on the mic.
        fix.detector.setBrowsersWithMeetingTab([Self.safari])
        try await pollUntil { fix.core.runState == .detectedPending }
        await fix.core.recordDetectedEvent(eventKey: nil)
        fix.detector.setBrowsersWithMeetingTab([])
        try await pollUntil { fix.core.autoStop != nil }
        #expect(fix.core.autoStop != nil)

        fix.core.keepRecording()
        #expect(fix.core.autoStop == nil)

        // Nothing new happens; a re-evaluation must not start a countdown.
        await fix.core.startAutoStopIfMeetingPagesClosed()
        try await Task.sleep(for: .milliseconds(150))

        #expect(fix.core.autoStop == nil)
        #expect(fix.core.recording.state.isRecording)
    }

    @Test("turning tab detection off releases a deferred countdown")
    @MainActor
    func disablingTabsReleasesDeferral() async throws {
        let fix = try makeCoreFixture(
            useFakeScheduler: true, useImmediateDetectorClock: true, testName: "TabOff"
        )
        defer { fix.cleanup() }
        let monitor = DetectorBackedMonitor(detector: fix.detector)
        fix.core.meetingTabMonitor = monitor
        try await fix.store.updateSettings { $0.detectMeetingTabs = true }
        try await startRecordingSafariMeeting(fix)
        fix.detector.setBrowsersWithMeetingTab([Self.safari])
        muteSafari(fix)
        try await Task.sleep(for: .milliseconds(200))
        #expect(fix.core.autoStop == nil)

        try await fix.store.updateSettings { $0.detectMeetingTabs = false }
        NotificationCenter.default.post(name: .detectMeetingTabsDidChange, object: nil)
        try await pollUntil { fix.core.autoStop != nil }

        #expect(fix.core.autoStop?.total == 10)
    }

    @Test("without a meeting page, muting starts the countdown as before")
    @MainActor
    func noPageKeepsExistingBehaviour() async throws {
        let fix = try makeCoreFixture(
            useFakeScheduler: true, useImmediateDetectorClock: true, testName: "TabNone"
        )
        defer { fix.cleanup() }
        try await startRecordingSafariMeeting(fix)

        muteSafari(fix)
        try await pollUntil { fix.core.autoStop != nil }

        #expect(fix.core.autoStop?.total == 10)
    }
}
