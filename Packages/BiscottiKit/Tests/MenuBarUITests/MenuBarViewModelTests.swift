import AudioCapture
import BiscottiTestSupport
import Calendar
import Foundation
import Testing
@testable import AppCore
@testable import DataStore
@testable import MenuBarUI

// MARK: - Formatting helper tests

@Suite("MenuBarViewModel -- formatting helpers")
struct MenuBarFormattingTests {
    @Test("truncateTitle preserves short titles")
    func truncateShortTitle() {
        let result = MenuBarViewModel.truncateTitle(
            "Standup", maxLength: 20
        )
        #expect(result == "Standup")
    }

    @Test("truncateTitle truncates at word boundary with ellipsis")
    func truncateLongTitle() {
        let result = MenuBarViewModel.truncateTitle(
            "Very Long Meeting Name Here", maxLength: 15
        )
        #expect(result == "Very Long\u{2026}")
    }

    @Test("truncateTitle truncates mid-word when no spaces")
    func truncateNoSpaces() {
        let result = MenuBarViewModel.truncateTitle(
            "Superlongsingletitle", maxLength: 10
        )
        #expect(result == "Superlongs\u{2026}")
    }

    @Test("relativeTimeText formats minutes correctly")
    func relativeTimeMinutes() {
        let now = Date()
        let future = now.addingTimeInterval(5 * 60) // 5 min
        let result = MenuBarViewModel.relativeTimeText(
            future, relativeTo: now
        )
        #expect(result == "in 5m")
    }

    @Test("relativeTimeText formats hours and minutes")
    func relativeTimeHoursMinutes() {
        let now = Date()
        let future = now.addingTimeInterval(72 * 60) // 1h 12m
        let result = MenuBarViewModel.relativeTimeText(
            future, relativeTo: now
        )
        #expect(result == "in 1h 12m")
    }

    @Test("relativeTimeText returns now for past dates")
    func relativeTimePast() {
        let now = Date()
        let past = now.addingTimeInterval(-60)
        let result = MenuBarViewModel.relativeTimeText(
            past, relativeTo: now
        )
        #expect(result == "now")
    }

    @Test("relativeTimeText formats exact hours")
    func relativeTimeExactHours() {
        let now = Date()
        let future = now.addingTimeInterval(2 * 3600) // 2h
        let result = MenuBarViewModel.relativeTimeText(
            future, relativeTo: now
        )
        #expect(result == "in 2h")
    }
}

// MARK: - Icon state tests

@Suite("MenuBarViewModel -- icon state")
struct MenuBarIconStateTests {
    @Test("iconState is idle when not recording and no upcoming within lead time")
    @MainActor
    func iconIdleNoUpcoming() throws {
        let fix = try makeCoreFixture(testName: "MenuBarTests")
        defer { fix.cleanup() }

        let model = MenuBarViewModel(core: fix.core)
        #expect(model.iconState == .idle)
    }

    @Test("iconState is recording when runState is recording")
    @MainActor
    func iconRecordingWhenActive() async throws {
        let fix = try makeCoreFixture(testName: "MenuBarTests")
        defer { fix.cleanup() }

        await fix.core.startRecording()

        let model = MenuBarViewModel(core: fix.core)
        #expect(model.iconState == .recording)
    }

    @Test("iconState shows nextMeeting when event is within lead time")
    @MainActor
    func iconShowsNextMeetingWithinLeadTime() async throws {
        let now = Date()
        let dtos = [
            makeDTO(
                eventIdentifier: "ev-1",
                title: "Standup",
                start: now.addingTimeInterval(30 * 60), // 30 min from now
                end: now.addingTimeInterval(60 * 60)
            )
        ]

        let fix = try makeCoreFixture(
            calendarEventDTOs: dtos,
            testName: "MenuBarLeadTimeTests"
        )
        defer { fix.cleanup() }

        // Default lead time is 1 hour, meeting is 30 min away -> should show
        try await fix.store.updateSettings {
            $0.onboardingComplete = true
        }
        await fix.core.onLaunch()

        let model = MenuBarViewModel(core: fix.core)
        if case .nextMeeting = model.iconState {
            // Expected
        } else {
            Issue.record("Expected nextMeeting, got \(model.iconState)")
        }
    }

