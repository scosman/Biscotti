import AppCore
import AppKit
import AudioImport
import Calendar
import DataStore
import DesignSystem
import Formatting
import Foundation
import HomeUI
import ImportUI
import MeetingDetailUI
import MeetingListUI
import OnboardingUI
import Recording
import RecordingUI
import SettingsUI

/// View model for the app shell (NavigationSplitView wrapper).
///
/// Owns the sidebar state (past meetings, upcoming, settings), the toolbar recording
/// button state, and routes the detail pane based on `AppCore.route`.
///
/// Child view models are created once and cached so they survive SwiftUI
/// re-evaluations.
@MainActor @Observable
public final class AppShellViewModel {
    private let core: AppCore

    // MARK: - Stable child view models

    /// The meeting-list view model (created once, never replaced).
    public let meetingListViewModel: MeetingListViewModel

    /// The recording-screen view model (created once, never replaced).
    public let recordingViewModel: RecordingViewModel

    /// The home view model (created once, never replaced).
    public let homeViewModel: HomeViewModel

    /// The settings view model (created once, never replaced).
    public let settingsViewModel: SettingsViewModel

    /// The onboarding view model (created once, never replaced).
    public let onboardingViewModel: OnboardingViewModel

    /// The import view model (created once, never replaced).
    public let importViewModel: ImportViewModel

    /// Shared state for the drop overlay and the window drop target.
    public let dropTarget = DropTargetModel()

    /// Cached meeting-detail view model, keyed by meeting ID.
    private var cachedDetailMeetingID: UUID?
    private var cachedDetailViewModel: MeetingDetailViewModel?

    /// Cached event-preview view model, keyed by event composite key.
    private var cachedEventPreviewKey: String?
    private var cachedEventPreviewViewModel: EventPreviewViewModel?

    /// Fired once, after the first `onLaunch()` completes, then cleared.
    /// The app delegate sets this so it can drain any URL that arrived
    /// during cold launch before the core was ready.
    @ObservationIgnored
    public var onLaunchCompletion: (@MainActor () -> Void)?

    /// The one real launch, started by the first `onLaunch()` call. Later
    /// callers await it. Unstructured so closing the window (which cancels
    /// its `.task`) can't cancel a launch in progress.
    @ObservationIgnored
    private var launchTask: Task<Void, Never>?

    public init(core: AppCore) {
        self.core = core
        meetingListViewModel = MeetingListViewModel(core: core)
        recordingViewModel = RecordingViewModel(core: core)
        homeViewModel = HomeViewModel(
            core: core,
            urlOpener: { NSWorkspace.shared.open($0) }
        )
        settingsViewModel = SettingsViewModel(core: core)
        onboardingViewModel = OnboardingViewModel(core: core)
        importViewModel = ImportViewModel(core: core)
    }

    /// Returns a stable `MeetingDetailViewModel` for the given meeting ID.
    /// Re-creates only when the ID changes.
    public func meetingDetailViewModel(
        for meetingID: UUID
    ) -> MeetingDetailViewModel {
        if let cached = cachedDetailViewModel,
           cachedDetailMeetingID == meetingID
        {
            return cached
        }
        let viewModel = MeetingDetailViewModel(
            core: core, meetingID: meetingID,
            urlOpener: { url in NSWorkspace.shared.open(url) }
        )
        cachedDetailMeetingID = meetingID
        cachedDetailViewModel = viewModel
        return viewModel
    }

    /// Returns a stable `EventPreviewViewModel` for the given event key.
    /// Re-creates only when the key changes.
    public func eventPreviewViewModel(
        for eventKey: String
    ) -> EventPreviewViewModel {
        if let cached = cachedEventPreviewViewModel,
           cachedEventPreviewKey == eventKey
        {
            return cached
        }
        let viewModel = EventPreviewViewModel(
            core: core,
            eventKey: eventKey,
            urlOpener: { url in NSWorkspace.shared.open(url) }
        )
        cachedEventPreviewKey = eventKey
        cachedEventPreviewViewModel = viewModel
        return viewModel
    }

