import AppCore
import AppKit
import Calendar
import DataStore
import DesignSystem
import Formatting
import Foundation
import Recording

/// View model for the `MenuBarExtra` content and label views.
///
/// Reads `AppCore` state (run state, upcoming events, recent meetings,
/// recording elapsed time) and projects it into display-ready values.
/// Actions delegate to `AppCore` methods.
@MainActor @Observable
public final class MenuBarViewModel {
    private let core: AppCore

    /// Closure that opens the main window and brings the app to the
    /// front (switching activation policy to `.regular`). Injected by
    /// the app target's `AppDelegate` at construction; the VM stays
    /// AppKit-free beyond `NSApplication.shared.terminate` and the
    /// default `NSWorkspace` URL opener.
    ///
    /// The closure routes through `AppDelegate.showMainWindow()` which
    /// is the single owner of `openWindow(id: "main")` + activation
    /// policy + `NSApp.activate()`.
    public let windowOpener: @MainActor () -> Void

    /// Opens a meeting's conference link for the menu's "Join & Record".
    private let urlOpener: (URL) -> Void

    /// The wall clock, injectable for tests.
    private let now: () -> Date

    public init(
        core: AppCore,
        windowOpener: @escaping @MainActor () -> Void = {},
        urlOpener: @escaping (URL) -> Void = { url in
            NSWorkspace.shared.open(url)
        },
        now: @escaping () -> Date = { Date() }
    ) {
        self.core = core
        self.windowOpener = windowOpener
        self.urlOpener = urlOpener
        self.now = now
    }

    // MARK: - Icon state

    /// The icon/label state for the MenuBarExtra.
    public enum IconState: Equatable {
        /// No recording, no imminent meeting.
        case idle
        /// A meeting-like event is within the configured lead time.
        case nextMeeting(title: String, timeText: String)
        /// Recording is active.
        case recording
    }

    /// The current icon state, derived from core state and the menu bar
    /// lead time setting.
    public var iconState: IconState {
        if case .recording = core.runState {
            return .recording
        }
        if core.recording.state.isRecording {
            return .recording
        }
        if let next = core.displayedUpcoming.first,
           core.menuBarLeadTime.shouldShowDetailedText(
               meetingStart: next.start, now: core.minuteTick
           )
        {
            let title = Self.truncateTitle(
                next.title, maxLength: 20
            )
            let time = Self.relativeTimeText(
                next.start, relativeTo: core.minuteTick
            )
            return .nextMeeting(title: title, timeText: time)
        }
        return .idle
    }

    /// Short text beside the menu bar icon for a serious capture issue
    /// while recording (e.g. "No mic audio"), or `nil`.
    public var recordingAlertText: String? {
        guard iconState == .recording else { return nil }
        return RecordingStatusText.seriousNote(
            pipelineState: core.recording.state.pipelineState,
            warnings: core.recording.state.warnings
        )
    }

    // MARK: - Body state

    /// Whether a recording is in progress.
    public var isRecording: Bool {
        core.recording.state.isRecording
    }

    /// Elapsed recording time formatted as "MM:SS".
    public var elapsedText: String {
        Self.formatElapsed(core.recording.state.elapsed)
    }

    /// The next 2 upcoming meeting-like events (ended events filtered out).
    public var upcomingEvents: [CalendarEvent] {
        Array(core.displayedUpcoming.prefix(2))
    }

    /// The last 2 recorded meetings.
    public var recentMeetings: [MeetingSummary] {
        Array(core.summaries.prefix(2))
    }

    /// The menu's "Join & Record" / "Record" item for a meeting that is
    /// about to start or just started, or `nil` when none is in the
    /// window or a recording is in progress or still finishing its stop.
    public var joinItem: JoinItem? {
        guard !isRecording, core.canStartRecording else { return nil }
        // Reading `minuteTick` re-renders the menu every minute, so the
        // item appears/disappears even while the menu stays open. The
        // window itself is checked against `now()` at evaluation time
        // (exact on each tick, since events start on minute boundaries).
        _ = core.minuteTick
        guard let event = Self.joinCandidate(
            in: core.menuBarJoinCandidates, now: now()
        ) else { return nil }
        return JoinItem(event: event)
    }

