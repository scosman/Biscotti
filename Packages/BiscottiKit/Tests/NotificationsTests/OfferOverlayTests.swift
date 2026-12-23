import Foundation
import Testing
import UserNotifications
@testable import Notifications

/// Records what the service asks the overlay to do and lets a test end a
/// prompt the way a user (or the timer) would.
@MainActor
final class FakeOfferPresenter: OfferPromptPresenting {
    private(set) var shown: [OfferPrompt] = []
    private(set) var dismissedIDs: [String] = []
    private var outcomes: [String: @MainActor (OfferPromptOutcome) -> Void] = [:]

    func show(
        _ prompt: OfferPrompt,
        onOutcome: @escaping @MainActor (OfferPromptOutcome) -> Void
    ) {
        shown.append(prompt)
        outcomes[prompt.id] = onOutcome
    }

    func dismiss(promptID: String) {
        dismissedIDs.append(promptID)
        outcomes[promptID] = nil
    }

    /// Ends the prompt with `outcome`, as the overlay would.
    func finish(_ promptID: String, with outcome: OfferPromptOutcome) {
        outcomes.removeValue(forKey: promptID)?(outcome)
    }
}

@MainActor
private struct Fixture {
    let center = FakeNotificationCenter()
    let presenter = FakeOfferPresenter()
    let service: NotificationService

    init(overlay: Bool = true) {
        service = NotificationService(provider: center)
        service.offerPresenter = presenter
        service.presentsOffersAsOverlay = overlay
    }
}

/// A button press as the app's handler receives it.
private struct ForwardedPress {
    let categoryID: String
    let actionID: String
    let userInfo: [String: String]
}

private let zoom = NotificationKind.adHocDetected(bundleID: "us.zoom.xos", appName: "Zoom")

private func calendarOffer(joinURL: URL? = nil) -> NotificationKind {
    .meetingStarting(
        eventKey: "event-1",
        title: "Weekly Sync",
        joinURL: joinURL,
        start: Date(timeIntervalSince1970: 1_800_000_000)
    )
}

@Suite("Overlay offers")
struct OfferOverlayTests {
    @Test("An ad-hoc offer goes to the overlay, not to Notification Center")
    @MainActor
    func adHocUsesOverlay() async {
        let fix = Fixture()

        await fix.service.present(zoom)

        #expect(fix.center.addedRequests.isEmpty)
        #expect(fix.presenter.shown.count == 1)
        let prompt = fix.presenter.shown[0]
        #expect(prompt.title == "Meeting detected")
        #expect(prompt.subtitle == "Zoom")
        #expect(prompt.privateDetail == nil)
        #expect(prompt.sourceBundleID == "us.zoom.xos")
        #expect(prompt.button.title == "Start Recording")
    }

    @Test("The overlay does not need notification permission")
    @MainActor
    func overlayIgnoresNotificationAuthorization() async {
        let fix = Fixture()
        fix.center.currentStatus = .denied

        await fix.service.present(zoom)

        #expect(fix.presenter.shown.count == 1)
    }

    @Test("A calendar offer with a join link offers Record & Join")
    @MainActor
    func calendarOfferWithJoinLink() async throws {
        let fix = Fixture()
        let url = try #require(URL(string: "https://example.com/call"))

        await fix.service.present(calendarOffer(joinURL: url))

        let prompt = try #require(fix.presenter.shown.first)
        #expect(prompt.title == "Meeting starting")
        #expect(prompt.subtitle == "From your calendar")
        #expect(prompt.privateDetail == "Weekly Sync")
        #expect(prompt.button.title == "Record & Join")
        #expect(prompt.categoryID == "biscotti.meeting-starting-with-join")
        #expect(prompt.userInfo["biscotti.joinURL"] == "https://example.com/call")
        #expect(prompt.userInfo["biscotti.eventKey"] == "event-1")
    }

    @Test("A calendar offer without a join link offers Start Recording")
    @MainActor
    func calendarOfferWithoutJoinLink() async throws {
        let fix = Fixture()

        await fix.service.present(calendarOffer())

        let prompt = try #require(fix.presenter.shown.first)
        #expect(prompt.button.title == "Start Recording")
        #expect(prompt.categoryID == "biscotti.meeting-starting")
    }