    @Test("iconState is idle when event is outside lead time")
    @MainActor
    func iconIdleWhenOutsideLeadTime() async throws {
        let now = Date()
        let dtos = [
            makeDTO(
                eventIdentifier: "ev-1",
                title: "Standup",
                start: now.addingTimeInterval(2 * 3600), // 2h from now
                end: now.addingTimeInterval(3 * 3600)
            )
        ]

        let fix = try makeCoreFixture(
            calendarEventDTOs: dtos,
            testName: "MenuBarLeadTimeTests"
        )
        defer { fix.cleanup() }

        // Default lead time is 1 hour, meeting is 2h away -> should NOT show
        try await fix.store.updateSettings {
            $0.onboardingComplete = true
        }
        await fix.core.onLaunch()

        let model = MenuBarViewModel(core: fix.core)
        #expect(model.iconState == .idle)
    }

    @Test("iconState respects never setting even with imminent event")
    @MainActor
    func iconIdleWhenNever() async throws {
        let now = Date()
        let dtos = [
            makeDTO(
                eventIdentifier: "ev-1",
                title: "Standup",
                start: now.addingTimeInterval(5 * 60), // 5 min from now
                end: now.addingTimeInterval(60 * 60)
            )
        ]

        let fix = try makeCoreFixture(
            calendarEventDTOs: dtos,
            testName: "MenuBarLeadTimeTests"
        )
        defer { fix.cleanup() }

        // Set to never
        try await fix.store.updateSettings {
            $0.onboardingComplete = true
            $0.menuBarLeadTimeSeconds = MenuBarLeadTime.never.rawValue
        }
        await fix.core.onLaunch()

        let model = MenuBarViewModel(core: fix.core)
        #expect(model.iconState == .idle)
    }

    @Test("iconState shows event when lead time set to 24h")
    @MainActor
    func iconShowsEventWith24hLeadTime() async throws {
        let now = Date()
        let dtos = [
            makeDTO(
                eventIdentifier: "ev-1",
                title: "Standup",
                start: now.addingTimeInterval(12 * 3600), // 12h from now
                end: now.addingTimeInterval(13 * 3600)
            )
        ]

        let fix = try makeCoreFixture(
            calendarEventDTOs: dtos,
            testName: "MenuBarLeadTimeTests"
        )
        defer { fix.cleanup() }

        // Set to 24 hours
        try await fix.store.updateSettings {
            $0.onboardingComplete = true
            $0.menuBarLeadTimeSeconds = MenuBarLeadTime.twentyFourHours.rawValue
        }
        await fix.core.onLaunch()

        let model = MenuBarViewModel(core: fix.core)
        if case .nextMeeting = model.iconState {
            // Expected
        } else {
            Issue.record("Expected nextMeeting, got \(model.iconState)")
        }
    }
}

// MARK: - Body state tests

@Suite("MenuBarViewModel -- body state")
struct MenuBarBodyTests {
    @Test("upcomingEvents limited to 2")
    @MainActor
    func upcomingLimitedTo2() async throws {
        let now = Date()
        let dtos = (0 ..< 5).map { idx in
            makeDTO(
                eventIdentifier: "ev-\(idx)",
                title: "Event \(idx)",
                start: now.addingTimeInterval(
                    Double(idx + 1) * 600
                ),
                end: now.addingTimeInterval(
                    Double(idx + 1) * 600 + 3600
                )
            )
        }

        let fix = try makeCoreFixture(
            calendarEventDTOs: dtos,
            testName: "MenuBarTests"
        )
        defer { fix.cleanup() }

        // Mark onboarding complete so onLaunch populates upcoming
        try await fix.store.updateSettings {
            $0.onboardingComplete = true
        }
        await fix.core.onLaunch()

        // Verify core has >2 upcoming events loaded
        #expect(fix.core.upcoming.count > 2)

        let model = MenuBarViewModel(core: fix.core)
        // Menu bar should cap at 2
        #expect(model.upcomingEvents.count == 2)
    }

