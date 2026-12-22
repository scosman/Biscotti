import AppLinks
import AudioCapture
import AudioImport
import BiscottiTestSupport
import Calendar
import DataStore
import Foundation
import Testing
@testable import AppCore
@testable import AppShellUI

// MARK: - Tests

@Suite("AppShellViewModel -- launch completion")
struct AppShellLaunchCompletionTests {
    @Test("onLaunchCompletion fires once, after the first launch only")
    @MainActor
    func onLaunchCompletionFiresOnce() async throws {
        let fix = try makeCoreFixture(testName: "AppShellLaunch")
        defer { fix.cleanup() }
        try await fix.store.updateSettings { $0.onboardingComplete = true }

        let viewModel = AppShellViewModel(core: fix.core)
        let fired = FiredFlag()
        viewModel.onLaunchCompletion = {
            fired.count += 1
        }

        await viewModel.onLaunch()
        #expect(fired.count == 1)
        // The completion is one-shot: cleared after the first fire.
        #expect(viewModel.onLaunchCompletion == nil)

        // A second run (e.g. SwiftUI re-firing .task on window reopen)
        // must not fire it again.
        await viewModel.onLaunch()
        #expect(fired.count == 1)
    }

    /// The app delegate starts the launch and the window's `.task` joins it.
    /// The window reads post-launch state (route, welcome alert) as soon as
    /// its call returns, so that call must wait for the real launch.
    @Test("overlapping onLaunch calls all wait for the one launch")
    @MainActor
    func overlappingLaunchesWaitForCompletion() async throws {
        let fix = try makeCoreFixture(testName: "AppShellLaunch")
        defer { fix.cleanup() }
        try await fix.store.updateSettings { $0.onboardingComplete = true }

        let viewModel = AppShellViewModel(core: fix.core)
        let fired = FiredFlag()
        viewModel.onLaunchCompletion = {
            fired.count += 1
        }

        let appDelegateCall = Task {
            await viewModel.onLaunch()
            return fired.count
        }
        let windowCall = Task {
            await viewModel.onLaunch()
            return fired.count
        }

        #expect(await appDelegateCall.value == 1)
        #expect(await windowCall.value == 1)
    }

    @Test("linkError passes through AppCore and dismisses")
    @MainActor
    func linkErrorPassthrough() async throws {
        let fix = try makeCoreFixture(testName: "AppShellLaunch")
        defer { fix.cleanup() }

        let viewModel = AppShellViewModel(core: fix.core)
        #expect(viewModel.linkError == nil)

        await fix.core.apply(.meeting(id: UUID(), target: .tab(.summary)))
        #expect(viewModel.linkError == .meetingNotFound)

        viewModel.dismissLinkError()
        #expect(viewModel.linkError == nil)
    }
}

/// Reference-type counter for observing closure invocations.
private final class FiredFlag: @unchecked Sendable {
    var count = 0
}

@Suite("AppShellViewModel -- recording state")
struct AppShellRecordingStateTests {
    @Test("isRecording is false when idle")
    @MainActor
    func isRecordingFalseWhenIdle() throws {
        let fix = try makeCoreFixture(testName: "AppShellUITests")
        defer { fix.cleanup() }

        let viewModel = AppShellViewModel(core: fix.core)
        #expect(viewModel.isRecording == false)
    }

    @Test("isRecording is true when recording")
    @MainActor
    func isRecordingTrueWhenRecording() async throws {
        let fix = try makeCoreFixture(testName: "AppShellUITests")
        defer { fix.cleanup() }

        await fix.core.startRecording()

        let viewModel = AppShellViewModel(core: fix.core)
        #expect(viewModel.isRecording == true)
    }

    @Test("recordingElapsedText formats M:SS at zero")
    @MainActor
    func recordingElapsedTextZero() throws {
        let fix = try makeCoreFixture(testName: "AppShellUITests")
        defer { fix.cleanup() }

        let viewModel = AppShellViewModel(core: fix.core)
        #expect(viewModel.recordingElapsedText == "0:00")
    }

    @Test("recordingStatusNote is nil when not recording")
    @MainActor
    func recordingStatusNoteNilWhenIdle() throws {
        let fix = try makeCoreFixture(testName: "AppShellUITests")
        defer { fix.cleanup() }

        let viewModel = AppShellViewModel(core: fix.core)
        #expect(viewModel.recordingStatusNote == nil)
    }

    @Test("recordingStatusNote is nil while recording with no serious issue")
    @MainActor
    func recordingStatusNoteNilWhenHealthy() async throws {
        let fix = try makeCoreFixture(
            stateValues: [.recording(warnings: [.silentSystemAudio])],
            testName: "AppShellUITests"
        )
        defer { fix.cleanup() }

        await fix.core.startRecording()
        try await pollUntil { !fix.core.recording.state.warnings.isEmpty }

        let viewModel = AppShellViewModel(core: fix.core)
        #expect(viewModel.recordingStatusNote == nil)
    }

    @Test("recordingStatusNote names a serious issue while recording")
    @MainActor
    func recordingStatusNoteWhileRecording() async throws {
        let fix = try makeCoreFixture(
            stateValues: [.recording(warnings: [.noMicAudio])],
            testName: "AppShellUITests"
        )
        defer { fix.cleanup() }

        await fix.core.startRecording()
        try await pollUntil { !fix.core.recording.state.warnings.isEmpty }

        let viewModel = AppShellViewModel(core: fix.core)
        #expect(viewModel.recordingStatusNote == "No mic audio")
    }

