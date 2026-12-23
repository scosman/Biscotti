import Foundation
import os
import UserNotifications

/// A delivered "offer to record" notification, parsed. Other kinds are not reported.
public enum DeliveredOfferNotification: Equatable, Sendable {
    case meetingStarting(eventKey: String, meetingStart: Date)
    case adHocDetected(bundleID: String)
}

/// Manages notification lifecycle: authorization, presentation, countdown cancellation,
/// and the typed action stream consumed by AppCore.
///
/// This module **presents and reports intent only**; `AppCore` performs the action.
@MainActor
public final class NotificationService {
    private let provider: any NotificationCenterProviding
    private let logger = Logger(
        subsystem: "net.scosman.biscotti",
        category: "Notifications"
    )

    /// Cached authorization status. Updated after `requestAuthorization()` and
    /// before each `present` call.
    private var cachedAuthStatus: UNAuthorizationStatus?

    /// The stream continuation for `actions()`. Created lazily on first call.
    private var continuation: AsyncStream<NotificationAction>.Continuation?
    private var stream: AsyncStream<NotificationAction>?

    /// Tracks presented ad-hoc notification identifiers so `cancelAdHocDetected()`
    /// can remove them from both pending and delivered.
    private var presentedAdHocIDs: Set<String> = []

    /// Shows prompts on screen instead of in Notification Center. Used only
    /// while `presentsOffersAsOverlay` is true.
    public var offerPresenter: (any OfferPromptPresenting)?

    /// Whether offers to record and the auto-stop countdown are shown by
    /// `offerPresenter` rather than posted as system notifications.
    public var presentsOffersAsOverlay = false

    /// Receives a button press on an overlay offer as the category, action
    /// and userInfo of the equivalent notification response. The app target
    /// sets this to the handler its notification delegate uses, so both
    /// surfaces behave the same. When nil, the press goes straight to
    /// `handleResponseValues`.
    public var offerActionHandler: (
        @MainActor (_ categoryID: String, _ actionID: String, _ userInfo: [String: String]) -> Void
    )?

    /// Offers currently shown by `offerPresenter`, keyed by prompt ID.
    private var overlayOffers: [String: NotificationKind] = [:]

    /// Timed-out overlay offers whose quiet notification is still being
    /// posted, keyed by request identifier. A cancel removes the entry, and
    /// the post checks it, so a cancelled offer is never put back. The
    /// generation tells one offer's submission from a later one with the
    /// same identifier.
    private var pendingFallbacks: [String: PendingFallback] = [:]
    private var fallbackGeneration = 0

    /// The most recent submission for each identifier. A new submission for
    /// the same identifier waits for it, so submissions and their cleanup
    /// never overlap and always finish in the order the offers were made.
    private var lastFallbackTask: [String: (generation: Int, task: Task<Void, Never>)] = [:]

    /// The submissions still running, by generation.
    private var fallbackTasks: [Int: Task<Void, Never>] = [:]

    /// Creates the service, registers categories, and prepares the action stream.
    ///
    /// - Parameter provider: The notification center seam (defaults to the live
    ///   `UNUserNotificationCenter` wrapper).
    public init(
        provider: any NotificationCenterProviding = LiveNotificationCenter()
    ) {
        self.provider = provider
        registerCategories()
    }

    // MARK: - Authorization

    /// Requests notification authorization (alert only, no sound).
    /// Returns `true` if granted. Safe to call multiple times.
    public func requestAuthorization() async -> Bool {
        logger.info("requestAuthorization: entry, options=[.alert]")
        do {
            let granted = try await provider.requestAuthorization()
            cachedAuthStatus = granted ? .authorized : .denied
            logger.info(
                "requestAuthorization: result granted=\(granted)"
            )
            return granted
        } catch {
            logger.error(
                "requestAuthorization: threw error: \(error)"
            )
            cachedAuthStatus = .denied
            return false
        }
    }