    @Test("The stop countdown is shown for exactly the time left")
    @MainActor
    func countdownUsesOverlay() async throws {
        let fix = Fixture()
        let meetingID = UUID()

        await fix.service.present(.stopCountdown(meetingID: meetingID, secondsRemaining: 10))

        #expect(fix.center.addedRequests.isEmpty)
        let prompt = try #require(fix.presenter.shown.first)
        #expect(prompt.displaySeconds == 10)
        #expect(prompt.button.title == "Keep Recording")
        #expect(prompt.categoryID == "biscotti.stop-countdown")
        #expect(prompt.userInfo["biscotti.meetingID"] == meetingID.uuidString)
    }

    @Test("Offers to record leave the display time to the presenter")
    @MainActor
    func offersUseDefaultDisplayTime() async {
        let fix = Fixture()

        await fix.service.present(zoom)
        await fix.service.present(calendarOffer())

        #expect(fix.presenter.shown.map(\.displaySeconds) == [nil, nil])
    }

    @Test("Keep Recording on the countdown overlay emits the action")
    @MainActor
    func countdownKeepRecording() async throws {
        let fix = Fixture()
        let meetingID = UUID()
        var actions = fix.service.actions().makeAsyncIterator()
        await fix.service.present(.stopCountdown(meetingID: meetingID, secondsRemaining: 10))
        let prompt = try #require(fix.presenter.shown.first)

        fix.presenter.finish(prompt.id, with: .action(id: prompt.button.actionID))

        #expect(await actions.next() == .keepRecording(meetingID: meetingID))
    }

    @Test("A countdown that runs out leaves nothing in Notification Center")
    @MainActor
    func countdownTimeoutPostsNothing() async throws {
        let fix = Fixture()
        await fix.service.present(.stopCountdown(meetingID: UUID(), secondsRemaining: 10))
        let prompt = try #require(fix.presenter.shown.first)

        fix.presenter.finish(prompt.id, with: .timedOut)
        await fix.service.waitForPendingFallbacks()

        #expect(fix.center.addedRequests.isEmpty)
    }

    @Test("Cancelling the countdown removes its overlay")
    @MainActor
    func cancelCountdownDismissesOverlay() async throws {
        let fix = Fixture()
        let meetingID = UUID()
        await fix.service.present(.stopCountdown(meetingID: meetingID, secondsRemaining: 10))
        await fix.service.present(zoom)
        let countdownID = try #require(fix.presenter.shown.first?.id)

        await fix.service.cancelCountdown(meetingID: meetingID)

        #expect(fix.presenter.dismissedIDs == [countdownID])
    }

    @Test("With the overlay off, offers are system notifications")
    @MainActor
    func overlayOffUsesNotifications() async {
        let fix = Fixture(overlay: false)

        await fix.service.present(zoom)

        #expect(fix.presenter.shown.isEmpty)
        #expect(fix.center.addedRequests.count == 1)
        #expect(fix.center.addedRequests[0].content.interruptionLevel == .timeSensitive)
    }

    @Test("Without a presenter, offers fall back to system notifications")
    @MainActor
    func noPresenterUsesNotifications() async {
        let fix = Fixture()
        fix.service.offerPresenter = nil

        await fix.service.present(zoom)

        #expect(fix.center.addedRequests.count == 1)
    }

    @Test("Pressing the button is handled like the notification action")
    @MainActor
    func buttonPressEmitsAction() async throws {
        let fix = Fixture()
        var actions = fix.service.actions().makeAsyncIterator()
        await fix.service.present(calendarOffer())
        let prompt = try #require(fix.presenter.shown.first)

        fix.presenter.finish(prompt.id, with: .action(id: prompt.button.actionID))

        #expect(await actions.next() == .openAndRecord(eventKey: "event-1"))
        #expect(fix.center.addedRequests.isEmpty)
    }