    @Test("formatElapsed handles minutes and seconds")
    func formatElapsedMinutesSeconds() {
        #expect(AppShellViewModel.formatElapsed(0) == "0:00")
        #expect(AppShellViewModel.formatElapsed(5) == "0:05")
        #expect(AppShellViewModel.formatElapsed(65) == "1:05")
        #expect(AppShellViewModel.formatElapsed(113) == "1:53")
    }

    @Test("formatElapsed handles hours")
    func formatElapsedHours() {
        #expect(AppShellViewModel.formatElapsed(3661) == "1:01:01")
        #expect(AppShellViewModel.formatElapsed(7200) == "2:00:00")
    }
}

@Suite("AppShellViewModel -- routing")
struct AppShellRoutingTests {
    @Test("route is .home initially")
    @MainActor
    func routeHomeInitially() throws {
        let fix = try makeCoreFixture(testName: "AppShellUITests")
        defer { fix.cleanup() }

        let viewModel = AppShellViewModel(core: fix.core)
        #expect(viewModel.route == .home)
    }

    @Test("route is .recording after startRecording")
    @MainActor
    func routeRecordingAfterStart() async throws {
        let fix = try makeCoreFixture(testName: "AppShellUITests")
        defer { fix.cleanup() }

        let viewModel = AppShellViewModel(core: fix.core)
        await viewModel.startRecording()
        #expect(viewModel.route == .recording)
    }

    @Test("route is .meetings after selecting a meeting")
    @MainActor
    func routeMeetingsAfterSelect() throws {
        let fix = try makeCoreFixture(testName: "AppShellUITests")
        defer { fix.cleanup() }

        let viewModel = AppShellViewModel(core: fix.core)
        let meetingID = UUID()
        fix.core.select(meetingID)
        #expect(viewModel.route == .meetings)
        #expect(viewModel.meetingsSelection == [meetingID])
    }

    @Test("showRecording navigates back to recording screen")
    @MainActor
    func showRecordingNavigatesBack() async throws {
        let fix = try makeCoreFixture(testName: "AppShellUITests")
        defer { fix.cleanup() }

        let viewModel = AppShellViewModel(core: fix.core)
        await viewModel.startRecording()
        #expect(viewModel.route == .recording)

        // User selects a past meeting during recording
        fix.core.select(UUID())
        #expect(viewModel.route != .recording)

        // Tap recording indicator to go back
        viewModel.showRecording()
        #expect(viewModel.route == .recording)
    }

    @Test("showRecording is a no-op when not recording")
    @MainActor
    func showRecordingNoOpWhenIdle() throws {
        let fix = try makeCoreFixture(testName: "AppShellUITests")
        defer { fix.cleanup() }

        let viewModel = AppShellViewModel(core: fix.core)
        viewModel.showRecording()
        #expect(viewModel.route == .home)
    }

    @Test("eventPreviewViewModel returns stable instance for same key")
    @MainActor
    func eventPreviewVMStableForSameKey() throws {
        let fix = try makeCoreFixture(testName: "AppShellUITests")
        defer { fix.cleanup() }

        let viewModel = AppShellViewModel(core: fix.core)
        let epVM1 = viewModel.eventPreviewViewModel(for: "key-1")
        let epVM2 = viewModel.eventPreviewViewModel(for: "key-1")
        #expect(epVM1 === epVM2)
    }

    @Test("eventPreviewViewModel returns new instance for different key")
    @MainActor
    func eventPreviewVMNewForDifferentKey() throws {
        let fix = try makeCoreFixture(testName: "AppShellUITests")
        defer { fix.cleanup() }

        let viewModel = AppShellViewModel(core: fix.core)
        let epVM1 = viewModel.eventPreviewViewModel(for: "key-1")
        let epVM2 = viewModel.eventPreviewViewModel(for: "key-2")
        #expect(epVM1 !== epVM2)
    }
}

@Suite("AppShellViewModel -- child view model stability")
struct AppShellChildVMTests {
    @Test("child view models are stable across accesses")
    @MainActor
    func childViewModelsStable() throws {
        let fix = try makeCoreFixture(testName: "AppShellUITests")
        defer { fix.cleanup() }

        let viewModel = AppShellViewModel(core: fix.core)

        // MeetingListViewModel should be the same instance across accesses
        let listVM1 = viewModel.meetingListViewModel
        let listVM2 = viewModel.meetingListViewModel
        #expect(listVM1 === listVM2)

        // RecordingViewModel should be the same instance across accesses
        let recordingVM1 = viewModel.recordingViewModel
        let recordingVM2 = viewModel.recordingViewModel
        #expect(recordingVM1 === recordingVM2)
    }

    @Test("meetingDetailViewModel returns stable instance for same meeting ID")
    @MainActor
    func meetingDetailVMStableForSameID() throws {
        let fix = try makeCoreFixture(testName: "AppShellUITests")
        defer { fix.cleanup() }

        let viewModel = AppShellViewModel(core: fix.core)
        let meetingID = UUID()

        let detailVM1 = viewModel.meetingDetailViewModel(for: meetingID)
        let detailVM2 = viewModel.meetingDetailViewModel(for: meetingID)
        #expect(detailVM1 === detailVM2)
    }