    @Test("recentMeetings limited to 2")
    @MainActor
    func recentLimitedTo2() async throws {
        let fix = try makeCoreFixture(testName: "MenuBarTests")
        defer { fix.cleanup() }

        _ = try await fix.store.createMeeting(title: "Meeting 1")
        _ = try await fix.store.createMeeting(title: "Meeting 2")
        _ = try await fix.store.createMeeting(title: "Meeting 3")
        await fix.core.reloadSummaries()

        let model = MenuBarViewModel(core: fix.core)
        #expect(model.recentMeetings.count == 2)
    }
}

// MARK: - Navigation action tests

@Suite("MenuBarViewModel -- navigation actions")
struct MenuBarNavigationTests {
    @Test("openEvent navigates to event route and calls windowOpener")
    @MainActor
    func openEventSetsRoute() async throws {
        let now = Date()
        let dtos = [
            makeDTO(
                eventIdentifier: "ev-1",
                title: "Team Standup",
                start: now.addingTimeInterval(600),
                end: now.addingTimeInterval(4200)
            )
        ]
        let fix = try makeCoreFixture(
            calendarEventDTOs: dtos,
            testName: "MenuBarNavTests"
        )
        defer { fix.cleanup() }

        try await fix.store.updateSettings {
            $0.onboardingComplete = true
        }
        await fix.core.onLaunch()

        var windowOpened = false
        let model = MenuBarViewModel(
            core: fix.core,
            windowOpener: { windowOpened = true }
        )
        // Grab the composite key from the loaded event
        let eventKey = try #require(fix.core.upcoming.first?.id)

        model.openEvent(eventKey)

        #expect(fix.core.route == .event(eventKey))
        #expect(windowOpened)
    }

    @Test("openApp with meetingID navigates to meeting route and calls windowOpener")
    @MainActor
    func openAppMeetingRoute() async throws {
        let fix = try makeCoreFixture(
            testName: "MenuBarNavTests"
        )
        defer { fix.cleanup() }

        let meetingID = try await fix.store.createMeeting(
            title: "Test"
        )

        var windowOpened = false
        let model = MenuBarViewModel(
            core: fix.core,
            windowOpener: { windowOpened = true }
        )

        model.openApp(meetingID: meetingID)

        #expect(fix.core.route == .meetings)
        #expect(fix.core.meetingsSelection == [meetingID])
        #expect(windowOpened)
    }

    @Test("openApp without meetingID navigates to home and calls windowOpener")
    @MainActor
    func openAppHomeRoute() throws {
        let fix = try makeCoreFixture(
            testName: "MenuBarNavTests"
        )
        defer { fix.cleanup() }

        // Set an initial non-home route
        fix.core.showSettings()
        #expect(fix.core.route == .settings)

        var windowOpened = false
        let model = MenuBarViewModel(
            core: fix.core,
            windowOpener: { windowOpened = true }
        )

        model.openApp()

        #expect(fix.core.route == .home)
        #expect(windowOpened)
    }
}

// MARK: - Record action icon tests

@Suite("MenuBarViewModel -- record action icon")
struct MenuBarRecordActionIconTests {
    @Test("recordActionIcon is circle.dotted.circle when idle")
    @MainActor
    func recordActionIconIdle() throws {
        let fix = try makeCoreFixture(
            testName: "MenuBarIconTests"
        )
        defer { fix.cleanup() }

        let model = MenuBarViewModel(core: fix.core)
        #expect(model.recordActionIcon == "circle.dotted.circle")
    }

    @Test("recordActionIcon is record.circle.fill when recording")
    @MainActor
    func recordActionIconRecording() async throws {
        let fix = try makeCoreFixture(
            testName: "MenuBarIconTests"
        )
        defer { fix.cleanup() }

        await fix.core.startRecording()

        let model = MenuBarViewModel(core: fix.core)
        #expect(model.recordActionIcon == "record.circle.fill")
    }
}

// MARK: - Recording alert text