    /// Queries the live notification authorization status from the system.
    /// Returns `true` if currently authorized (any flavor), `false` otherwise.
    /// Also refreshes the internal cache.
    public func isCurrentlyAuthorized() async -> Bool {
        let status = await provider.authorizationStatus()
        cachedAuthStatus = status
        switch status {
        case .authorized, .provisional, .ephemeral:
            return true
        case .denied, .notDetermined:
            return false
        @unknown default:
            return false
        }
    }

    /// Whether the user has explicitly denied notifications (vs. never asked).
    public func isDenied() async -> Bool {
        let status = await provider.authorizationStatus()
        cachedAuthStatus = status
        return status == .denied
    }

    // MARK: - Alert style

    /// Returns the current macOS notification alert style for Biscotti,
    /// mapped to the app's `NotificationAlertStyle` enum.
    public func currentAlertStyle() async -> NotificationAlertStyle {
        switch await provider.alertStyle() {
        case .none: .none
        case .banner: .banner
        case .alert: .alert
        @unknown default: .banner
        }
    }

    // MARK: - Presentation

    /// Presents the given kind on the overlay when `presentsOffersAsOverlay`
    /// is on and a presenter is set, and as a system notification otherwise.
    public func present(_ kind: NotificationKind) async {
        if presentsOffersAsOverlay, let offerPresenter {
            let prompt = makeOfferPrompt(for: kind)
            overlayOffers[prompt.id] = kind
            logger.info("present: showing overlay offer \(prompt.id)")
            offerPresenter.show(prompt) { [weak self] outcome in
                self?.handleOfferOutcome(outcome, prompt: prompt, kind: kind)
            }
            return
        }

        await postNotification(for: kind, quiet: false)
    }

    /// Removes the stop-countdown notification.
    /// Always executes regardless of auth status (cleanup is always valid).
    public func cancelCountdown(meetingID: UUID) async {
        let identifier = countdownRequestIdentifier(meetingID: meetingID)
        dismissOverlayOffers { $0.offerPromptID == identifier }
        provider.removePendingRequests(withIdentifiers: [identifier])
        provider.removeDeliveredNotifications(withIdentifiers: [identifier])
    }

    /// Removes any lingering meeting-detected notifications (pending + delivered).
    /// Called when a recording starts so stale ad-hoc banners don't persist on screen.
    public func cancelAdHocDetected() async {
        dismissOverlayOffers { kind in
            if case .adHocDetected = kind { true } else { false }
        }
        guard !presentedAdHocIDs.isEmpty else { return }
        let ids = Array(presentedAdHocIDs)
        provider.removePendingRequests(withIdentifiers: ids)
        provider.removeDeliveredNotifications(withIdentifiers: ids)
        presentedAdHocIDs.removeAll()
    }

    /// C1: removes one calendar notification (pending + delivered).
    public func cancelMeetingStarting(eventKey: String) async {
        let identifier = meetingStartRequestIdentifier(eventKey: eventKey)
        logger.info("cancelMeetingStarting: removing \(identifier)")
        dismissOverlayOffers { $0.offerPromptID == identifier }
        provider.removePendingRequests(withIdentifiers: [identifier])
        provider.removeDeliveredNotifications(withIdentifiers: [identifier])
    }

    /// C2: removes every delivered/pending calendar notification.
    public func cancelAllMeetingStarting() async {
        dismissOverlayOffers { kind in
            if case .meetingStarting = kind { true } else { false }
        }
        let delivered = await provider.deliveredNotifications()
        let ids = delivered
            .filter { $0.userInfo[UserInfoKey.kind] == KindValue.meetingStarting }
            .map(\.identifier)
        guard !ids.isEmpty else { return }
        logger.info("cancelAllMeetingStarting: removing \(ids)")
        provider.removePendingRequests(withIdentifiers: ids)
        provider.removeDeliveredNotifications(withIdentifiers: ids)
    }