    @Test("meetingDetailViewModel returns new instance for different meeting ID")
    @MainActor
    func meetingDetailVMNewForDifferentID() throws {
        let fix = try makeCoreFixture(testName: "AppShellUITests")
        defer { fix.cleanup() }

        let viewModel = AppShellViewModel(core: fix.core)
        let id1 = UUID()
        let id2 = UUID()

        let detailVM1 = viewModel.meetingDetailViewModel(for: id1)
        let detailVM2 = viewModel.meetingDetailViewModel(for: id2)
        #expect(detailVM1 !== detailVM2)
    }

    @Test("settingsViewModel is stable")
    @MainActor
    func settingsVMStable() throws {
        let fix = try makeCoreFixture(testName: "AppShellUITests")
        defer { fix.cleanup() }

        let viewModel = AppShellViewModel(core: fix.core)
        let settings1 = viewModel.settingsViewModel
        let settings2 = viewModel.settingsViewModel
        #expect(settings1 === settings2)
    }
}

// MARK: - Upcoming and search tests

@Suite("AppShellViewModel -- upcoming and search")
struct AppShellUpcomingSearchTests {
    @Test("upcomingEvents reflects core upcoming")
    @MainActor
    func upcomingEventsReflectsCore() async throws {
        let now = Date()
        let dto = EKEventDTO(
            eventIdentifier: "ev-shell",
            calendarItemIdentifier: "ci-shell",
            calendarItemExternalIdentifier: "ext-shell",
            occurrenceDate: now,
            title: "Shell Event",
            startDate: now,
            endDate: now.addingTimeInterval(3600),
            isAllDay: false,
            location: "https://zoom.us/j/789",
            url: nil,
            timeZone: nil,
            notes: nil,
            status: nil,
            availability: nil,
            calendarIdentifier: "cal-1",
            calendarTitle: "Work",
            calendarColorHex: "#0066CC",
            calendarSourceTitle: "iCloud",
            birthdayContactIdentifier: nil,
            attendeeCount: 3,
            attendees: [],
            organizer: nil
        )

        let fix = try makeCoreFixture(
            calendarEventDTOs: [dto],
            testName: "AppShellUITests"
        )
        defer { fix.cleanup() }

        // Mark onboarding complete so onLaunch primes calendar
        try await fix.store.updateSettings { $0.onboardingComplete = true }
        await fix.core.onLaunch()

        let shellVM = AppShellViewModel(core: fix.core)
        #expect(shellVM.upcomingEvents.count == 1)
        #expect(shellVM.upcomingEvents.first?.title == "Shell Event")
    }

    @Test("hasCalendarAccess reflects auth status")
    @MainActor
    func hasCalendarAccessReflectsAuth() throws {
        let fix = try makeCoreFixture(
            calendarAuthStatus: .authorized,
            testName: "AppShellUITests"
        )
        defer { fix.cleanup() }

        let shellVM = AppShellViewModel(core: fix.core)
        #expect(shellVM.hasCalendarAccess == true)
    }

    @Test("hasCalendarAccess false when not determined")
    @MainActor
    func hasCalendarAccessFalseWhenNotDetermined() throws {
        let fix = try makeCoreFixture(
            calendarAuthStatus: .notDetermined,
            testName: "AppShellUITests"
        )
        defer { fix.cleanup() }

        let shellVM = AppShellViewModel(core: fix.core)
        #expect(shellVM.hasCalendarAccess == false)
    }

    @Test("setMeetingsQuery forwards to core and routes to meetings")
    @MainActor
    func setMeetingsQueryForwards() throws {
        let fix = try makeCoreFixture(testName: "AppShellUITests")
        defer { fix.cleanup() }

        let shellVM = AppShellViewModel(core: fix.core)
        shellVM.setMeetingsQuery("meeting")
        #expect(fix.core.route == .meetings)
        #expect(fix.core.meetingsQuery == "meeting")
    }

    @Test("setMeetingsQuery empty clears search state")
    @MainActor
    func setMeetingsQueryEmptyClears() throws {
        let fix = try makeCoreFixture(testName: "AppShellUITests")
        defer { fix.cleanup() }

        let shellVM = AppShellViewModel(core: fix.core)
        shellVM.setMeetingsQuery("hello")
        shellVM.setMeetingsQuery("")
        #expect(fix.core.meetingsQuery == "")
        #expect(fix.core.meetingsResults.isEmpty)
    }

    @Test("showHome routes to home")
    @MainActor
    func showHomeRoutesToHome() throws {
        let fix = try makeCoreFixture(testName: "AppShellUITests")
        defer { fix.cleanup() }

        let shellVM = AppShellViewModel(core: fix.core)
        fix.core.showSettings() // change route first
        shellVM.showHome()
        #expect(shellVM.route == .home)
    }

    @Test("showSettings routes to settings")
    @MainActor
    func showSettingsRoutesToSettings() throws {
        let fix = try makeCoreFixture(testName: "AppShellUITests")
        defer { fix.cleanup() }

        let shellVM = AppShellViewModel(core: fix.core)
        shellVM.showSettings()
        #expect(shellVM.route == .settings)
    }

