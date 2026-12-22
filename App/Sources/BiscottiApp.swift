import AppCore
import AppLinks
import AppShellUI
import Carbon
import DesignSystem
import MenuBarUI
import Notifications
import OfferOverlayUI
import os
import ServiceManagement
import SwiftUI
import UserNotifications

/// The Biscotti app entry point.
///
/// Builds a fully-wired `AppCore` (DataStore, Permissions, Recording,
/// TranscriptionService, Calendar, MeetingDetector, NotificationService)
/// and presents the `AppShellView` in a single-instance `Window` plus a
/// `MenuBarExtra` for background operation.
///
/// **Ownership model:** `AppCore` lives in `AppDelegate` (process-lifetime).
/// `BiscottiApp.body` reads the already-built core so it survives
/// window close/reopen without losing state.
///
/// **Observability:** `AppDelegate` is an `NSObject` subclass and cannot
/// itself be `@Observable`. The mutable startup state (`shellViewModel`,
/// `menuBarViewModel`, `launchError`) lives in `LaunchState`, an
/// `@Observable` class owned by the delegate.
///
/// **Important:** Scene-level `@ViewBuilder` closures (the trailing
/// closures of `Window` and `MenuBarExtra`) do NOT reliably
/// establish SwiftUI Observation tracking the way a `View.body` does.
/// Reads of `@Observable` properties inside those closures may never
/// trigger a re-render when the property changes. To work around this,
/// dedicated `View` structs (`WindowRootView`, `MenuBarRootContent`,
/// `MenuBarRootLabel`) accept `LaunchState` as a stored property and
/// read it inside their `body` — where Observation tracking IS
/// reliable. This ensures the nil-to-set transition of
/// `shellViewModel`/`menuBarViewModel` always invalidates the UI.
///
@main
struct BiscottiApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self)
    private var appDelegate

    var body: some Scene {
        // Single-instance Window (not WindowGroup) so `openWindow(id: "main")`
        // is idempotent — it reopens the one window, never spawns duplicates.
        // This is the right primitive for a single-main-window menu-bar app.
        Window("", id: "main") {
            WindowRootView(launchState: appDelegate.launchState)
                .frame(minWidth: 1045, minHeight: 645)
        }
        .defaultSize(width: 1045, height: 645)
        .commands {
            // Replace the standard About menu item with one that
            // opens the custom About window (icon, version, licences).
            CommandGroup(replacing: .appInfo) {
                AboutMenuItem()
            }

            // Replace the standard Settings menu item with one that
            // navigates the main window to the in-window settings tab
            // instead of opening a separate Settings window.
            CommandGroup(replacing: .appSettings) {
                Button("Settings\u{2026}") {
                    appDelegate.showMainWindow()
                    appDelegate.core?.showSettings()
                }
                .keyboardShortcut(",", modifiers: .command)
            }

            // Replace the `.textEditing` group (Find submenu, Spelling &
            // Grammar, Substitutions, Transformations, Speech) with our
            // single "Find..." item. This eliminates the system's Find
            // (which has its own Cmd+F targeting a text-finder responder
            // action that does nothing in this app) so our Cmd+F is the
            // sole binding. Standard clipboard (Cut/Copy/Paste/Select All)
            // and Undo/Redo live in `.pasteboard` and `.undoRedo`
            // respectively and are NOT affected by this replacement.
            CommandGroup(replacing: .textEditing) {
                Button("Find\u{2026}") {
                    appDelegate.core?.focusSearch()
                }
                .keyboardShortcut("f", modifiers: .command)
            }

            // File > Import Audio File...
            CommandGroup(replacing: .importExport) {
                Button("Import Audio File\u{2026}") {
                    appDelegate.showMainWindow()
                    appDelegate.core?.requestImportPanel()
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(
                    appDelegate.launchState.shellViewModel?.showOnboarding
                        ?? true
                )
            }

            // Replace the standard Quit (Cmd+Q) with a custom handler.
            // When "Exit app on window close" is OFF (default), Cmd+Q
            // hides the window but keeps the menu-bar app alive. When
            // ON, it terminates normally. The tray menu always has a
            // real "Quit Biscotti" that terminates regardless.
            CommandGroup(replacing: .appTermination) {
                Button("Quit Biscotti") {
                    if appDelegate.launchState.exitOnWindowClose {
                        NSApplication.shared.terminate(nil)
                    } else {
                        appDelegate.closeMainWindow()
                    }
                }
                .keyboardShortcut("q", modifiers: .command)
            }
        }

        // Menu bar extra (native menu style)
        MenuBarExtra {
            MenuBarRootContent(launchState: appDelegate.launchState)
        } label: {
            MenuBarRootLabel(launchState: appDelegate.launchState)
        }
        .menuBarExtraStyle(.menu)

        // About window (opened from the app menu "About Biscotti")
        Window("About Biscotti", id: "about") {
            AboutView()
        }
        .windowResizability(.contentSize)

        // Licence window (opened from the About window "See Licenses")
        Window("Third-Party Licenses", id: "licences") {
            LicenceNoticesView()
        }
        .defaultSize(width: 600, height: 480)
    }
}

