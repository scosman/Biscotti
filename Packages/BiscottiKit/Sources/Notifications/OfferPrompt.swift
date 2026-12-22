import Foundation

/// One button on an offer prompt.
public struct OfferPromptButton: Sendable, Equatable {
    public let title: String

    /// The notification action this button stands for, so pressing it is
    /// handled exactly like the matching notification action.
    public let actionID: String

    public init(title: String, actionID: String) {
        self.title = title
        self.actionID = actionID
    }
}

/// A notification with an action (an offer to record, or the auto-stop
/// countdown) described for a presenter other than Notification Center:
/// the on-screen overlay.
///
/// Carries the same category and userInfo the system notification would, so
/// a response to the prompt goes through the code path a notification
/// response does.
public struct OfferPrompt: Sendable, Equatable, Identifiable {
    /// The request identifier the system notification for this offer uses.
    public let id: String
    public let categoryID: String
    public let userInfo: [String: String]

    public let title: String
    public let subtitle: String?

    /// Text that may be private (a calendar event's title). The overlay
    /// floats above everything, including a shared screen, so it shows this
    /// in place of `subtitle` only while the pointer is over the prompt.
    public let privateDetail: String?

    /// The app the meeting was detected in; nil for calendar offers.
    public let sourceBundleID: String?

    public let primary: OfferPromptButton
    public let secondary: OfferPromptButton?

    /// How long the prompt stays up before it closes itself. Nil lets the
    /// presenter use its default; the auto-stop countdown sets it to the
    /// time left before the recording stops.
    public let displaySeconds: TimeInterval?

    public init(
        id: String,
        categoryID: String,
        userInfo: [String: String],
        title: String,
        subtitle: String?,
        privateDetail: String? = nil,
        sourceBundleID: String?,
        primary: OfferPromptButton,
        secondary: OfferPromptButton?,
        displaySeconds: TimeInterval? = nil
    ) {
        self.id = id
        self.categoryID = categoryID
        self.userInfo = userInfo
        self.title = title
        self.subtitle = subtitle
        self.privateDetail = privateDetail
        self.sourceBundleID = sourceBundleID
        self.primary = primary
        self.secondary = secondary
        self.displaySeconds = displaySeconds
    }
}

/// How an offer prompt ended.
public enum OfferPromptOutcome: Sendable, Equatable {
    /// The user pressed a button.
    case action(id: String)

    /// The user closed the prompt.
    case dismissed

    /// The prompt closed itself after its display time ran out.
    case timedOut
}

/// Shows prompts on screen. Implemented by the overlay UI; tests
/// inject a fake.
@MainActor
public protocol OfferPromptPresenting: AnyObject {
    /// Shows `prompt`, replacing any prompt with the same `id`. `onOutcome`
    /// is called at most once, and never after `dismiss(promptID:)`.
    func show(
        _ prompt: OfferPrompt,
        onOutcome: @escaping @MainActor (OfferPromptOutcome) -> Void
    )

    /// Removes the prompt without reporting an outcome. No-op when it is
    /// not on screen.
    func dismiss(promptID: String)
}