    @Test("handleUpgradePromptTapped routes to settings and requests speech model sheet")
    @MainActor
    func handleUpgradePromptTappedOpensSettings() throws {
        let fix = try makeCoreFixture(testName: "AppShellUITests")
        defer { fix.cleanup() }

        let shellVM = AppShellViewModel(core: fix.core)
        shellVM.handleUpgradePromptTapped()
        #expect(shellVM.route == .settings)
        #expect(shellVM.settingsViewModel.showSpeechModelsRequested == true)
    }

    @Test("selectEvent routes to event preview")
    @MainActor
    func selectEventRoutes() throws {
        let fix = try makeCoreFixture(testName: "AppShellUITests")
        defer { fix.cleanup() }

        let shellVM = AppShellViewModel(core: fix.core)
        shellVM.selectEvent("event-key-123")
        #expect(shellVM.route == .event("event-key-123"))
    }

    @Test("timeText formats future events correctly")
    @MainActor
    func timeTextFormats() {
        let now = Date()
        let event = CalendarEvent(
            id: "e",
            title: "T",
            start: now.addingTimeInterval(1800), // 30 min
            end: now.addingTimeInterval(5400),
            conferencePlatform: nil,
            conferenceURL: nil,
            attendeeCount: 2,
            calendarTitle: "W",
            calendarColorHex: "#000",
            isMeetingLike: true
        )
        let text = AppShellViewModel.timeText(for: event, relativeTo: now)
        #expect(text == "in 30m")

        let event2 = CalendarEvent(
            id: "e2",
            title: "T2",
            start: now.addingTimeInterval(5400), // 90 min
            end: now.addingTimeInterval(9000),
            conferencePlatform: nil,
            conferenceURL: nil,
            attendeeCount: 2,
            calendarTitle: "W",
            calendarColorHex: "#000",
            isMeetingLike: true
        )
        let text2 = AppShellViewModel.timeText(for: event2, relativeTo: now)
        #expect(text2 == "in 1h 30m")
    }

    @Test("timeText uses coarse formatting for distant events")
    @MainActor
    func timeTextCoarseTiers() {
        let now = Date()

        // 6 hours in the future (>3h tier: hours only, no minutes)
        let event3 = CalendarEvent(
            id: "e3",
            title: "T3",
            start: now.addingTimeInterval(6 * 3600 + 1200), // 6h 20m
            end: now.addingTimeInterval(6 * 3600 + 4800),
            conferencePlatform: nil,
            conferenceURL: nil,
            attendeeCount: 2,
            calendarTitle: "W",
            calendarColorHex: "#000",
            isMeetingLike: true
        )
        let text3 = AppShellViewModel.timeText(for: event3, relativeTo: now)
        #expect(text3 == "in 6h")

        // 3 days in the future (>=1 day tier: days only)
        let event4 = CalendarEvent(
            id: "e4",
            title: "T4",
            start: now.addingTimeInterval(3 * 86400),
            end: now.addingTimeInterval(3 * 86400 + 3600),
            conferencePlatform: nil,
            conferenceURL: nil,
            attendeeCount: 2,
            calendarTitle: "W",
            calendarColorHex: "#000",
            isMeetingLike: true
        )
        let text4 = AppShellViewModel.timeText(for: event4, relativeTo: now)
        #expect(text4 == "in 3 days")
    }

    @Test("timeText returns 'now' for past events")
    @MainActor
    func timeTextPast() {
        let now = Date()
        let event = CalendarEvent(
            id: "e",
            title: "T",
            start: now.addingTimeInterval(-600), // started 10 min ago
            end: now.addingTimeInterval(1800),
            conferencePlatform: nil,
            conferenceURL: nil,
            attendeeCount: 2,
            calendarTitle: "W",
            calendarColorHex: "#000",
            isMeetingLike: true
        )
        let text = AppShellViewModel.timeText(for: event, relativeTo: now)
        #expect(text == "now")
    }

    @Test("meetingsQuery passthrough reflects core state")
    @MainActor
    func meetingsQueryPassthrough() throws {
        let fix = try makeCoreFixture(testName: "AppShellUITests")
        defer { fix.cleanup() }

        let shellVM = AppShellViewModel(core: fix.core)
        shellVM.setMeetingsQuery("hello")
        #expect(shellVM.meetingsQuery == "hello")
    }

    @Test("homeViewModel is stable across accesses")
    @MainActor
    func homeVMStable() throws {
        let fix = try makeCoreFixture(testName: "AppShellUITests")
        defer { fix.cleanup() }

        let shellVM = AppShellViewModel(core: fix.core)
        let home1 = shellVM.homeViewModel
        let home2 = shellVM.homeViewModel
        #expect(home1 === home2)
    }

    @Test("showMeetings routes to meetings")
    @MainActor
    func showMeetingsRoutes() throws {
        let fix = try makeCoreFixture(testName: "AppShellUITests")
        defer { fix.cleanup() }

        let shellVM = AppShellViewModel(core: fix.core)
        shellVM.showMeetings()
        #expect(shellVM.route == .meetings)
    }
}

// MARK: - isHome and searchFocusToken tests