    /// SF Symbol name for the record/stop action in the menu body.
    public var recordActionIcon: String {
        isRecording ? "record.circle.fill" : "circle.dotted.circle"
    }

    // MARK: - Actions

    /// Start a new recording from the menu bar.
    public func startRecording() async {
        await core.startRecording()
    }

    /// Join (when the meeting has a link) and record the menu's
    /// next-meeting item, via the same path as the in-app button.
    public func joinAndRecord(_ item: JoinItem) async {
        await core.joinAndRecord(
            eventKey: item.eventKey,
            conferenceURL: item.conferenceURL,
            urlOpener: urlOpener
        )
    }

    /// Stop the current recording from the menu bar.
    public func stopRecording() async {
        await core.stopRecording()
    }

    /// Open the main window and navigate to an upcoming event's page.
    /// Sets the route FIRST (so the new window reflects the right page),
    /// then calls `windowOpener` which routes through
    /// `AppDelegate.showMainWindow()` (the single owner of
    /// `openWindow` + activate).
    public func openEvent(_ key: String) {
        core.selectEvent(key)
        windowOpener()
    }

    /// Open the main window and optionally navigate to a meeting.
    /// Sets the route FIRST (so the new window reflects the right page),
    /// then calls `windowOpener` which routes through
    /// `AppDelegate.showMainWindow()` (the single owner of
    /// `openWindow` + activate).
    public func openApp(meetingID: UUID? = nil) {
        if let meetingID {
            core.select(meetingID)
        } else {
            core.showHome()
        }
        windowOpener()
    }

    // TODO(see-all): add a 'See All' menu entry once a full upcoming/recent list page exists

    /// Quit the application. Called from the menu bar Quit button.
    /// The app target handles quit-while-recording via
    /// NSApplicationDelegate; this just triggers termination.
    public func quit() {
        NSApplication.shared.terminate(nil)
    }

    // MARK: - Formatting helpers (pure, testable)

    /// Truncates a title to maxLength, preserving word boundaries,
    /// appending ellipsis if truncated. The time portion is never
    /// truncated (it's a separate field).
    public nonisolated static func truncateTitle(
        _ title: String, maxLength: Int
    ) -> String {
        guard title.count > maxLength else { return title }
        let truncated = String(title.prefix(maxLength))
        if let lastSpace = truncated.lastIndex(of: " ") {
            return String(
                truncated[truncated.startIndex ..< lastSpace]
            ) + "\u{2026}"
        }
        return truncated + "\u{2026}"
    }

    /// Whether `now` falls in the menu's join window for an event:
    /// from `MeetingTiming.menuBarJoinLeadSeconds` before its start
    /// through `MeetingTiming.menuBarJoinGraceSeconds` after, inclusive.
    public nonisolated static func isInJoinWindow(
        start: Date, now: Date
    ) -> Bool {
        let sinceStart = now.timeIntervalSince(start)
        return sinceStart >= -MeetingTiming.menuBarJoinLeadSeconds
            && sinceStart <= MeetingTiming.menuBarJoinGraceSeconds
    }

    /// The earliest-starting meeting-like event in the join window.
    public nonisolated static func joinCandidate(
        in events: [CalendarEvent], now: Date
    ) -> CalendarEvent? {
        events
            .filter { event in
                event.isMeetingLike
                    && isInJoinWindow(start: event.start, now: now)
            }
            .min { $0.start < $1.start }
    }

    /// Formats a future date as relative text: "in 5m", "in 1h 12m".
    /// Delegates to `TimeFormatting.relativeTimeText` (shared helper).
    public nonisolated static func relativeTimeText(
        _ date: Date, relativeTo now: Date = Date()
    ) -> String {
        TimeFormatting.relativeTimeText(date, relativeTo: now)
    }

    /// Formats a CalendarEvent's start time relative to the
    /// minute-tick, ensuring the label refreshes every minute.
    public func tickTimeText(for event: CalendarEvent) -> String {
        TimeFormatting.relativeTimeText(
            event.start, relativeTo: core.minuteTick
        )
    }

    /// Formats a time interval as "MM:SS" or "H:MM:SS".
    public nonisolated static func formatElapsed(
        _ elapsed: TimeInterval
    ) -> String {
        let totalSeconds = Int(elapsed)
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(
                format: "%d:%02d:%02d", hours, minutes, seconds
            )
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }
}
