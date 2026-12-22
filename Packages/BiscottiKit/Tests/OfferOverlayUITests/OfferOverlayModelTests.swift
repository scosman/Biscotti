import Foundation
import Notifications
import OfferOverlayUI
import Testing

private let record = OfferPromptButton(title: "Start Recording", actionID: "record")
private let join = OfferPromptButton(title: "Record & Join", actionID: "join")

private func makePrompt(
    displaySeconds: TimeInterval? = nil, privateDetail: String? = nil
) -> OfferPrompt {
    OfferPrompt(
        id: "prompt-1",
        categoryID: "category",
        userInfo: [:],
        title: "Meeting detected",
        subtitle: "Zoom",
        privateDetail: privateDetail,
        sourceBundleID: "us.zoom.xos",
        primary: join,
        secondary: record,
        displaySeconds: displaySeconds
    )
}

/// Collects the outcomes a model reports.
@MainActor
private final class Outcomes {
    var received: [OfferPromptOutcome] = []

    func model(displaySeconds: TimeInterval? = nil) -> OfferOverlayModel {
        OfferOverlayModel(prompt: makePrompt(displaySeconds: displaySeconds)) { [weak self] in
            self?.received.append($0)
        }
    }
}

@Suite("OfferOverlayModel")
struct OfferOverlayModelTests {
    @Test("A prompt without its own time uses the default")
    @MainActor
    func defaultDisplayTime() {
        let model = Outcomes().model()

        #expect(model.displaySeconds == OfferOverlayModel.defaultDisplaySeconds)
        #expect(model.remainingFraction == 1)
        #expect(!model.isFinished)
    }

    @Test("The bar drains in proportion to the time shown")
    @MainActor
    func fractionFollowsTime() {
        let model = Outcomes().model(displaySeconds: 10)

        model.advance(by: 2.5)
        #expect(model.remainingSeconds == 7.5)
        #expect(model.remainingFraction == 0.75)

        model.advance(by: 2.5)
        #expect(model.remainingFraction == 0.5)
    }

    @Test("Running out of time ends the prompt once, as timed out")
    @MainActor
    func timesOutOnce() {
        let outcomes = Outcomes()
        let model = outcomes.model(displaySeconds: 3)

        model.advance(by: 2)
        #expect(outcomes.received.isEmpty)

        model.advance(by: 5)
        model.advance(by: 5)

        #expect(outcomes.received == [.timedOut])
        #expect(model.remainingSeconds == 0)
        #expect(model.remainingFraction == 0)
        #expect(model.outcome == .timedOut)
    }

    @Test("Pressing a button reports that button's action")
    @MainActor
    func pressReportsAction() {
        let outcomes = Outcomes()
        let model = outcomes.model()

        model.press(record)

        #expect(outcomes.received == [.action(id: "record")])
    }

    @Test("Closing reports a dismissal")
    @MainActor
    func closeReportsDismissal() {
        let outcomes = Outcomes()
        let model = outcomes.model()

        model.close()

        #expect(outcomes.received == [.dismissed])
    }

    @Test("Only the first ending counts")
    @MainActor
    func firstEndingWins() {
        let outcomes = Outcomes()
        let model = outcomes.model(displaySeconds: 1)

        model.press(join)
        model.close()
        model.press(record)
        model.advance(by: 10)

        #expect(outcomes.received == [.action(id: "join")])
        #expect(model.remainingSeconds == 1)
    }

    @Test("The pointer holds an offer's countdown")
    @MainActor
    func hoverPausesOffer() {
        let outcomes = Outcomes()
        let model = outcomes.model()
        let before = model.remainingSeconds

        model.isPointerInside = true
        model.advance(by: 100)
        #expect(model.remainingSeconds == before)
        #expect(outcomes.received.isEmpty)

        model.isPointerInside = false
        model.advance(by: 1)
        #expect(model.remainingSeconds == before - 1)
    }

    @Test("A prompt with its own deadline does not pause on hover")
    @MainActor
    func hoverDoesNotPauseDeadline() {
        let outcomes = Outcomes()
        let model = outcomes.model(displaySeconds: 10)

        model.isPointerInside = true
        model.advance(by: 4)
        #expect(model.remainingSeconds == 6)

        model.advance(by: 6)
        #expect(outcomes.received == [.timedOut])
    }

    @Test("Cancelling ends the prompt without reporting anything")
    @MainActor
    func cancelIsSilent() {
        let outcomes = Outcomes()
        let model = outcomes.model(displaySeconds: 5)

        model.cancel()
        model.press(record)
        model.advance(by: 10)

        #expect(outcomes.received.isEmpty)
        #expect(model.isFinished)
    }

    @Test("Expiring times the prompt out even while the pointer holds it")
    @MainActor
    func expireIgnoresHover() {
        let outcomes = Outcomes()
        let model = outcomes.model()
        model.isPointerInside = true

        model.expire()
        model.expire()

        #expect(outcomes.received == [.timedOut])
        #expect(model.remainingFraction == 0)
    }

    @Test("Private text is shown only while the pointer is over the prompt")
    @MainActor
    func privateDetailNeedsHover() {
        let model = OfferOverlayModel(
            prompt: makePrompt(privateDetail: "Board review")
        ) { _ in }

        #expect(model.visibleSubtitle == "Zoom")

        model.isPointerInside = true
        #expect(model.visibleSubtitle == "Board review")

        model.isPointerInside = false
        #expect(model.visibleSubtitle == "Zoom")
    }

    @Test("Without private text, hovering does not change the subtitle")
    @MainActor
    func hoverKeepsPlainSubtitle() {
        let model = Outcomes().model()

        model.isPointerInside = true

        #expect(model.visibleSubtitle == "Zoom")
    }

    @Test("Zero or negative time steps do nothing")
    @MainActor
    func ignoresNonPositiveSteps() {
        let outcomes = Outcomes()
        let model = outcomes.model(displaySeconds: 5)

        model.advance(by: 0)
        model.advance(by: -3)

        #expect(model.remainingSeconds == 5)
        #expect(outcomes.received.isEmpty)
    }

    @Test("A prompt with no time left ends on the first tick")
    @MainActor
    func zeroDisplayTime() {
        let outcomes = Outcomes()
        let model = outcomes.model(displaySeconds: 0)

        #expect(model.remainingFraction == 0)
        model.advance(by: 0.03)

        #expect(outcomes.received == [.timedOut])
    }
}