@Suite("AppShellViewModel -- isHome")
struct AppShellIsHomeTests {
    @Test("isHome is true when route is .home")
    @MainActor
    func isHomeTrueOnHome() throws {
        let fix = try makeCoreFixture(testName: "AppShellUITests")
        defer { fix.cleanup() }

        let shellVM = AppShellViewModel(core: fix.core)
        #expect(shellVM.isHome == true)
    }

    @Test("isHome is false when route is not .home")
    @MainActor
    func isHomeFalseOnOtherRoutes() throws {
        let fix = try makeCoreFixture(testName: "AppShellUITests")
        defer { fix.cleanup() }

        let shellVM = AppShellViewModel(core: fix.core)
        fix.core.showSettings()
        #expect(shellVM.isHome == false)

        fix.core.showMeetings()
        #expect(shellVM.isHome == false)
    }
}

@Suite("AppShellViewModel -- isOnRecordingPage")
struct AppShellIsOnRecordingPageTests {
    @Test("isOnRecordingPage is true when route is .recording")
    @MainActor
    func trueWhenOnRecordingPage() async throws {
        let fix = try makeCoreFixture(testName: "AppShellUITests")
        defer { fix.cleanup() }

        let shellVM = AppShellViewModel(core: fix.core)
        await shellVM.startRecording()
        #expect(shellVM.isOnRecordingPage == true)
    }

    @Test("isOnRecordingPage is false when route is not .recording")
    @MainActor
    func falseOnOtherRoutes() throws {
        let fix = try makeCoreFixture(testName: "AppShellUITests")
        defer { fix.cleanup() }

        let shellVM = AppShellViewModel(core: fix.core)
        #expect(shellVM.isOnRecordingPage == false)

        fix.core.showSettings()
        #expect(shellVM.isOnRecordingPage == false)

        fix.core.showMeetings()
        #expect(shellVM.isOnRecordingPage == false)
    }

    @Test("isOnRecordingPage is false when recording but viewing another route")
    @MainActor
    func falseWhenRecordingButElsewhere() async throws {
        let fix = try makeCoreFixture(testName: "AppShellUITests")
        defer { fix.cleanup() }

        let shellVM = AppShellViewModel(core: fix.core)
        await shellVM.startRecording()
        #expect(shellVM.isOnRecordingPage == true)

        // Navigate away while still recording
        fix.core.select(UUID())
        #expect(shellVM.isOnRecordingPage == false)
        #expect(shellVM.isRecording == true)
    }
}

@Suite("AppShellViewModel -- searchFocusToken")
struct AppShellSearchFocusTests {
    @Test("searchFocusToken starts at zero")
    @MainActor
    func tokenStartsAtZero() throws {
        let fix = try makeCoreFixture(testName: "AppShellUITests")
        defer { fix.cleanup() }

        let shellVM = AppShellViewModel(core: fix.core)
        #expect(shellVM.searchFocusToken == 0)
    }

    @Test("focusSearch increments searchFocusToken")
    @MainActor
    func focusSearchIncrementsToken() throws {
        let fix = try makeCoreFixture(testName: "AppShellUITests")
        defer { fix.cleanup() }

        let shellVM = AppShellViewModel(core: fix.core)
        shellVM.focusSearch()
        #expect(shellVM.searchFocusToken == 1)
        shellVM.focusSearch()
        #expect(shellVM.searchFocusToken == 2)
    }
}

// MARK: - Recording meeting title tests

@Suite("AppShellViewModel -- recordingMeetingTitle")
struct AppShellRecordingMeetingTitleTests {
    @Test("deriveRecordingMeetingTitle returns fallback when meetingID is nil")
    func fallbackWhenNil() {
        let result = AppShellViewModel.deriveRecordingMeetingTitle(
            meetingID: nil,
            summaries: []
        )
        #expect(result == "Untitled Meeting")
    }

    @Test("deriveRecordingMeetingTitle returns matching summary title")
    func matchingSummaryTitle() {
        let id = UUID()
        let summaries = [
            MeetingSummary(
                id: UUID(), title: "Other Meeting", date: Date(),
                hasTranscript: false
            ),
            MeetingSummary(
                id: id, title: "My Recording", date: Date(),
                hasTranscript: false
            )
        ]
        let result = AppShellViewModel.deriveRecordingMeetingTitle(
            meetingID: id,
            summaries: summaries
        )
        #expect(result == "My Recording")
    }

    @Test("deriveRecordingMeetingTitle returns fallback when summary not found")
    func fallbackWhenNotFound() {
        let id = UUID()
        let summaries = [
            MeetingSummary(
                id: UUID(), title: "Some Meeting", date: Date(),
                hasTranscript: false
            )
        ]
        let result = AppShellViewModel.deriveRecordingMeetingTitle(
            meetingID: id,
            summaries: summaries
        )
        #expect(result == "Untitled Meeting")
    }

    @Test("recordingMeetingTitle returns fallback when not recording")
    @MainActor
    func vmFallbackWhenNotRecording() throws {
        let fix = try makeCoreFixture(testName: "AppShellUITests")
        defer { fix.cleanup() }

        let shellVM = AppShellViewModel(core: fix.core)
        #expect(shellVM.recordingMeetingTitle == "Untitled Meeting")
    }