// MARK: - Root View wrappers (reliable Observation tracking)

/// Root content for the `Window(id: "main")` scene. Reads `LaunchState`
/// inside `body` so the nil-to-set transition of `shellViewModel`
/// reliably triggers a SwiftUI re-render (Scene closures do not).
///
/// Also captures `@Environment(\.openWindow)` and injects it into
/// `LaunchState.sceneOpener` on appear. Because this view is shown at
/// launch (before any user interaction), the closure is available to
/// `AppDelegate.showMainWindow()` for dock-click and notification paths.
private struct WindowRootView: View {
    let launchState: LaunchState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            if let shellVM = launchState.shellViewModel {
                AppShellView(viewModel: shellVM)
                    .tint(.sage)
            } else if let err = launchState.launchError {
                errorView(message: err)
            } else {
                ProgressView("Starting Biscotti\u{2026}")
                    .frame(
                        maxWidth: .infinity,
                        maxHeight: .infinity
                    )
            }
        }
        .onAppear {
            FontRegistration.ensure()
            let captured = openWindow
            launchState.sceneOpener = {
                captured(id: "main")
            }
        }
        .background(WindowTitleHider())
    }

    private func errorView(message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.largeTitle)
                .foregroundStyle(.signalRed)
            Text("Failed to start Biscotti")
                .font(.headline)
            Text(message)
                .font(.body)
                .foregroundStyle(.inkSecondary)
                .multilineTextAlignment(.center)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Root content for the `MenuBarExtra` menu body. Reads `LaunchState`
/// inside `body` so the nil-to-set transition of `menuBarViewModel`
/// reliably triggers a SwiftUI re-render.
private struct MenuBarRootContent: View {
    let launchState: LaunchState

    var body: some View {
        if let menuBarVM = launchState.menuBarViewModel {
            MenuBarContentView(viewModel: menuBarVM)
        } else {
            Text("Starting\u{2026}")
        }
    }
}

/// Root label for the `MenuBarExtra` icon. Reads `LaunchState` inside
/// `body` so the nil-to-set transition of `menuBarViewModel` reliably
/// triggers a SwiftUI re-render.
private struct MenuBarRootLabel: View {
    let launchState: LaunchState

    var body: some View {
        if let menuBarVM = launchState.menuBarViewModel {
            MenuBarLabelView(viewModel: menuBarVM)
        } else {
            Image(
                nsImage: MenuBarLabelView.menuBarNSImage(
                    named: MenuBarLabelView.idleIconName
                )
            )
        }
    }
}

// MARK: - Observable launch state