@Suite("MenuBarViewModel -- recording alert text")
struct MenuBarRecordingAlertTextTests {
    @Test("recordingAlertText is nil when idle")
    @MainActor
    func recordingAlertTextNilWhenIdle() throws {
        let fix = try makeCoreFixture(testName: "MenuBarAlertTests")
        defer { fix.cleanup() }

        let model = MenuBarViewModel(core: fix.core)
        #expect(model.recordingAlertText == nil)
    }

    @Test("recordingAlertText is nil while the next meeting is shown")
    @MainActor
    func recordingAlertTextNilForNextMeeting() async throws {
        let now = Date()
        let dtos = [
            makeDTO(
                eventIdentifier: "ev-1",
                title: "Standup",
                start: now.addingTimeInterval(30 * 60),
                end: now.addingTimeInterval(60 * 60)
            )
        ]
        let fix = try makeCoreFixture(
            calendarEventDTOs: dtos,
            testName: "MenuBarAlertTests"
        )
        defer { fix.cleanup() }

        try await fix.store.updateSettings {
            $0.onboardingComplete = true
        }
        await fix.core.onLaunch()

        let model = MenuBarViewModel(core: fix.core)
        guard case .nextMeeting = model.iconState else {
            Issue.record("Expected nextMeeting, got \(model.iconState)")
            return
        }
        #expect(model.recordingAlertText == nil)
    }

    @Test("recordingAlertText is nil while recording normally")
    @MainActor
    func recordingAlertTextNilWhenHealthy() async throws {
        let fix = try makeCoreFixture(
            stateValues: [.recording()],
            testName: "MenuBarAlertTests"
        )
        defer { fix.cleanup() }

        await fix.core.startRecording()

        let model = MenuBarViewModel(core: fix.core)
        #expect(model.iconState == .recording)
        #expect(model.recordingAlertText == nil)
    }

    @Test("recordingAlertText is nil for silent Mac audio (informational)")
    @MainActor
    func recordingAlertTextNilForSilentSystemAudio() async throws {
        let fix = try makeCoreFixture(
            stateValues: [.recording(warnings: [.silentSystemAudio])],
            testName: "MenuBarAlertTests"
        )
        defer { fix.cleanup() }

        await fix.core.startRecording()
        try await pollUntil { !fix.core.recording.state.warnings.isEmpty }

        let model = MenuBarViewModel(core: fix.core)
        #expect(model.recordingAlertText == nil)
    }

    @Test("recordingAlertText shows a long reconnect while recording")
    @MainActor
    func recordingAlertTextSetForSeriousWarning() async throws {
        let fix = try makeCoreFixture(
            stateValues: [.recording(state: .reconnecting, warnings: [.noSystemAudio])],
            testName: "MenuBarAlertTests"
        )
        defer { fix.cleanup() }

        await fix.core.startRecording()
        try await pollUntil { !fix.core.recording.state.warnings.isEmpty }

        let model = MenuBarViewModel(core: fix.core)
        #expect(model.recordingAlertText == "Reconnecting audio\u{2026}")
    }
}

// MARK: - Join & Record item

@Suite("MenuBarViewModel -- join window")
struct MenuBarJoinWindowTests {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test("window opens exactly 5 minutes before start")
    func opensAtLeadEdge() {
        let edge = start.addingTimeInterval(-5 * 60)
        #expect(MenuBarViewModel.isInJoinWindow(start: start, now: edge))
        #expect(!MenuBarViewModel.isInJoinWindow(
            start: start, now: edge.addingTimeInterval(-1)
        ))
    }

    @Test("window closes exactly 10 minutes after start")
    func closesAtGraceEdge() {
        let edge = start.addingTimeInterval(10 * 60)
        #expect(MenuBarViewModel.isInJoinWindow(start: start, now: edge))
        #expect(!MenuBarViewModel.isInJoinWindow(
            start: start, now: edge.addingTimeInterval(1)
        ))
    }

    @Test("window includes the start time itself")
    func includesStart() {
        #expect(MenuBarViewModel.isInJoinWindow(start: start, now: start))
    }

    @Test("joinCandidate picks the earliest-starting event in the window")
    func picksEarliest() {
        let later = makeEvent(id: "later", start: start.addingTimeInterval(4 * 60))
        let earlier = makeEvent(id: "earlier", start: start.addingTimeInterval(-8 * 60))
        let outside = makeEvent(id: "outside", start: start.addingTimeInterval(-20 * 60))

        let picked = MenuBarViewModel.joinCandidate(
            in: [later, outside, earlier], now: start
        )

        #expect(picked?.id == "earlier")
    }

    @Test("joinCandidate ignores events that aren't meeting-like")
    func ignoresNonMeetingLike() {
        let focus = makeEvent(id: "focus", start: start, isMeetingLike: false)

        #expect(MenuBarViewModel.joinCandidate(in: [focus], now: start) == nil)
    }
}

