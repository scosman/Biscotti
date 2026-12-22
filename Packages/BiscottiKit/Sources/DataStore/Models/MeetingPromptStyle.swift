import Foundation

/// How Biscotti prompts the user to act on a meeting: the offer to record
/// and the auto-stop countdown.
///
/// Backed by a stored `String` in `AppSettings.meetingPromptStyleRaw`.
/// Shape mirrors `CalendarNotificationMode`.
public enum MeetingPromptStyle: String, CaseIterable, Sendable, Identifiable {
    /// A floating prompt at the top of the screen, with its buttons always
    /// visible and a bar showing how long it stays.
    case overlay

    /// A macOS notification.
    case notification

    public var id: String {
        rawValue
    }

    /// Human-readable label for the picker.
    public var displayText: String {
        switch self {
        case .overlay: "On-Screen Prompt"
        case .notification: "Notification"
        }
    }

    /// Stored-string -> enum, defaulting to `.overlay` for unknown values.
    public init(raw: String) {
        self = Self(rawValue: raw) ?? .overlay
    }
}