    /// Whether the onboarding wizard is active (full-window takeover).
    public var showOnboarding: Bool {
        core.route == .onboarding
    }

    // MARK: - Recording state (toolbar button + sidebar)

    /// Whether a recording is currently in progress.
    public var isRecording: Bool {
        core.recording.state.isRecording
    }

    /// Formatted elapsed time for the toolbar recording button (e.g. "1:53"
    /// or "1:02:14" for recordings over an hour).
    public var recordingElapsedText: String {
        Self.formatElapsed(core.recording.state.elapsed)
    }

    /// The title of the meeting currently being recorded, for the sidebar
    /// "RECORDING NOW" row. Falls back to "Untitled Meeting" when not
    /// recording or when the summary is not yet loaded.
    public var recordingMeetingTitle: String {
        Self.deriveRecordingMeetingTitle(
            meetingID: core.recording.state.meetingID,
            summaries: core.summaries
        )
    }

    /// Pure derivation of the recording meeting title from meeting ID and
    /// summaries. Extracted for testability.
    nonisolated static func deriveRecordingMeetingTitle(
        meetingID: UUID?,
        summaries: [MeetingSummary]
    ) -> String {
        guard let id = meetingID,
              let summary = summaries.first(where: { $0.id == id })
        else {
            return "Untitled Meeting"
        }
        return summary.title
    }

    /// Formats a time interval as "M:SS" (under an hour) or "H:MM:SS".
    nonisolated static func formatElapsed(_ elapsed: TimeInterval) -> String {
        let totalSeconds = Int(elapsed)
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }

    /// Maximum rows shown in each of the sidebar's PAST MEETINGS and
    /// UPCOMING sections.
    nonisolated static let sidebarSectionLimit = 4

    /// The most recent meetings for the sidebar PAST MEETINGS section
    /// (newest-first, capped at `sidebarSectionLimit`). Excludes the meeting
    /// currently being recorded, which the RECORDING NOW section shows.
    public var pastMeetings: [MeetingSummary] {
        Self.derivePastMeetings(
            summaries: core.summaries,
            recordingMeetingID: core.recording.state.meetingID
        )
    }

    /// Pure derivation of the sidebar past-meetings list. Extracted for
    /// testability.
    nonisolated static func derivePastMeetings(
        summaries: [MeetingSummary],
        recordingMeetingID: UUID?
    ) -> [MeetingSummary] {
        Array(
            summaries
                .lazy
                .filter { $0.id != recordingMeetingID }
                .prefix(sidebarSectionLimit)
        )
    }

    /// Whether the given meeting is open full-width (list hidden) on the
    /// Meetings screen (drives the sidebar past-meeting row highlight).
    public func isPastMeetingRowHighlighted(_ id: UUID) -> Bool {
        core.route == .meetings
            && !core.isMeetingListVisible
            && core.meetingsSelection == [id]
    }

    /// Whether the sidebar "See all" row is highlighted: the Meetings
    /// screen with its list showing (browse or search).
    public var isSeeAllPastMeetingsSelected: Bool {
        core.route == .meetings && core.isMeetingListVisible
    }

    /// Whether the Meetings screen shows its list pane.
    public var isMeetingListVisible: Bool {
        core.isMeetingListVisible
    }

    /// Toggles the Meetings list pane (the toolbar button next to Home).
    public func toggleMeetingList() {
        core.setMeetingListVisible(!core.isMeetingListVisible)
    }

    /// Whether the toolbar's list toggle shows: only on the Meetings screen.
    public var showsMeetingListToggle: Bool {
        core.route == .meetings
    }

    /// Total number of meetings, including one being recorded (the sidebar
    /// "See all" count).
    public var pastMeetingsCount: Int {
        core.summaries.count
    }

    /// Whether the sidebar shows "See all": only when there are more
    /// meetings than the section lists.
    public var showsSeeAllPastMeetings: Bool {
        pastMeetingsCount > Self.sidebarSectionLimit
    }