    /// D1: removes one app's "Meeting detected" notification and drops it
    /// from `presentedAdHocIDs`.
    public func cancelAdHocDetected(bundleID: String) async {
        let identifier = adHocRequestIdentifier(bundleID: bundleID)
        logger.info("cancelAdHocDetected(bundleID:): removing \(identifier)")
        dismissOverlayOffers { $0.offerPromptID == identifier }
        provider.removePendingRequests(withIdentifiers: [identifier])
        provider.removeDeliveredNotifications(withIdentifiers: [identifier])
        presentedAdHocIDs.remove(identifier)
    }

    /// L1: parsed list of delivered offer notifications.
    public func deliveredOfferNotifications() async -> [DeliveredOfferNotification] {
        let delivered = await provider.deliveredNotifications()
        return delivered.compactMap { notification in
            let info = notification.userInfo
            switch info[UserInfoKey.kind] {
            case KindValue.meetingStarting:
                guard let eventKey = info[UserInfoKey.eventKey] else {
                    return nil
                }
                let meetingStart: Date = if let raw = info[UserInfoKey.eventStart],
                                            let epoch = Double(raw)
                {
                    Date(timeIntervalSince1970: epoch)
                } else {
                    notification.date
                }
                return .meetingStarting(
                    eventKey: eventKey, meetingStart: meetingStart
                )
            case KindValue.adHoc:
                guard let bundleID = info[UserInfoKey.bundleID] else {
                    return nil
                }
                return .adHocDetected(bundleID: bundleID)
            default:
                return nil
            }
        }
    }

    // MARK: - Action stream

    /// An unbounded `AsyncStream` of typed actions from user interactions with
    /// notifications. Single-consumer (AppCore). The stream is fed by the app-target
    /// delegate calling `handleResponse(_:)`.
    public func actions() -> AsyncStream<NotificationAction> {
        if let stream {
            return stream
        }

        let (newStream, newContinuation) = AsyncStream
            .makeStream(of: NotificationAction.self)
        continuation = newContinuation
        stream = newStream
        return newStream
    }

    // MARK: - Delegate bridge

    /// Types a raw `UNNotificationResponse` into a `NotificationAction` and pushes
    /// it onto the `actions()` stream. Called by the app-target's
    /// `UNUserNotificationCenterDelegate`.
    ///
    /// Returns `true` if the response was recognized and enqueued; `false` for
    /// dismiss/unknown.
    @discardableResult
    public func handleResponse(_ response: UNNotificationResponse) -> Bool {
        let content = response.notification.request.content
        return handleResponseValues(
            categoryID: content.categoryIdentifier,
            actionID: response.actionIdentifier,
            userInfo: content.userInfo
        )
    }

    /// Testable entry point: types raw values into a `NotificationAction` and
    /// pushes onto the stream. Public so tests can drive it without constructing
    /// a `UNNotificationResponse`.
    @discardableResult
    public func handleResponseValues(
        categoryID: String,
        actionID: String,
        userInfo: [AnyHashable: Any]
    ) -> Bool {
        guard let action = mapResponse(
            categoryID: categoryID,
            actionID: actionID,
            userInfo: userInfo
        ) else {
            return false
        }

        // Ensure the stream exists so the continuation is non-nil.
        _ = actions()
        continuation?.yield(action)
        return true
    }

    /// Called by the app-target delegate for `willPresent`. Returns the
    /// presentation options to use when a notification arrives while the app
    /// is in the foreground.
    public func foregroundPresentationOptions(
        for notification: UNNotification
    ) -> UNNotificationPresentationOptions {
        // A quiet delivery (an overlay offer that timed out) goes to
        // Notification Center only, in the foreground too.
        if notification.request.content.interruptionLevel == .passive {
            return [.list]
        }
        // Otherwise always show a banner in the foreground (silent — no
        // sound). The stop-countdown notification is the only surface for
        // the "Keep recording" action — it must be visible even when the
        // app is frontmost.
        return [.banner]
    }

    // MARK: - Private