/// Holds the mutable state that the `BiscottiApp.body` reads to decide
/// what to show (spinner / error / app shell / menu bar). Because this
/// class is `@Observable`, mutations trigger SwiftUI re-renders
/// regardless of when `buildCore()` runs relative to the first body
/// evaluation.
@MainActor @Observable
final class LaunchState: @unchecked Sendable {
    var shellViewModel: AppShellViewModel?
    var menuBarViewModel: MenuBarViewModel?
    var launchError: String?

    /// Cached "exit app on window close" setting. Read by
    /// `applicationShouldTerminateAfterLastWindowClosed` and the
    /// custom Cmd+Q handler. Updated from the store at launch and
    /// whenever the user toggles the setting in preferences.
    var exitOnWindowClose: Bool = false

    /// Closure that calls `openWindow(id: "main")`. Captured from
    /// `WindowRootView`'s `@Environment(\.openWindow)` on appear and
    /// shared with `AppDelegate.showMainWindow()` so it can create the
    /// SwiftUI `Window` scene from AppKit code paths (dock click,
    /// notification actions). Set once on first `.onAppear`; nil until
    /// then (harmless: `showMainWindow` falls back to AppKit activate).
    @ObservationIgnored var sceneOpener: (@MainActor () -> Void)?

    /// Nonisolated init so `AppDelegate` (an `NSObject` subclass whose
    /// stored-property initializers run in a nonisolated context) can
    /// create the instance inline. All three properties start as `nil`;
    /// subsequent reads/writes happen on the MainActor.
    nonisolated init() {}
}

// MARK: - AppDelegate

