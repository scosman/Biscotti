import Foundation
import Notifications
import Observation

/// State of one on-screen prompt: what it shows, how much display time is
/// left, and how it ended.
///
/// Time only moves when `advance(by:)` is called, so the countdown is driven
/// by the overlay's ticker in the app and by plain calls in tests.
@MainActor
@Observable
public final class OfferOverlayModel {
    /// Display time for a prompt that does not set its own.
    public nonisolated static let defaultDisplaySeconds: TimeInterval = 20

    public let prompt: OfferPrompt

    /// Total display time, in seconds.
    public let displaySeconds: TimeInterval

    /// Display time left, in seconds. Never negative.
    public private(set) var remainingSeconds: TimeInterval

    /// While true the countdown stands still, so a prompt the user is
    /// reaching for does not close under the pointer. A prompt with a
    /// deadline of its own (the auto-stop countdown) never pauses: its bar
    /// has to match the moment the recording stops.
    public var isPointerInside = false

    /// Set once, when the prompt ends.
    public private(set) var outcome: OfferPromptOutcome?

    private let onOutcome: @MainActor (OfferPromptOutcome) -> Void

    public init(
        prompt: OfferPrompt,
        onOutcome: @escaping @MainActor (OfferPromptOutcome) -> Void
    ) {
        self.prompt = prompt
        let seconds = prompt.displaySeconds ?? Self.defaultDisplaySeconds
        displaySeconds = max(seconds, 0)
        remainingSeconds = max(seconds, 0)
        self.onOutcome = onOutcome
    }

    /// The second line of text: the private detail while the pointer is
    /// over the prompt, the neutral subtitle otherwise.
    public var visibleSubtitle: String? {
        if isPointerInside, let detail = prompt.privateDetail {
            return detail
        }
        return prompt.subtitle
    }

    /// Whether hovering holds the countdown.
    public var pausesOnHover: Bool {
        prompt.displaySeconds == nil
    }

    /// Fraction of the display time left, 1 at the start and 0 at the end.
    public var remainingFraction: Double {
        guard displaySeconds > 0 else { return 0 }
        return min(max(remainingSeconds / displaySeconds, 0), 1)
    }

    public var isFinished: Bool {
        outcome != nil
    }

    /// Moves the countdown forward by `seconds`. Ends the prompt with
    /// `.timedOut` when the display time runs out.
    public func advance(by seconds: TimeInterval) {
        guard !isFinished, seconds > 0 else { return }
        if isPointerInside, pausesOnHover { return }

        remainingSeconds = max(remainingSeconds - seconds, 0)
        if remainingSeconds == 0 {
            finish(.timedOut)
        }
    }

    /// Ends the prompt as timed out right away, whatever time is left and
    /// even while the pointer holds the countdown: a newer prompt is taking
    /// its place.
    public func expire() {
        guard !isFinished else { return }
        remainingSeconds = 0
        finish(.timedOut)
    }

    /// The user pressed `button`.
    public func press(_ button: OfferPromptButton) {
        finish(.action(id: button.actionID))
    }

    /// The user closed the prompt.
    public func close() {
        finish(.dismissed)
    }

    /// Ends the prompt without telling anyone: it was removed from outside
    /// (the offer no longer applies), so there is no outcome to report.
    public func cancel() {
        guard !isFinished else { return }
        outcome = .dismissed
    }

    private func finish(_ result: OfferPromptOutcome) {
        guard !isFinished else { return }
        outcome = result
        onOutcome(result)
    }
}