    private func registerCategories() {
        let recordAndJoin = UNNotificationAction(
            identifier: ActionID.recordAndJoin,
            title: "Record & Join",
            options: []
        )
        let record = UNNotificationAction(
            identifier: ActionID.record,
            title: "Record",
            options: []
        )
        let keepRecording = UNNotificationAction(
            identifier: ActionID.keepRecording,
            title: "Keep Recording",
            options: [.foreground]
        )

        let meetingStart = UNNotificationCategory(
            identifier: CategoryID.meetingStarting,
            actions: [record],
            intentIdentifiers: []
        )
        let meetingStartWithJoin = UNNotificationCategory(
            identifier: CategoryID.meetingStartingWithJoin,
            actions: [recordAndJoin],
            intentIdentifiers: []
        )
        let adHoc = UNNotificationCategory(
            identifier: CategoryID.adHocDetected,
            actions: [record],
            intentIdentifiers: [],
            options: [.customDismissAction]
        )
        let countdown = UNNotificationCategory(
            identifier: CategoryID.stopCountdown,
            actions: [keepRecording],
            intentIdentifiers: [],
            options: [.customDismissAction]
        )

        provider.setCategories([
            meetingStart,
            meetingStartWithJoin,
            adHoc,
            countdown
        ])
    }

    /// Checks (and caches) whether notification authorization is currently granted.
    private func isAuthorized() async -> Bool {
        if let cached = cachedAuthStatus {
            return cached == .authorized
        }
        let status = await provider.authorizationStatus()
        cachedAuthStatus = status
        return status == .authorized
    }
}

// MARK: - Posting and overlay routing

extension NotificationService {
    /// Posts a system notification for the given kind. `quiet` delivers it
    /// to Notification Center without a banner.
    /// No-op if authorization was denied.
    private func postNotification(for kind: NotificationKind, quiet: Bool) async {
        guard await isAuthorized() else {
            logger.warning("Notification auth denied; skipping present")
            return
        }

        let request = makeRequest(for: kind, quiet: quiet)
        do {
            try await provider.add(request)
            logger.info(
                "present: added \(request.content.categoryIdentifier) request \(request.identifier)"
            )
            if case .adHocDetected = kind {
                presentedAdHocIDs.insert(request.identifier)
            }
        } catch {
            logger.error("Failed to add notification: \(error)")
        }
    }

    /// Routes the end of an overlay offer.
    ///
    /// A button press is handled like the matching notification action. An
    /// offer to record that timed out is kept in Notification Center,
    /// delivered quietly, so it can still be acted on. A prompt the user
    /// closed is dropped, like a dismissed notification; closing the
    /// countdown does not stop it.
    private func handleOfferOutcome(
        _ outcome: OfferPromptOutcome,
        prompt: OfferPrompt,
        kind: NotificationKind
    ) {
        // A cancel that raced the outcome wins: the offer no longer applies.
        guard overlayOffers.removeValue(forKey: prompt.id) != nil else { return }

        switch outcome {
        case let .action(actionID):
            if let offerActionHandler {
                offerActionHandler(prompt.categoryID, actionID, prompt.userInfo)
            } else {
                handleResponseValues(
                    categoryID: prompt.categoryID,
                    actionID: actionID,
                    userInfo: prompt.userInfo
                )
            }

        case .dismissed:
            logger.info("Overlay offer \(prompt.id) dismissed")

        case .timedOut:
            // The countdown running out means the recording is stopping:
            // there is nothing left to offer.
            if case .stopCountdown = kind { return }
            logger.info("Overlay offer \(prompt.id) timed out; keeping it in Notification Center")
            startFallback(for: kind, identifier: prompt.id)
        }
    }