/// Handles lifecycle events that require AppKit hooks:
/// - Owns the single long-lived `AppCore` instance (process lifetime).
/// - Owns `LaunchState` (the observable bridge to SwiftUI).
/// - Don't quit on last window close (keeps menu bar alive).
/// - Quit-while-recording: stop and save before terminating.
/// - `UNUserNotificationCenterDelegate`: forward notification
///   responses into `NotificationService`.
/// - Dock icon / activation-policy switching:
///   `.regular` when a window is open, `.accessory` when no windows.
/// - Window show/activate for menu-bar Open, dock click, and
///   notification actions.
final class AppDelegate: NSObject, NSApplicationDelegate,
    @preconcurrency UNUserNotificationCenterDelegate
{
    // MARK: - Core (process-lifetime, single instance)

    var core: AppCore?
    var notificationService: NotificationService?

    /// The floating prompt that offers to record (and shows the auto-stop
    /// countdown) when the user prefers it to a notification.
    private var offerOverlay: OfferOverlayController?

    /// OS-wide ⌘⇧R hotkey managed by a Carbon wrapper. Non-nil while
    /// the hotkey is registered; nil when unregistered or not yet built.
    private var globalRecordHotKey: GlobalHotKey?

    /// Observable state read by `BiscottiApp.body`. Mutations here
    /// trigger SwiftUI re-renders (fixes the startup-hang race).
    let launchState = LaunchState()

    /// A URL that arrived via `application(_:open:)` before the core
    /// finished launching. Only the most recent one is kept (last wins).
    private var pendingLaunchURL: URL?

    /// Whether `AppCore.onLaunch()` has completed and the shell view
    /// model reported it. Until then, incoming URLs park in
    /// `pendingLaunchURL`.
    private var isCoreReady = false

    private let logger = Logger(
        subsystem: "net.scosman.biscotti",
        category: "startup"
    )

    func applicationDidFinishLaunching(_: Notification) {
        logger.info("applicationDidFinishLaunching: enter")

        // Register as the notification center delegate for action handling.
        UNUserNotificationCenter.current().delegate = self

        // Build the core once, at launch. It lives for the process lifetime.
        // applicationDidFinishLaunching always runs on the main thread;
        // assumeIsolated lets us call @MainActor code synchronously.
        MainActor.assumeIsolated {
            self.buildCore()
            self.observeExitOnWindowCloseSetting()
            self.observeGlobalRecordShortcutSetting()
            self.observeWindowClose()
        }
    }

    // MARK: - Window lifecycle

    func applicationShouldTerminateAfterLastWindowClosed(
        _: NSApplication
    ) -> Bool {
        // When the user has opted in to "Exit app on window close",
        // closing the last window terminates. Otherwise the app stays
        // alive in the menu bar (the default).
        launchState.exitOnWindowClose
    }

    /// Called when the user clicks the Dock icon while the app is running
    /// (and optionally when no window is open).
    func applicationShouldHandleReopen(
        _: NSApplication, hasVisibleWindows: Bool
    ) -> Bool {
        if !hasVisibleWindows {
            // applicationShouldHandleReopen runs on the main thread;
            // use assumeIsolated to call @MainActor code synchronously.
            MainActor.assumeIsolated {
                self.showMainWindow()
            }
        }
        return true
    }

    /// Called after a window closes. Switches to accessory mode
    /// (hides Dock icon) when no windows remain.
    @MainActor
    func handleWindowClosed() {
        let hasVisibleWindows = NSApp.windows.contains { window in
            window.isVisible && window.canBecomeMain
        }
        guard !hasVisibleWindows else { return }
        NSApp.setActivationPolicy(.accessory)
        // The window's view tree is being torn down; reclaim its
        // (transient) footprint back to the OS shortly after, once
        // SwiftUI has finished deallocating the views.
        MemoryPressure.relieve(after: 1, reason: "window-close")
    }

    /// Observes `NSWindow.willCloseNotification` for all windows (main,
    /// About, Licences) and calls `handleWindowClosed()` when a normal-
    /// level window closes. This is app-level, not per-view, so it
    /// survives the main window's view tree being torn down.
    @MainActor
    private func observeWindowClose() {
        Task { @MainActor [weak self] in
            for await notification in NotificationCenter.default.notifications(
                named: NSWindow.willCloseNotification
            ) {
                guard let self else { return }
                // Filter to real content windows; ignore sheets, panels,
                // alerts, and file dialogs that also post this notification.
                guard let window = notification.object as? NSWindow,
                      window.level == .normal
                else { continue }
                // Schedule the policy switch for the next run loop so
                // SwiftUI has finished tearing down the window.
                handleWindowClosed()
            }
        }
    }

    /// Shows the main window and switches to regular app mode
    /// (Dock icon visible). Called from menu bar "Open Biscotti",
    /// Dock icon click, and notification actions.
    ///
    /// Uses `launchState.sceneOpener` to request window creation via
    /// `openWindow(id: "main")` — idempotent (single-instance scene).
    /// Activates twice: once eagerly (for the window-already-exists
    /// case), and once deferred so `openWindow`'s asynchronous window
    /// creation is visible before we bring it to front.
    @MainActor
    func showMainWindow() {
        NSApp.setActivationPolicy(.regular)
        launchState.sceneOpener?()
        NSApp.activate()
        if let window = NSApp.windows.first(where: { $0.canBecomeMain }) {
            window.makeKeyAndOrderFront(nil)
        }
        // openWindow(id:) creates the NSWindow asynchronously. The
        // activate above may fire before it exists. Re-activate on the
        // next run-loop iteration to catch the race.
        DispatchQueue.main.async {
            NSApp.activate()
            if let win = NSApp.windows.first(where: { $0.canBecomeMain }) {
                win.makeKeyAndOrderFront(nil)
            }
        }
    }

    // MARK: - Quit-while-recording

    func applicationShouldTerminate(
        _ sender: NSApplication
    ) -> NSApplication.TerminateReply {
        guard let core else { return .terminateNow }

        // If recording, stop and save first.
        if core.recording.state.isRecording {
            Task { @MainActor in
                await core.stopRecording()
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }

        return .terminateNow
    }

    // MARK: - Build core (once, at launch)

    @MainActor
    private func buildCore() {
        logger.info("buildCore: enter")
        do {
            let appSupport = try FileManager.default.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
            let storageRoot = appSupport
                .appendingPathComponent("Biscotti")
            try FileManager.default.createDirectory(
                at: storageRoot,
                withIntermediateDirectories: true
            )
            logger.info("buildCore: app-support dir resolved")

            logger.info("buildCore: AppCore.live starting")
            let appCore = try AppCore.live(
                storageRoot: storageRoot,
                transcriberServiceName:
                "net.scosman.biscotti.BiscottiTranscriber"
            )
            logger.info("buildCore: AppCore.live complete")

            core = appCore
            notificationService = appCore.notifications

            installOfferOverlay(on: appCore.notifications)

            launchState.shellViewModel = AppShellViewModel(core: appCore)
            launchState.shellViewModel?.onLaunchCompletion = { [weak self] in
                self?.coreLaunchDidComplete()
            }
            launchState.menuBarViewModel = MenuBarViewModel(
                core: appCore,
                windowOpener: { [weak self] in
                    self?.showMainWindow()
                }
            )
            let hasShellVM = launchState.shellViewModel != nil
            let hasMenuBarVM = launchState.menuBarViewModel != nil
            logger.info(
                "buildCore: shellViewModel=\(hasShellVM), menuBarViewModel=\(hasMenuBarVM)"
            )

            // Register launch-at-login (default ON)
            registerLaunchAtLogin()
            logger.info("buildCore: registerLaunchAtLogin done")

            // Load the cached "exit on window close" setting so the
            // synchronous applicationShouldTerminateAfterLastWindowClosed
            // and the Cmd+Q handler can read it without an async hop.
            loadExitOnWindowCloseSetting(from: appCore)

            // Register the global ⌘⇧R hotkey if the setting is ON.
            loadGlobalRecordShortcutSetting(from: appCore)
        } catch {
            logger.error("buildCore: FAILED — \(error)")
            launchState.launchError = error.localizedDescription
        }
        logger.info("buildCore: done")
    }

    /// Gives the notification service the on-screen prompt. A button press
    /// there goes through the same handler as a notification response,
    /// except that it leaves the main window alone: the prompt exists so the
    /// user can act without leaving the meeting, and opening the window
    /// would also bring the Dock icon back.
    @MainActor
    private func installOfferOverlay(on notifications: NotificationService) {
        let overlay = OfferOverlayController()
        offerOverlay = overlay
        notifications.offerPresenter = overlay
        notifications.offerActionHandler = { [weak self] categoryID, actionID, userInfo in
            self?.handleNotificationResponse(
                categoryID: categoryID, actionID: actionID, userInfo: userInfo,
                bringsWindowForward: false
            )
        }
    }

    /// Reads the "exit on window close" setting from the store and
    /// caches it on `launchState` for synchronous access.
    @MainActor
    private func loadExitOnWindowCloseSetting(from appCore: AppCore) {
        Task { @MainActor in
            let settings = try? await appCore.store.settings()
            launchState.exitOnWindowClose = settings?.exitOnWindowClose ?? false
        }
    }

    /// Observes `exitOnWindowCloseDidChange` notifications and refreshes
    /// the cached setting. Uses `Task { @MainActor }` to avoid the
    /// `#selector`/`assumeIsolated` concurrency pitfall.
    @MainActor
    private func observeExitOnWindowCloseSetting() {
        Task { @MainActor [weak self] in
            for await _ in NotificationCenter.default.notifications(
                named: .exitOnWindowCloseDidChange
            ) {
                guard let self else { return }
                let settings = try? await core?.store.settings()
                launchState.exitOnWindowClose = settings?.exitOnWindowClose ?? false
            }
        }
    }

    /// Closes the main window (if one exists). Used by the custom Cmd+Q
    /// handler when the "exit on window close" setting is off.
    @MainActor
    func closeMainWindow() {
        // Close all closable main-capable windows.
        for window in NSApp.windows where window.canBecomeMain && window.isVisible {
            window.close()
        }
    }

    private func registerLaunchAtLogin() {
        let service = SMAppService.mainApp
        if service.status == .notRegistered {
            do {
                try service.register()
            } catch {
                // Non-fatal: user can enable from Settings later.
            }
        }
    }
}

// MARK: - Global record shortcut

extension AppDelegate {
    /// Reads the "global record shortcut" setting and registers/unregisters
    /// the Carbon hotkey accordingly.
    @MainActor
    func loadGlobalRecordShortcutSetting(from appCore: AppCore) {
        Task { @MainActor in
            let settings = try? await appCore.store.settings()
            let enabled = settings?.globalRecordShortcutEnabled ?? true
            if enabled {
                registerGlobalRecordHotKey()
            }
        }
    }

    /// Observes `.globalRecordShortcutDidChange` notifications and
    /// registers/unregisters the hotkey to reflect the new setting.
    @MainActor
    func observeGlobalRecordShortcutSetting() {
        Task { @MainActor [weak self] in
            for await _ in NotificationCenter.default.notifications(
                named: .globalRecordShortcutDidChange
            ) {
                guard let self else { return }
                let settings = try? await core?.store.settings()
                let enabled = settings?.globalRecordShortcutEnabled ?? true
                if enabled {
                    registerGlobalRecordHotKey()
                } else {
                    unregisterGlobalRecordHotKey()
                }
            }
        }
    }

    /// Creates and registers the command-shift-R hotkey. Idempotent — if
    /// already registered, this is a no-op.
    @MainActor
    func registerGlobalRecordHotKey() {
        guard globalRecordHotKey == nil else { return }
        let hotKey = GlobalHotKey(
            keyCode: UInt32(kVK_ANSI_R),
            modifiers: UInt32(cmdKey | shiftKey)
        ) { [weak self] in
            guard let self, let core else { return }
            Task { @MainActor in
                await core.toggleRecording()
            }
        }
        hotKey.register()
        globalRecordHotKey = hotKey
    }

    /// Unregisters and releases the global record hotkey.
    @MainActor
    func unregisterGlobalRecordHotKey() {
        globalRecordHotKey?.unregister()
        globalRecordHotKey = nil
    }
}

// MARK: - UNUserNotificationCenterDelegate

extension AppDelegate {
    @MainActor
    func userNotificationCenter(
        _: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        handleNotificationResponse(
            categoryID: response.notification.request.content.categoryIdentifier,
            actionID: response.actionIdentifier,
            userInfo: response.notification.request.content.userInfo
        )
    }

    /// Acts on a response to a Biscotti notification, or to the on-screen
    /// prompt standing in for one: forwards the typed action to AppCore,
    /// opens the join link for "Record & Join", and, when
    /// `bringsWindowForward` is set, shows the main window where the action
    /// calls for it.
    @MainActor
    func handleNotificationResponse(
        categoryID: String,
        actionID: String,
        userInfo: [AnyHashable: Any],
        bringsWindowForward: Bool = true
    ) {
        let recognized = notificationService?.handleResponseValues(
            categoryID: categoryID,
            actionID: actionID,
            userInfo: userInfo
        ) ?? false

        if !recognized { return }

        if categoryID == "biscotti.meeting-starting-with-join",
           actionID == "biscotti.action.record-and-join"
           || actionID == UNNotificationDefaultActionIdentifier,
           let urlString = userInfo["biscotti.joinURL"] as? String,
           let url = URL(string: urlString)
        {
            NSWorkspace.shared.open(url)
        }

        let isAdHocRecord = categoryID == "biscotti.ad-hoc-detected"
            && (actionID == "biscotti.action.record"
                || actionID == UNNotificationDefaultActionIdentifier)
        let isKeepRecording = actionID == "biscotti.action.keep-recording"
            || (actionID == UNNotificationDefaultActionIdentifier
                && categoryID == "biscotti.stop-countdown")
        if bringsWindowForward, isAdHocRecord || isKeepRecording {
            showMainWindow()
        }
    }

    @MainActor
    func userNotificationCenter(
        _: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        notificationService?.foregroundPresentationOptions(
            for: notification
        ) ?? [.banner]
    }
}

// MARK: - Deep link (app URL) delivery

/// AppKit's process-scoped URL delivery for the `biscotti://` scheme:
/// fires on cold launch and for a running app, with or without windows —
/// coverage the SwiftUI scene-scoped `onOpenURL` could not guarantee.
extension AppDelegate {
    /// Each URL in the array is processed in order; the last to resolve
    /// determines the final route. AppKit invokes this on the main
    /// thread for both cold launch and a running app, with or without
    /// windows.
    @MainActor
    func application(_: NSApplication, open urls: [URL]) {
        for url in urls {
            enqueueOrHandle(url)
        }
    }

    /// Handles a URL now if the core is ready; otherwise parks it for the
    /// post-launch drain.
    @MainActor
    private func enqueueOrHandle(_ url: URL) {
        if isCoreReady {
            handleOpenURL(url)
        } else {
            pendingLaunchURL = url
        }
    }

    /// The shell view model fires its launch completion exactly once;
    /// flip ready and drain any URL that arrived during cold launch. The
    /// drained URL goes through the same path as a live one, including
    /// the onboarding drop.
    @MainActor
    func coreLaunchDidComplete() {
        guard !isCoreReady else { return }
        isCoreReady = true
        if let url = pendingLaunchURL {
            pendingLaunchURL = nil
            handleOpenURL(url)
        }
    }

    /// Handles an incoming URL opened via the registered `biscotti`
    /// scheme. A URL that fails to parse is silently dropped before
    /// anything is shown (it never steals focus); one that parses
    /// foregrounds the app immediately, then applies the link.
    @MainActor
    func handleOpenURL(_ url: URL) {
        guard let link = AppLink(url: url) else {
            logger.debug("handleOpenURL: unparseable URL ignored")
            return
        }
        showMainWindow()
        Task { @MainActor [weak self] in
            await self?.core?.apply(link)
        }
    }
}

// MARK: - About menu item

/// Wrapper view for the "About Biscotti" command that captures `openWindow`.
/// Used inside `CommandGroup(replacing: .appInfo)` where `@Environment`
/// is available via SwiftUI's view resolution.
private struct AboutMenuItem: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("About Biscotti") {
            openWindow(id: "about")
        }
    }
}

// MARK: - Window title hider

/// An `NSViewRepresentable` that hides the hosting window's title text
/// while preserving the toolbar, traffic lights, and draggable title bar.
/// Placed as a `.background` on `WindowRootView` so it fires once the
/// view is installed in a window.
///
/// Uses a custom `NSView` subclass that sets `titleVisibility`
/// synchronously in `viewDidMoveToWindow()` — the earliest point the
/// view has a window reference. Do NOT defer this via
/// `DispatchQueue.main.async` — a post-layout titlebar mutation causes
/// the toolbar to lay out at stale geometry on first paint (trailing
/// items bunch left, overflow menu appears) until the next relayout.
private struct WindowTitleHider: NSViewRepresentable {
    func makeNSView(context _: Context) -> TitleHiderView {
        TitleHiderView()
    }

    func updateNSView(_ nsView: TitleHiderView, context _: Context) {
        // Re-apply in case the window was recreated (e.g. reopen from Dock).
        nsView.window?.titleVisibility = .hidden
        nsView.window?.title = ""
    }

    /// Custom NSView that hides the window title synchronously as soon
    /// as it is added to a window, avoiding a deferred layout stutter.
    final class TitleHiderView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.titleVisibility = .hidden
            window?.title = ""
        }
    }
}