    @Test("recordingMeetingTitle returns distinctive title when recording")
    @MainActor
    func vmTitleWhenRecording() async throws {
        let fix = try makeCoreFixture(testName: "AppShellUITests")
        defer { fix.cleanup() }

        await fix.core.startRecording()

        // Set a distinctive title on the in-progress meeting so we can
        // verify the lookup actually matched the right summary (not just
        // returned the fallback, which is also a valid string).
        let meetingID = try #require(fix.core.recording.state.meetingID)
        try await fix.store.setTitle("Team Sync", for: meetingID)
        await fix.core.reloadSummaries()

        let shellVM = AppShellViewModel(core: fix.core)
        #expect(shellVM.recordingMeetingTitle == "Team Sync")
    }
}

// MARK: - Upcoming display cap tests

@Suite("AppShellViewModel -- upcoming display cap")
struct AppShellUpcomingCapTests {
    @Test("upcomingEvents capped at 4")
    @MainActor
    func upcomingEventsCappedAt4() async throws {
        let now = Date()
        let dtos = (0 ..< 9).map { idx -> EKEventDTO in
            let start: TimeInterval = Double(idx + 1) * 600
            let end: TimeInterval = start + 3600
            return EKEventDTO(
                eventIdentifier: "ev-cap-\(idx)",
                calendarItemIdentifier: "ci-cap-\(idx)",
                calendarItemExternalIdentifier: "ext-cap-\(idx)",
                occurrenceDate: now.addingTimeInterval(start),
                title: "Cap Event \(idx)",
                startDate: now.addingTimeInterval(start),
                endDate: now.addingTimeInterval(end),
                isAllDay: false,
                location: "https://zoom.us/j/cap\(idx)",
                url: nil,
                timeZone: nil,
                notes: nil,
                status: nil,
                availability: nil,
                calendarIdentifier: "cal-1",
                calendarTitle: "Work",
                calendarColorHex: "#0066CC",
                calendarSourceTitle: "iCloud",
                birthdayContactIdentifier: nil,
                attendeeCount: 3,
                attendees: [],
                organizer: nil
            )
        }

        let fix = try makeCoreFixture(
            calendarEventDTOs: dtos,
            testName: "AppShellUITests"
        )
        defer { fix.cleanup() }

        try await fix.store.updateSettings {
            $0.onboardingComplete = true
        }
        await fix.core.onLaunch()

        // Core should have more than 4 upcoming
        #expect(fix.core.displayedUpcoming.count > 4)

        let shellVM = AppShellViewModel(core: fix.core)
        // Sidebar caps at 4
        #expect(shellVM.upcomingEvents.count == 4)
        // Preserves order (first 4)
        #expect(shellVM.upcomingEvents.first?.title == "Cap Event 0")
        #expect(shellVM.upcomingEvents.last?.title == "Cap Event 3")
    }
}

// MARK: - Past meetings sidebar section tests

@Suite("AppShellViewModel -- past meetings sidebar section")
struct AppShellPastMeetingsTests {
    @Test("pastMeetings capped at 4, newest-first")
    @MainActor
    func pastMeetingsCapAndOrder() async throws {
        let fix = try makeCoreFixture(testName: "AppShellPastMeetings")
        defer { fix.cleanup() }

        for idx in 0 ..< 6 {
            _ = try await fix.createMeetingWithAudio(title: "Meeting \(idx)")
        }
        await fix.core.reloadSummaries()

        let shellVM = AppShellViewModel(core: fix.core)
        let expected = ["Meeting 5", "Meeting 4", "Meeting 3", "Meeting 2"]
        #expect(shellVM.pastMeetings.map(\.title) == expected)
    }

    @Test("pastMeetings is empty when there are no meetings")
    @MainActor
    func pastMeetingsEmpty() async throws {
        let fix = try makeCoreFixture(testName: "AppShellPastMeetings")
        defer { fix.cleanup() }

        await fix.core.reloadSummaries()

        let shellVM = AppShellViewModel(core: fix.core)
        #expect(shellVM.pastMeetings.isEmpty)
    }

    @Test("derivePastMeetings excludes the meeting being recorded")
    func derivePastMeetingsExcludesRecording() {
        let summaries = (0 ..< 6).map { idx in
            MeetingSummary(
                id: UUID(),
                title: "M\(idx)",
                date: Date(timeIntervalSince1970: Double(1000 - idx)),
                hasTranscript: false
            )
        }
        let result = AppShellViewModel.derivePastMeetings(
            summaries: summaries,
            recordingMeetingID: summaries[0].id
        )
        #expect(result.map(\.title) == ["M1", "M2", "M3", "M4"])
    }