    @Test("A button press goes to the app's handler when one is set")
    @MainActor
    func buttonPressUsesAppHandler() async throws {
        let fix = Fixture()
        var received: [ForwardedPress] = []
        fix.service.offerActionHandler = {
            received.append(ForwardedPress(categoryID: $0, actionID: $1, userInfo: $2))
        }
        await fix.service.present(zoom)
        let prompt = try #require(fix.presenter.shown.first)

        fix.presenter.finish(prompt.id, with: .action(id: prompt.button.actionID))

        #expect(received.count == 1)
        #expect(received[0].categoryID == "biscotti.ad-hoc-detected")
        #expect(received[0].actionID == "biscotti.action.record")
        #expect(received[0].userInfo["biscotti.bundleID"] == "us.zoom.xos")
    }

    @Test("A timed-out offer is kept quietly in Notification Center")
    @MainActor
    func timeoutPostsQuietNotification() async throws {
        let fix = Fixture()
        await fix.service.present(zoom)
        let prompt = try #require(fix.presenter.shown.first)

        fix.presenter.finish(prompt.id, with: .timedOut)
        await fix.service.waitForPendingFallbacks()

        let request = try #require(fix.center.addedRequests.first)
        #expect(request.identifier == prompt.id)
        #expect(request.content.interruptionLevel == .passive)
        #expect(request.content.categoryIdentifier == "biscotti.ad-hoc-detected")
    }

    @Test("A timed-out ad-hoc offer is still removed when recording starts")
    @MainActor
    func timedOutOfferIsCancellable() async throws {
        let fix = Fixture()
        await fix.service.present(zoom)
        let prompt = try #require(fix.presenter.shown.first)
        fix.presenter.finish(prompt.id, with: .timedOut)
        await fix.service.waitForPendingFallbacks()

        await fix.service.cancelAdHocDetected()

        #expect(fix.center.removedDeliveredIDs == [[prompt.id]])
    }

    @Test("An offer cancelled right after it timed out is not put back")
    @MainActor
    func cancelBeatsTimeoutFallback() async throws {
        let fix = Fixture()
        await fix.service.present(zoom)
        let prompt = try #require(fix.presenter.shown.first)

        fix.presenter.finish(prompt.id, with: .timedOut)
        await fix.service.cancelAdHocDetected(bundleID: "us.zoom.xos")
        await fix.service.waitForPendingFallbacks()

        #expect(fix.center.addedRequests.isEmpty)
    }

    @Test("A bulk cancel also drops a pending timeout fallback")
    @MainActor
    func bulkCancelBeatsTimeoutFallback() async throws {
        let fix = Fixture()
        await fix.service.present(calendarOffer())
        let prompt = try #require(fix.presenter.shown.first)

        fix.presenter.finish(prompt.id, with: .timedOut)
        await fix.service.cancelAllMeetingStarting()
        await fix.service.waitForPendingFallbacks()

        #expect(fix.center.addedRequests.isEmpty)
    }

    @Test("A timed-out offer shown again keeps its second quiet notification")
    @MainActor
    func repeatedOfferKeepsLatestFallback() async throws {
        let fix = Fixture()

        // First offer times out and is cancelled before its post runs.
        await fix.service.present(zoom)
        let first = try #require(fix.presenter.shown.first)
        fix.presenter.finish(first.id, with: .timedOut)
        await fix.service.cancelAdHocDetected(bundleID: "us.zoom.xos")

        // The same app is detected again and that offer times out too.
        await fix.service.present(zoom)
        fix.presenter.finish(first.id, with: .timedOut)
        await fix.service.waitForPendingFallbacks()

        // Only the second offer was posted: the first was cancelled in time.
        #expect(fix.center.addedRequests.count == 1)
        #expect(fix.center.addedRequests.first?.identifier == first.id)
        // The surviving notification is still tracked, so a later cancel removes it.
        let removalsBefore = fix.center.removedDeliveredIDs.count
        await fix.service.cancelAdHocDetected()
        #expect(fix.center.removedDeliveredIDs.count == removalsBefore + 1)
    }

    @Test("A closed offer leaves nothing behind")
    @MainActor
    func dismissPostsNothing() async throws {
        let fix = Fixture()
        await fix.service.present(zoom)
        let prompt = try #require(fix.presenter.shown.first)

        fix.presenter.finish(prompt.id, with: .dismissed)
        await fix.service.waitForPendingFallbacks()

        #expect(fix.center.addedRequests.isEmpty)
    }
}