    private func startFallback(for kind: NotificationKind, identifier: String) {
        fallbackGeneration += 1
        let generation = fallbackGeneration
        pendingFallbacks[identifier] = PendingFallback(kind: kind, generation: generation)

        let previous = lastFallbackTask[identifier]?.task
        let task = Task {
            // One submission at a time per identifier, in offer order.
            await previous?.value
            await postFallback(for: kind, identifier: identifier, generation: generation)
            if lastFallbackTask[identifier]?.generation == generation {
                lastFallbackTask[identifier] = nil
            }
            fallbackTasks[generation] = nil
        }
        lastFallbackTask[identifier] = (generation, task)
        fallbackTasks[generation] = task
    }

    /// Waits until every quiet notification currently being posted has been
    /// posted or abandoned.
    func waitForPendingFallbacks() async {
        while let task = fallbackTasks.values.first {
            await task.value
        }
    }

    /// Posts the quiet notification for a timed-out overlay offer, unless
    /// the offer was cancelled first.
    ///
    /// Submissions for one identifier run one after another (see
    /// `startFallback`), so by the time this returns the state for the
    /// identifier is settled: either this offer's request is in place and
    /// tracked, or the offer was cancelled and its request is gone. A newer
    /// offer waiting behind it then posts its own.
    private func postFallback(
        for kind: NotificationKind, identifier: String, generation: Int
    ) async {
        let isMine = { [self] in pendingFallbacks[identifier]?.generation == generation }
        let forget = { [self] in
            if isMine() { pendingFallbacks[identifier] = nil }
        }

        guard await isAuthorized() else {
            forget()
            return
        }
        // Cancelled, or superseded by a newer offer, before submitting.
        guard isMine() else { return }

        do {
            try await provider.add(makeRequest(for: kind, quiet: true))
        } catch {
            logger.error("Failed to add fallback notification: \(error)")
            forget()
            return
        }

        if isMine() {
            pendingFallbacks[identifier] = nil
            if case .adHocDetected = kind {
                presentedAdHocIDs.insert(identifier)
            }
        } else {
            // Cancelled while it was being submitted: take the request back
            // out, whether or not a newer offer is waiting. Nothing newer
            // can have been posted yet, and leaving this one for the newer
            // offer to replace would strand it if that offer is cancelled
            // before its turn.
            provider.removePendingRequests(withIdentifiers: [identifier])
            provider.removeDeliveredNotifications(withIdentifiers: [identifier])
        }
    }

    /// Removes overlay offers matching `isIncluded` from the screen, and
    /// drops their not-yet-posted fallback notifications.
    private func dismissOverlayOffers(where isIncluded: (NotificationKind) -> Bool) {
        for (promptID, kind) in overlayOffers where isIncluded(kind) {
            overlayOffers[promptID] = nil
            offerPresenter?.dismiss(promptID: promptID)
        }
        for (identifier, pending) in pendingFallbacks where isIncluded(pending.kind) {
            pendingFallbacks[identifier] = nil
        }
    }
}

/// A timed-out overlay offer whose quiet notification is being posted.
private struct PendingFallback {
    let kind: NotificationKind
    let generation: Int
}

// MARK: - Request building (nonisolated to avoid sending issues)

/// Builds a `UNNotificationRequest` for the given kind.
///
/// Free function (not `@MainActor`) so the returned request can cross isolation
/// boundaries without a "sending risks data race" diagnostic in Swift 6.
private func makeRequest(
    for kind: NotificationKind, quiet: Bool = false
) -> UNNotificationRequest {
    let content = UNMutableNotificationContent()
    let identifier = requestIdentifier(for: kind)

    switch kind {
    case let .meetingStarting(eventKey, title, joinURL, start):
        fillMeetingStartContent(
            content, eventKey: eventKey, title: title, joinURL: joinURL,
            start: start
        )

    case let .adHocDetected(bundleID, appName):
        content.title = "Meeting detected"
        content.subtitle = "App: \(appName)"
        content.body = ""
        content.interruptionLevel = .timeSensitive
        content.categoryIdentifier = CategoryID.adHocDetected
        content.userInfo = [
            UserInfoKey.kind: KindValue.adHoc,
            UserInfoKey.bundleID: bundleID
        ]

    case let .stopCountdown(meetingID, secondsRemaining):
        fillCountdownContent(
            content, meetingID: meetingID, secondsRemaining: secondsRemaining
        )
    }

    if quiet {
        // Passive: listed in Notification Center without a banner.
        content.interruptionLevel = .passive
    }

    return UNNotificationRequest(
        identifier: identifier, content: content, trigger: nil
    )
}