    @Test("past-meeting row highlights full-width; See all highlights the list")
    @MainActor
    func sidebarHighlightFollowsListVisibility() async throws {
        let fix = try makeCoreFixture(testName: "AppShellPastMeetings")
        defer { fix.cleanup() }

        let first = try await fix.createMeetingWithAudio(title: "First")
        let second = try await fix.createMeetingWithAudio(title: "Second")
        await fix.core.reloadSummaries()

        let shellVM = AppShellViewModel(core: fix.core)
        #expect(!shellVM.isSeeAllPastMeetingsSelected)

        // Opening one meeting: full-width, its row highlighted.
        shellVM.selectMeeting(first)
        #expect(shellVM.route == .meetings)
        #expect(shellVM.meetingsSelection == [first])
        #expect(!shellVM.isMeetingListVisible)
        #expect(shellVM.isPastMeetingRowHighlighted(first))
        #expect(!shellVM.isPastMeetingRowHighlighted(second))
        #expect(!shellVM.isSeeAllPastMeetingsSelected)

        // Expanding the list moves the highlight to See all.
        shellVM.toggleMeetingList()
        #expect(shellVM.isMeetingListVisible)
        #expect(!shellVM.isPastMeetingRowHighlighted(first))
        #expect(shellVM.isSeeAllPastMeetingsSelected)

        // See all keeps the list visible and the selection.
        shellVM.selectMeeting(second)
        shellVM.showMeetings()
        #expect(shellVM.isMeetingListVisible)
        #expect(shellVM.meetingsSelection == [second])
        #expect(shellVM.isSeeAllPastMeetingsSelected)

        shellVM.showHome()
        #expect(!shellVM.isSeeAllPastMeetingsSelected)
        #expect(!shellVM.isPastMeetingRowHighlighted(second))
    }
}

// MARK: - Import sidebar row tests

@Suite("AppShellViewModel -- import sidebar row")
struct AppShellImportSidebarTests {
    @Test("hasImportSession is false when no import")
    @MainActor
    func hiddenWhenNoImport() throws {
        let fix = try makeCoreFixture(testName: "AppShellImport")
        defer { fix.cleanup() }

        let shellVM = AppShellViewModel(core: fix.core)
        #expect(shellVM.hasImportSession == false)
    }

    @Test("hasImportSession is true after importing files")
    @MainActor
    func visibleAfterImport() throws {
        let fix = try makeCoreFixture(testName: "AppShellImport")
        defer { fix.cleanup() }

        let url = fix.storageRoot.appendingPathComponent("song.m4a")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        fix.core.importFiles([.file(url)])

        let shellVM = AppShellViewModel(core: fix.core)
        #expect(shellVM.hasImportSession == true)
    }

    @Test("route is .importing when showing import")
    @MainActor
    func importedRowSelectedOnImportingRoute() throws {
        let fix = try makeCoreFixture(testName: "AppShellImport")
        defer { fix.cleanup() }

        let shellVM = AppShellViewModel(core: fix.core)
        shellVM.showImport()
        #expect(shellVM.route == .importing)
    }

    @Test("importPanelRequested passes through and consume clears it")
    @MainActor
    func importPanelRequestedPassthrough() throws {
        let fix = try makeCoreFixture(testName: "AppShellImport")
        defer { fix.cleanup() }

        fix.core.route = .home
        let shellVM = AppShellViewModel(core: fix.core)
        #expect(shellVM.importPanelRequested == false)

        fix.core.requestImportPanel()
        #expect(shellVM.importPanelRequested == true)

        shellVM.consumeImportPanelRequest()
        #expect(shellVM.importPanelRequested == false)
    }

    @Test("isImportConverting reflects controller state")
    @MainActor
    func isImportConvertingReflectsState() async throws {
        let fix = try makeCoreFixture(testName: "AppShellImport")
        defer { fix.cleanup() }

        let shellVM = AppShellViewModel(core: fix.core)
        #expect(shellVM.isImportConverting == false)

        let (entered, resume) = fix.fakeAudioConverter.installGate()
        let url = fix.storageRoot.appendingPathComponent("conv.m4a")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        fix.core.importFiles([.file(url)])

        await entered()
        #expect(shellVM.isImportConverting == true)
        resume()
    }
}

// MARK: - Welcome alert tests

@Suite("AppShellViewModel -- welcome alert")
struct AppShellWelcomeAlertTests {
    @Test("checkWelcomeAlert presents when both counters are 0 and onboarding is done")
    @MainActor
    func checksAndPresents() async throws {
        let fix = try makeCoreFixture(testName: "AppShellWelcome")
        defer { fix.cleanup() }
        // Mark onboarding complete so app doesn't show onboarding
        try await fix.store.updateSettings { $0.onboardingComplete = true }
        await fix.core.onLaunch()

        let shellVM = AppShellViewModel(core: fix.core)
        #expect(shellVM.welcomeAlertPresented == false)

        shellVM.checkWelcomeAlert()

        #expect(shellVM.welcomeAlertPresented == true)
    }

    @Test("checkWelcomeAlert does not present during onboarding")
    @MainActor
    func doesNotPresentDuringOnboarding() async throws {
        let fix = try makeCoreFixture(testName: "AppShellWelcome")
        defer { fix.cleanup() }
        // onboarding NOT complete => showOnboarding is true
        await fix.core.onLaunch()

        let shellVM = AppShellViewModel(core: fix.core)
        shellVM.checkWelcomeAlert()

        #expect(shellVM.welcomeAlertPresented == false)
    }

    @Test("checkWelcomeAlert does not present when user already chose (generation current)")
    @MainActor
    func doesNotPresentWhenUserChose() async throws {
        let fix = try makeCoreFixture(testName: "AppShellWelcome")
        defer { fix.cleanup() }
        try await fix.store.updateSettings {
            $0.onboardingComplete = true
            $0.sttEngineChosenInGeneration = 1
        }
        await fix.core.onLaunch()

        let shellVM = AppShellViewModel(core: fix.core)
        shellVM.checkWelcomeAlert()

        #expect(shellVM.welcomeAlertPresented == false)
    }