    /// Second-line text for a sidebar past-meeting row (e.g. "Jun 9, 2026").
    public func pastMeetingDateText(for meeting: MeetingSummary) -> String {
        TimeFormatting.shortDate(meeting.date)
    }

    /// Upcoming meeting-like calendar events for the sidebar (capped at
    /// `sidebarSectionLimit`). Uses `displayedUpcoming` which filters out
    /// ended events and refreshes every minute via the minute-tick.
    public var upcomingEvents: [CalendarEvent] {
        Array(core.displayedUpcoming.prefix(Self.sidebarSectionLimit))
    }

    /// Whether the calendar has been authorized (shows/hides upcoming section).
    public var hasCalendarAccess: Bool {
        core.calendar.auth == .authorized
    }

    /// Whether a newer release is available (drives the settings-row dot).
    public var isUpdateAvailable: Bool {
        core.updateChecker.isUpdateAvailable
    }

    /// Whether the sidebar should show the upgrade prompt for Whisper users
    /// who never chose their engine intentionally.
    public var showUpgradePrompt: Bool {
        core.speechEngines.showUpgradePrompt
    }

    /// Called when the user taps the sidebar upgrade prompt. Sets the
    /// chosen-by-user flag and navigates to Settings with the speech
    /// model sheet open.
    public func handleUpgradePromptTapped() {
        Task {
            await core.speechEngines.handleUpgradePromptTapped()
        }
        core.showSettings()
        settingsViewModel.showSpeechModelsRequested = true
    }

    // MARK: - Welcome alert (generation upgrade)

    /// Whether the welcome alert should be presented. The alert shows
    /// on the first main-window appearance when both
    /// `sttGenerationWelcomeShown` and `sttEngineChosenInGeneration` are
    /// behind the current model generation.
    public var shouldShowWelcomeAlert: Bool {
        core.speechEngines.showWelcomeAlert
    }

    /// Drives the welcome alert sheet presentation from AppShellView.
    public var welcomeAlertPresented = false

    /// Set once per app-launch session so we never re-check after the
    /// alert has been shown (the persistence Task is async and may not
    /// have completed before a second check).
    @ObservationIgnored
    private var welcomeAlertChecked = false

    /// Call once after launch when the main window appears (not during
    /// onboarding). If the welcome alert should show, stamps it as
    /// shown and presents it.
    public func checkWelcomeAlert() {
        guard !welcomeAlertChecked else { return }
        guard !showOnboarding else { return }
        guard shouldShowWelcomeAlert else { return }
        welcomeAlertChecked = true
        welcomeAlertPresented = true
        Task {
            await core.speechEngines.markWelcomeAlertShown()
        }
    }

    /// "See New Models" tapped: navigate to Settings and open the
    /// model-choice sheet.
    public func welcomeAlertSeeModels() {
        welcomeAlertPresented = false
        core.showSettings()
        settingsViewModel.showSpeechModelsRequested = true
    }

    /// "Not Now" tapped or dismissed: close the alert.
    public func welcomeAlertDismiss() {
        welcomeAlertPresented = false
    }

    // MARK: - Detail routing

    /// The current route determining which detail view to show.
    public var route: Route {
        core.route
    }

    /// The currently selected meetings (for Meetings screen detail pane).
    public var meetingsSelection: Set<UUID> {
        core.meetingsSelection
    }

    /// The current meetings search query (for two-way sync with toolbar).
    public var meetingsQuery: String {
        core.meetingsQuery
    }

    /// Whether the current route is Home (used to disable the toolbar Home button).
    public var isHome: Bool {
        core.route == .home
    }

    /// Whether the current route is the recording page (used to disable
    /// the toolbar REC button when the user is already viewing it).
    public var isOnRecordingPage: Bool {
        core.route == .recording
    }

    /// Token that increments when the search field should gain focus
    /// (e.g. Cmd+F). The view observes this via `.onChange`.
    public var searchFocusToken: UInt {
        core.searchFocusToken
    }

