import Foundation

/// The current navigation destination in the app.
public enum Route: Sendable, Equatable {
    /// The home / welcome screen (replaces Stage B `.empty`).
    case home

    /// A recording is in progress; show the recording screen.
    case recording

    /// The Meetings screen (list + detail). Selection state lives in
    /// `AppCore.meetingsSelection` and list visibility in
    /// `AppCore.isMeetingListVisible`, not in the route.
    case meetings

    /// An un-recorded upcoming calendar event (read-only preview), keyed by composite key.
    case event(String)

    /// In-window settings.
    case settings

    /// First-run onboarding (full-window takeover).
    case onboarding

    /// The Import screen (session-long import list).
    case importing
}
