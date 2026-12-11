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
import RecordingUI
import SettingsUI

/// View model for the app shell (NavigationSplitView wrapper).
///
/// Owns the sidebar state (upcoming, settings), the toolbar recording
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
    /// during cold launch before the core was ready. Only the first call
    /// fires it: a cancelled-and-rerun `.task` whose `core.onLaunch()`
    /// returns early must not signal readiness while the real launch is
    /// still in flight.
    @ObservationIgnored
    public var onLaunchCompletion: (@MainActor () -> Void)?

    /// Whether `onLaunch()` has already been called (first call = the one
    /// that performs the real launch inside `AppCore`).
    @ObservationIgnored
    private var didCallOnLaunch = false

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

    /// Upcoming meeting-like calendar events for the sidebar (capped at 6).
    /// Uses `displayedUpcoming` which filters out ended events and
    /// refreshes every minute via the minute-tick.
    public var upcomingEvents: [CalendarEvent] {
        Array(core.displayedUpcoming.prefix(6))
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

    /// Requests focus on the search field (Cmd+F).
    public func focusSearch() {
        core.focusSearch()
    }

    /// Routes to an upcoming event preview.
    public func selectEvent(_ key: String) {
        core.selectEvent(key)
    }

    /// Forwards toolbar search text to AppCore's meetings search.
    public func setMeetingsQuery(_ query: String) {
        core.setMeetingsQuery(query)
    }

    /// Called on app launch to run recovery and load data.
    public func onLaunch() async {
        let isFirstCall = !didCallOnLaunch
        didCallOnLaunch = true
        await core.onLaunch()
        if isFirstCall {
            let completion = onLaunchCompletion
            onLaunchCompletion = nil
            completion?()
        }
    }

    // MARK: - Link errors

    /// The pending app-link error driving the shell alert, if any.
    public var linkError: AppLinkError? {
        core.linkError
    }

    /// Dismisses the app-link error alert.
    public func dismissLinkError() {
        core.dismissLinkError()
    }

    // MARK: - Time formatting for upcoming events

    /// Formats a CalendarEvent's start time as coarse relative text
    /// ("in 2 days", "in 5h", "in 12m") or "now".
    /// Delegates to `TimeFormatting.coarseRelativeTimeText` (shared helper).
    public static func timeText(
        for event: CalendarEvent,
        relativeTo now: Date = Date()
    ) -> String {
        TimeFormatting.coarseRelativeTimeText(event.start, relativeTo: now)
    }

    /// Formats a CalendarEvent's start time relative to the
    /// minute-tick, ensuring the label refreshes every minute.
    public func tickTimeText(for event: CalendarEvent) -> String {
        TimeFormatting.coarseRelativeTimeText(
            event.start, relativeTo: core.minuteTick
        )
    }
}