@Suite("MenuBarViewModel -- join item label")
@MainActor
struct MenuBarJoinItemLabelTests {
    @Test("label is Join & Record when the meeting has a link")
    func joinAndRecordLabel() {
        let item = MenuBarViewModel.JoinItem(
            event: makeEvent(id: "ev", title: "Standup", start: Date())
        )
        #expect(item.label == "Join & Record: Standup")
    }

    @Test("label is Record when the meeting has no link")
    func recordLabel() {
        let item = MenuBarViewModel.JoinItem(
            event: makeEvent(id: "ev", title: "1:1", start: Date(), conferenceURL: nil)
        )
        #expect(item.label == "Record: 1:1")
    }

    @Test("long meeting titles are truncated")
    func longTitleTruncated() {
        let title = "Quarterly Planning Review With The Whole Extended Leadership Team"
        let item = MenuBarViewModel.JoinItem(
            event: makeEvent(id: "ev", title: title, start: Date())
        )
        #expect(item.label == "Join & Record: Quarterly Planning Review With The\u{2026}")
    }
}

@Suite("MenuBarViewModel -- join item")
struct MenuBarJoinItemTests {
    @Test("joinItem is nil when no meeting is in the window")
    @MainActor
    func nilOutsideWindow() throws {
        let fix = try makeCoreFixture(testName: "MenuBarJoinItem")
        defer { fix.cleanup() }
        let now = Date()
        fix.core.upcoming = [
            makeEvent(id: "soon", start: now.addingTimeInterval(6 * 60))
        ]

        let model = MenuBarViewModel(core: fix.core, now: { now })

        #expect(model.joinItem == nil)
    }

    @Test("joinItem uses the live clock, not the last minute tick")
    @MainActor
    func usesLiveClock() throws {
        let fix = try makeCoreFixture(testName: "MenuBarJoinItem")
        defer { fix.cleanup() }
        let start = Date().addingTimeInterval(30 * 60)
        fix.core.upcoming = [makeEvent(id: "ev", title: "Standup", start: start)]

        var clock = start.addingTimeInterval(-6 * 60)
        let model = MenuBarViewModel(core: fix.core, now: { clock })
        #expect(model.joinItem == nil)

        clock = start.addingTimeInterval(-5 * 60)
        #expect(model.joinItem?.eventKey == "ev")
        #expect(model.joinItem?.label == "Join & Record: Standup")
    }

    @Test("joinItem is hidden while recording")
    @MainActor
    func hiddenWhileRecording() async throws {
        let fix = try makeCoreFixture(testName: "MenuBarJoinItem")
        defer { fix.cleanup() }
        let now = Date()
        fix.core.upcoming = [makeEvent(id: "ev", start: now)]
        let model = MenuBarViewModel(core: fix.core, now: { now })
        #expect(model.joinItem != nil)

        await fix.core.startRecording()

        #expect(model.joinItem == nil)
    }

    @Test("joinItem stays hidden while the previous recording finishes stopping")
    @MainActor
    func hiddenWhileStopFinishes() async throws {
        let fix = try makeCoreFixture(testName: "MenuBarJoinItem")
        defer { fix.cleanup() }
        let now = Date()
        fix.core.upcoming = [makeEvent(id: "ev", start: now)]
        let model = MenuBarViewModel(core: fix.core, now: { now })

        await fix.core.startRecording()
        await stopCaptureOnly(fix)

        #expect(!model.isRecording)
        #expect(model.joinItem == nil)
    }