    @Test("checkWelcomeAlert does not present when already shown for this generation")
    @MainActor
    func doesNotPresentWhenAlreadyShown() async throws {
        let fix = try makeCoreFixture(testName: "AppShellWelcome")
        defer { fix.cleanup() }
        try await fix.store.updateSettings {
            $0.onboardingComplete = true
            $0.sttGenerationWelcomeShown = 1
        }
        await fix.core.onLaunch()

        let shellVM = AppShellViewModel(core: fix.core)
        shellVM.checkWelcomeAlert()

        #expect(shellVM.welcomeAlertPresented == false)
    }

    @Test("checkWelcomeAlert only fires once (guard on welcomeAlertChecked)")
    @MainActor
    func onlyFiresOnce() async throws {
        let fix = try makeCoreFixture(testName: "AppShellWelcome")
        defer { fix.cleanup() }
        try await fix.store.updateSettings { $0.onboardingComplete = true }
        await fix.core.onLaunch()

        let shellVM = AppShellViewModel(core: fix.core)
        shellVM.checkWelcomeAlert()
        #expect(shellVM.welcomeAlertPresented == true)

        shellVM.welcomeAlertDismiss()
        #expect(shellVM.welcomeAlertPresented == false)

        // Should not re-present (the welcomeAlertChecked session flag blocks it)
        shellVM.checkWelcomeAlert()
        #expect(shellVM.welcomeAlertPresented == false)
    }

    @Test("welcomeAlertSeeModels navigates to settings and requests model sheet")
    @MainActor
    func seeModelsNavigates() async throws {
        let fix = try makeCoreFixture(testName: "AppShellWelcome")
        defer { fix.cleanup() }
        try await fix.store.updateSettings { $0.onboardingComplete = true }
        await fix.core.onLaunch()

        let shellVM = AppShellViewModel(core: fix.core)
        shellVM.checkWelcomeAlert()
        #expect(shellVM.welcomeAlertPresented == true)

        shellVM.welcomeAlertSeeModels()

        #expect(shellVM.welcomeAlertPresented == false)
        #expect(shellVM.route == .settings)
        #expect(shellVM.settingsViewModel.showSpeechModelsRequested == true)
    }

    @Test("welcomeAlertDismiss closes without navigating")
    @MainActor
    func dismissCloses() async throws {
        let fix = try makeCoreFixture(testName: "AppShellWelcome")
        defer { fix.cleanup() }
        try await fix.store.updateSettings { $0.onboardingComplete = true }
        await fix.core.onLaunch()

        let shellVM = AppShellViewModel(core: fix.core)
        shellVM.checkWelcomeAlert()
        let routeBefore = shellVM.route

        shellVM.welcomeAlertDismiss()

        #expect(shellVM.welcomeAlertPresented == false)
        #expect(shellVM.route == routeBefore) // route unchanged
    }
}

// MARK: - Meeting list pane width

@Suite("MeetingListPaneLayout")
struct MeetingListPaneLayoutTests {
    @Test("clamp keeps the list width within its limits")
    func clampWidth() {
        #expect(MeetingListPaneLayout.clamp(50) == MeetingListPaneLayout.minWidth)
        #expect(MeetingListPaneLayout.clamp(5000) == MeetingListPaneLayout.maxWidth)
        #expect(MeetingListPaneLayout.clamp(320) == 320)
        let fallback = MeetingListPaneLayout.defaultWidth
        #expect(MeetingListPaneLayout.clamp(fallback) == fallback)
    }
}

// MARK: - Toolbar list toggle + See all count

@Suite("AppShellViewModel -- list toggle and See all")
struct AppShellListToggleTests {
    @Test("list toggle shows only on Meetings and flips visibility")
    @MainActor
    func toolbarToggle() throws {
        let fix = try makeCoreFixture(testName: "AppShellListToggle")
        defer { fix.cleanup() }

        let shellVM = AppShellViewModel(core: fix.core)
        #expect(!shellVM.showsMeetingListToggle)

        shellVM.selectMeeting(UUID())
        #expect(shellVM.showsMeetingListToggle)
        #expect(!shellVM.isMeetingListVisible)

        shellVM.toggleMeetingList()
        #expect(shellVM.isMeetingListVisible)
        shellVM.toggleMeetingList()
        #expect(!shellVM.isMeetingListVisible)

        shellVM.showHome()
        #expect(!shellVM.showsMeetingListToggle)
    }

    @Test("See all shows the total count, only above 4 meetings")
    @MainActor
    func seeAllCount() async throws {
        let fix = try makeCoreFixture(testName: "AppShellSeeAll")
        defer { fix.cleanup() }

        for idx in 0 ..< 4 {
            _ = try await fix.createMeetingWithAudio(title: "Meeting \(idx)")
        }
        await fix.core.reloadSummaries()

        let shellVM = AppShellViewModel(core: fix.core)
        #expect(shellVM.pastMeetingsCount == 4)
        #expect(!shellVM.showsSeeAllPastMeetings)

        _ = try await fix.createMeetingWithAudio(title: "Meeting 4")
        await fix.core.reloadSummaries()
        #expect(shellVM.pastMeetingsCount == 5)
        #expect(shellVM.showsSeeAllPastMeetings)
    }
}