    // MARK: - Actions

    /// Starts a new recording session.
    public func startRecording() async {
        await core.startRecording()
    }

    /// Navigates to the recording screen (toolbar recording button tap).
    public func showRecording() {
        core.navigateToRecording()
    }

    /// Routes to Home.
    public func showHome() {
        core.showHome()
    }

    /// Routes to the Meetings screen (browse mode, keep selection).
    public func showMeetings() {
        core.showMeetings()
    }

    /// Routes to Settings.
    public func showSettings() {
        core.showSettings()
    }

    // MARK: - Import

    /// Whether the import session is non-empty (drives sidebar row visibility).
    public var hasImportSession: Bool {
        core.audioImport.hasSession
    }

    /// Whether any import item is currently converting (drives sidebar spinner).
    public var isImportConverting: Bool {
        core.audioImport.isConverting
    }

    /// Routes to the Import screen.
    public func showImport() {
        core.showImport()
    }

    /// Adds entries to the import session and shows the Import screen.
    public func importFiles(_ entries: [ImportEntry]) {
        core.importFiles(entries)
    }

    /// Whether a File > Import request is pending (consumed by fileImporter).
    public var importPanelRequested: Bool {
        core.importPanelRequested
    }

    /// Clears the import panel request after the panel is presented.
    public func consumeImportPanelRequest() {
        core.consumeImportPanelRequest()
    }

    /// Runs recovery, starts background services, and loads data.
    ///
    /// The app delegate calls this at process launch, because a login launch
    /// may never show a window. The window's `.task` calls it too, and
    /// returns only once the launch has finished, whoever started it.
    public func onLaunch() async {
        if let launchTask {
            await launchTask.value
            return
        }
        let task = Task {
            await core.onLaunch()
            let completion = onLaunchCompletion
            onLaunchCompletion = nil
            completion?()
        }
        launchTask = task
        await task.value
    }
}

// MARK: - Forwarding (extracted for type_body_length)

public extension AppShellViewModel {
    /// Requests focus on the search field (Cmd+F).
    func focusSearch() {
        core.focusSearch()
    }

    /// Opens a past meeting on the Meetings screen with it selected.
    func selectMeeting(_ id: UUID) {
        core.select(id)
    }

    /// Routes to an upcoming event preview.
    func selectEvent(_ key: String) {
        core.selectEvent(key)
    }

    /// Forwards toolbar search text to AppCore's meetings search.
    func setMeetingsQuery(_ query: String) {
        core.setMeetingsQuery(query)
    }

    /// The pending app-link error driving the shell alert, if any.
    var linkError: AppLinkError? {
        core.linkError
    }

    /// Dismisses the app-link error alert.
    func dismissLinkError() {
        core.dismissLinkError()
    }

    /// Formats a CalendarEvent's start time as coarse relative text
    /// ("in 2 days", "in 5h", "in 12m") or "now".
    /// Delegates to `TimeFormatting.coarseRelativeTimeText` (shared helper).
    static func timeText(
        for event: CalendarEvent,
        relativeTo now: Date = Date()
    ) -> String {
        TimeFormatting.coarseRelativeTimeText(event.start, relativeTo: now)
    }

    /// Formats a CalendarEvent's start time relative to the
    /// minute-tick, ensuring the label refreshes every minute.
    func tickTimeText(for event: CalendarEvent) -> String {
        TimeFormatting.coarseRelativeTimeText(
            event.start, relativeTo: core.minuteTick
        )
    }
}

// MARK: - Sidebar recording status

public extension AppShellViewModel {
    /// The serious capture issue appended to the sidebar's "Recording"
    /// subtitle (e.g. "No mic audio"), or `nil` when there is none or no
    /// recording is in progress.
    var recordingStatusNote: String? {
        let state = core.recording.state
        guard state.isRecording else { return nil }
        return RecordingStatusText.seriousNote(
            pipelineState: state.pipelineState,
            warnings: state.warnings
        )
    }
}