/// A notification center whose first `add` parks until the test releases
/// it, to model a submission still in flight.
private final class GatedNotificationCenter: NotificationCenterProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var gate: CheckedContinuation<Void, Never>?
    private var parkedOnce = false
    private var added: [String] = []
    private var removed: [[String]] = []

    var addedIdentifiers: [String] {
        lock.withLock { added }
    }

    var removedDelivered: [[String]] {
        lock.withLock { removed }
    }

    var isParked: Bool {
        lock.withLock { gate != nil }
    }

    func release() {
        lock.withLock { gate.take() }?.resume()
    }

    func requestAuthorization() async throws -> Bool {
        true
    }

    func setCategories(_: Set<UNNotificationCategory>) {}

    func add(_ request: UNNotificationRequest) async throws {
        let identifier = request.identifier
        let shouldPark = lock.withLock {
            if parkedOnce { return false }
            parkedOnce = true
            return true
        }
        if shouldPark {
            await withCheckedContinuation { continuation in
                lock.withLock { gate = continuation }
            }
        }
        lock.withLock { added.append(identifier) }
    }

    func removePendingRequests(withIdentifiers _: [String]) {}

    func removeDeliveredNotifications(withIdentifiers ids: [String]) {
        lock.withLock { removed.append(ids) }
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        .authorized
    }

    func alertStyle() async -> UNAlertStyle {
        .banner
    }

    func deliveredNotifications() async -> [DeliveredNotification] {
        []
    }
}

/// What a test needs to keep driving an offer whose submission is parked.
@MainActor
private struct ParkedContext {
    let service: NotificationService
    let center: GatedNotificationCenter
    let presenter: FakeOfferPresenter
    let promptID: String
}

@Suite("Overlay offers — overlapping fallbacks")
struct OfferOverlayOverlapTests {
    /// A service on a gated center, with one offer timed out and its
    /// submission parked inside `add`.
    @MainActor
    private func parkedSubmission() async throws -> ParkedContext {
        let center = GatedNotificationCenter()
        let presenter = FakeOfferPresenter()
        let service = NotificationService(provider: center)
        service.offerPresenter = presenter
        service.presentsOffersAsOverlay = true

        await service.present(zoom)
        let promptID = try #require(presenter.shown.first?.id)
        presenter.finish(promptID, with: .timedOut)
        for _ in 0 ..< 400 where !center.isParked {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(center.isParked)
        return ParkedContext(
            service: service, center: center, presenter: presenter, promptID: promptID
        )
    }

    @Test("A newer offer waits for the older submission and then replaces it")
    @MainActor
    func newerOfferWaitsItsTurn() async throws {
        let context = try await parkedSubmission()
        let (service, center) = (context.service, context.center)

        // The parked offer is cancelled; the same app is offered again and
        // that offer times out while the first submission is still parked.
        await service.cancelAdHocDetected(bundleID: "us.zoom.xos")
        await service.present(zoom)
        context.presenter.finish(context.promptID, with: .timedOut)
        try? await Task.sleep(for: .milliseconds(60))

        // The second submission has not jumped the queue.
        #expect(center.addedIdentifiers.isEmpty)
        let removalsBeforeRelease = center.removedDelivered.count

        center.release()
        await service.waitForPendingFallbacks()

        // The cancelled offer's request landed and was taken back out, then
        // the newer offer posted its own.
        #expect(center.addedIdentifiers == [context.promptID, context.promptID])
        #expect(center.removedDelivered.count == removalsBeforeRelease + 1)
        #expect(center.removedDelivered.last == [context.promptID])

        // The surviving notification is the newer offer's and is tracked.
        await service.cancelAdHocDetected()
        #expect(center.removedDelivered.last == [context.promptID])
    }

    @Test("Two cancelled offers in a row leave nothing behind")
    @MainActor
    func bothOffersCancelled() async throws {
        let context = try await parkedSubmission()
        let (service, center) = (context.service, context.center)

        // First offer cancelled in flight; second offered, timed out and
        // cancelled as well, all before the first submission finishes.
        await service.cancelAdHocDetected(bundleID: "us.zoom.xos")
        await service.present(zoom)
        context.presenter.finish(context.promptID, with: .timedOut)
        await service.cancelAdHocDetected(bundleID: "us.zoom.xos")
        let removalsBeforeRelease = center.removedDelivered.count

        center.release()
        await service.waitForPendingFallbacks()

        // The first submission landed and was taken back out; the second
        // was never submitted.
        #expect(center.addedIdentifiers == [context.promptID])
        #expect(center.removedDelivered.count == removalsBeforeRelease + 1)
        #expect(center.removedDelivered.last == [context.promptID])
    }

    @Test("A submission cancelled in flight, with nothing newer, is taken back out")
    @MainActor
    func cancelledInFlightIsRemoved() async throws {
        let context = try await parkedSubmission()
        let (service, center) = (context.service, context.center)

        await service.cancelAdHocDetected(bundleID: "us.zoom.xos")
        let removalsBeforeRelease = center.removedDelivered.count

        center.release()
        await service.waitForPendingFallbacks()

        #expect(center.removedDelivered.count == removalsBeforeRelease + 1)
        #expect(center.removedDelivered.last == [context.promptID])
    }
}

@Suite("Overlay offers — cancellation")
struct OfferOverlayCancellationTests {
    @Test("Starting a recording removes the ad-hoc overlay")
    @MainActor
    func cancelAdHocDismissesOverlay() async throws {
        let fix = Fixture()
        await fix.service.present(zoom)
        await fix.service.present(calendarOffer())
        let adHocID = try #require(fix.presenter.shown.first?.id)

        await fix.service.cancelAdHocDetected()

        #expect(fix.presenter.dismissedIDs == [adHocID])
    }