// MARK: - Overlay offers

private extension NotificationKind {
    /// The prompt ID an overlay offer for this kind uses (the same as the
    /// notification request identifier).
    var offerPromptID: String {
        requestIdentifier(for: self)
    }
}

/// Describes a notification kind for the overlay. Category and userInfo are
/// taken from the request the system notification would use, so the two
/// cannot drift apart.
private func makeOfferPrompt(for kind: NotificationKind) -> OfferPrompt {
    let title: String
    let subtitle: String?
    var privateDetail: String?
    var sourceBundleID: String?
    let button: OfferPromptButton
    var displaySeconds: TimeInterval?

    switch kind {
    case let .adHocDetected(bundleID, appName):
        title = "Meeting detected"
        subtitle = appName
        sourceBundleID = bundleID
        button = OfferPromptButton(title: "Start Recording", actionID: ActionID.record)

    case let .meetingStarting(_, eventTitle, joinURL, _):
        // The event title can be private and the overlay is visible on a
        // shared screen, so it is revealed only on hover.
        title = "Meeting starting"
        subtitle = "From your calendar"
        privateDetail = eventTitle
        // Same single action as the notification for each case.
        button = joinURL != nil
            ? OfferPromptButton(title: "Record & Join", actionID: ActionID.recordAndJoin)
            : OfferPromptButton(title: "Start Recording", actionID: ActionID.record)

    case let .stopCountdown(_, secondsRemaining):
        title = "Recording is about to stop"
        subtitle = "The meeting seems over"
        button = OfferPromptButton(title: "Keep Recording", actionID: ActionID.keepRecording)
        // The bar drains over exactly the time left before the stop.
        displaySeconds = TimeInterval(secondsRemaining)
    }

    let request = makeRequest(for: kind)
    var userInfo: [String: String] = [:]
    for (key, value) in request.content.userInfo {
        if let key = key as? String, let value = value as? String {
            userInfo[key] = value
        }
    }

    return OfferPrompt(
        id: request.identifier,
        categoryID: request.content.categoryIdentifier,
        userInfo: userInfo,
        title: title,
        subtitle: subtitle,
        privateDetail: privateDetail,
        sourceBundleID: sourceBundleID,
        button: button,
        displaySeconds: displaySeconds
    )
}

private func fillMeetingStartContent(
    _ content: UNMutableNotificationContent,
    eventKey: String,
    title: String,
    joinURL: URL?,
    start: Date
) {
    content.title = title
    content.body = ""
    content.interruptionLevel = .timeSensitive
    content.categoryIdentifier = joinURL != nil
        ? CategoryID.meetingStartingWithJoin
        : CategoryID.meetingStarting

    var info: [String: String] = [
        UserInfoKey.kind: KindValue.meetingStarting,
        UserInfoKey.eventKey: eventKey,
        UserInfoKey.eventStart: String(start.timeIntervalSince1970)
    ]
    if let joinURL {
        info[UserInfoKey.joinURL] = joinURL.absoluteString
    }
    content.userInfo = info
}

private func fillCountdownContent(
    _ content: UNMutableNotificationContent,
    meetingID: UUID,
    secondsRemaining: Int
) {
    content.title = "Recording will stop in \(secondsRemaining)s"
    content.body = "Tap to keep recording"
    content.categoryIdentifier = CategoryID.stopCountdown
    content.userInfo = [
        UserInfoKey.kind: KindValue.countdown,
        UserInfoKey.meetingID: meetingID.uuidString
    ]
}