    @Test("joinAndRecord opens no link while the previous recording finishes stopping")
    @MainActor
    func joinOpensNothingWhileStopFinishes() async throws {
        let fix = try makeCoreFixture(testName: "MenuBarJoinItem")
        defer { fix.cleanup() }
        var openedURLs: [URL] = []
        let model = MenuBarViewModel(
            core: fix.core, urlOpener: { openedURLs.append($0) }
        )
        let item = MenuBarViewModel.JoinItem(
            event: makeEvent(id: "ev", start: Date())
        )

        await fix.core.startRecording()
        await stopCaptureOnly(fix)
        await model.joinAndRecord(item)

        #expect(openedURLs.isEmpty)
        #expect(!fix.core.recording.state.isRecording)
    }

    @Test("a short meeting stays eligible after it ends, before any calendar refresh")
    @MainActor
    func shortMeetingEligibleAfterEndWithoutRefresh() throws {
        let fix = try makeCoreFixture(testName: "MenuBarJoinItem")
        defer { fix.cleanup() }
        let start = Date().addingTimeInterval(30 * 60)
        let graceEnd = start.addingTimeInterval(10 * 60)
        fix.core.upcoming = [makeEvent(id: "short", start: start, duration: 5 * 60)]
        fix.core.setMinuteTick(start.addingTimeInterval(6 * 60))
        #expect(fix.core.displayedUpcoming.isEmpty)

        var clock = graceEnd
        let model = MenuBarViewModel(core: fix.core, now: { clock })
        #expect(model.joinItem?.eventKey == "short")

        clock = graceEnd.addingTimeInterval(1)
        #expect(model.joinItem == nil)
    }

    @Test("a short meeting a calendar refresh dropped stays eligible through the grace period")
    @MainActor
    func shortMeetingEligibleAfterRefreshDropsIt() async throws {
        let ready = try await makeLaunchedFixture(location: nil, duration: 5 * 60)
        defer { ready.fix.cleanup() }
        let graceEnd = ready.start.addingTimeInterval(10 * 60)
        await dropFromCalendar(ready, refreshAt: ready.start.addingTimeInterval(6 * 60))
        #expect(ready.fix.core.calendar.upcoming.isEmpty)

        var clock = graceEnd
        let model = MenuBarViewModel(core: ready.fix.core, now: { clock })
        #expect(model.joinItem?.label == "Record: Weekly Sync")

        clock = graceEnd.addingTimeInterval(1)
        #expect(model.joinItem == nil)
    }

    @Test("recording a meeting a calendar refresh dropped still links it")
    @MainActor
    func recordDroppedShortMeetingLinksEvent() async throws {
        let ready = try await makeLaunchedFixture(location: nil, duration: 5 * 60)
        defer { ready.fix.cleanup() }
        await dropFromCalendar(ready, refreshAt: ready.start.addingTimeInterval(6 * 60))
        let model = MenuBarViewModel(
            core: ready.fix.core,
            now: { ready.start.addingTimeInterval(8 * 60) }
        )
        let item = try #require(model.joinItem)

        await model.joinAndRecord(item)

        try await expectRecordingLinked(to: "Weekly Sync", fix: ready.fix)
    }

    @Test("joinAndRecord opens the link and records against the event")
    @MainActor
    func joinAndRecordWithLink() async throws {
        let ready = try await makeLaunchedFixture(location: "https://zoom.us/j/123")
        defer { ready.fix.cleanup() }
        var openedURLs: [URL] = []
        let model = MenuBarViewModel(
            core: ready.fix.core,
            urlOpener: { openedURLs.append($0) },
            now: { ready.start }
        )
        let item = try #require(model.joinItem)
        #expect(item.label == "Join & Record: Weekly Sync")

        await model.joinAndRecord(item)

        #expect(openedURLs.map(\.absoluteString) == ["https://zoom.us/j/123"])
        try await expectRecordingLinked(to: "Weekly Sync", fix: ready.fix)
    }