    @Test("A meeting app that stops removes only its own overlay")
    @MainActor
    func cancelAdHocByBundleID() async {
        let fix = Fixture()
        await fix.service.present(zoom)
        await fix.service.present(.adHocDetected(bundleID: "com.apple.Safari", appName: "Safari"))

        await fix.service.cancelAdHocDetected(bundleID: "com.apple.Safari")

        #expect(fix.presenter.dismissedIDs == ["biscotti.notif.adhoc.com.apple.Safari"])
    }

    @Test("Cancelling a calendar offer removes its overlay")
    @MainActor
    func cancelMeetingStartingDismissesOverlay() async throws {
        let fix = Fixture()
        await fix.service.present(calendarOffer())
        await fix.service.present(zoom)
        let calendarID = try #require(fix.presenter.shown.first?.id)

        await fix.service.cancelMeetingStarting(eventKey: "event-1")

        #expect(fix.presenter.dismissedIDs == [calendarID])
    }

    @Test("Cancelling all calendar offers leaves the ad-hoc overlay")
    @MainActor
    func cancelAllMeetingStartingDismissesOverlays() async throws {
        let fix = Fixture()
        await fix.service.present(calendarOffer())
        await fix.service.present(zoom)
        let calendarID = try #require(fix.presenter.shown.first?.id)

        await fix.service.cancelAllMeetingStarting()

        #expect(fix.presenter.dismissedIDs == [calendarID])
    }

    @Test("An outcome that arrives after a cancel is ignored")
    @MainActor
    func outcomeAfterCancelIsIgnored() async {
        let fix = Fixture()
        var received = 0
        fix.service.offerActionHandler = { _, _, _ in received += 1 }
        // A presenter that keeps the callback alive past dismiss, to model
        // a button press already in flight when the cancel lands.
        final class LatePresenter: OfferPromptPresenting {
            var callback: (@MainActor (OfferPromptOutcome) -> Void)?
            func show(_: OfferPrompt, onOutcome: @escaping @MainActor (OfferPromptOutcome) -> Void) {
                callback = onOutcome
            }

            func dismiss(promptID _: String) {}
        }
        let late = LatePresenter()
        fix.service.offerPresenter = late
        await fix.service.present(zoom)

        await fix.service.cancelAdHocDetected()
        late.callback?(.action(id: "biscotti.action.record"))
        late.callback?(.timedOut)
        await fix.service.waitForPendingFallbacks()

        #expect(received == 0)
        #expect(fix.center.addedRequests.isEmpty)
    }
}