    @Test("joinAndRecord without a link only records against the event")
    @MainActor
    func recordWithoutLink() async throws {
        let ready = try await makeLaunchedFixture(location: nil)
        defer { ready.fix.cleanup() }
        var openedURLs: [URL] = []
        let model = MenuBarViewModel(
            core: ready.fix.core,
            urlOpener: { openedURLs.append($0) },
            now: { ready.start }
        )
        let item = try #require(model.joinItem)
        #expect(item.label == "Record: Weekly Sync")

        await model.joinAndRecord(item)

        #expect(openedURLs.isEmpty)
        try await expectRecordingLinked(to: "Weekly Sync", fix: ready.fix)
    }

    /// A launched core whose calendar holds one "Weekly Sync" meeting
    /// starting 3 minutes from now.
    @MainActor
    private func makeLaunchedFixture(
        location: String?,
        duration: TimeInterval = 30 * 60
    ) async throws -> (fix: CoreFixture, start: Date) {
        let start = Date().addingTimeInterval(3 * 60)
        let dto = makeDTO(
            eventIdentifier: "ev-sync",
            title: "Weekly Sync",
            start: start,
            end: start.addingTimeInterval(duration),
            location: location
        )
        let fix = try makeCoreFixture(
            calendarEventDTOs: [dto],
            calendarRefreshResult: dto,
            testName: "MenuBarJoinItem"
        )
        try await fix.store.updateSettings { $0.onboardingComplete = true }
        await fix.core.onLaunch()
        return (fix, start)
    }

    /// Removes the meeting from the calendar and refreshes as of
    /// `refreshAt`, as a calendar change after the meeting ended would.
    @MainActor
    private func dropFromCalendar(
        _ ready: (fix: CoreFixture, start: Date), refreshAt: Date
    ) async {
        ready.fix.fakeEventStore.eventDTOs = []
        await ready.fix.core.calendar.refreshUpcoming(
            window: DateInterval(start: refreshAt, duration: 24 * 3600)
        )
    }

    /// Stops the capture without `AppCore.stopRecording` finishing, the
    /// state while a stop is still finalizing: `isRecording` is already
    /// false but the run state hasn't returned to idle.
    @MainActor
    private func stopCaptureOnly(_ fix: CoreFixture) async {
        await fix.core.recording.stop()
        #expect(!fix.core.canStartRecording)
    }

    @MainActor
    private func expectRecordingLinked(
        to title: String, fix: CoreFixture
    ) async throws {
        #expect(fix.core.recording.state.isRecording)
        let meetingID = try #require(fix.core.recording.state.meetingID)
        let detail = try await fix.store.meetingDetail(id: meetingID)
        #expect(detail?.calendar?.title == title)
    }
}

// MARK: - Helpers

private func makeDTO(
    eventIdentifier: String = "ev-1",
    title: String = "Standup",
    start: Date,
    end: Date,
    attendeeCount: Int = 3,
    location: String? = "https://zoom.us/j/123"
) -> EKEventDTO {
    EKEventDTO(
        eventIdentifier: eventIdentifier,
        calendarItemIdentifier: "ci-\(eventIdentifier)",
        calendarItemExternalIdentifier: "ext-\(eventIdentifier)",
        occurrenceDate: start,
        title: title,
        startDate: start,
        endDate: end,
        isAllDay: false,
        location: location,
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
        attendeeCount: attendeeCount,
        attendees: [],
        organizer: nil
    )
}

private func makeEvent(
    id: String,
    title: String = "Standup",
    start: Date,
    duration: TimeInterval = 30 * 60,
    conferenceURL: URL? = URL(string: "https://zoom.us/j/123"),
    isMeetingLike: Bool = true
) -> CalendarEvent {
    CalendarEvent(
        id: id,
        title: title,
        start: start,
        end: start.addingTimeInterval(duration),
        conferencePlatform: conferenceURL == nil ? nil : "Zoom",
        conferenceURL: conferenceURL,
        attendeeCount: 3,
        calendarTitle: "Work",
        calendarColorHex: "#0066CC",
        isMeetingLike: isMeetingLike
    )
}
