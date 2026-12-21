import AppCore
import AppKit
import Calendar
import DataStore
import Foundation
import ImportExport
import Intelligence
import LocalLLM
import MCPServer
import Permissions
import ServiceManagement
import TranscriptionService
import Vocabulary

/// A group of calendars from the same source for the settings UI.
public struct CalendarGroup: Identifiable, Sendable, Equatable {
    public let id: String
    public let sourceTitle: String
    public let calendars: [CalendarInfo]

    public init(
        id: String,
        sourceTitle: String,
        calendars: [CalendarInfo]
    ) {
        self.id = id
        self.sourceTitle = sourceTitle
        self.calendars = calendars
    }
}

/// Validation error returned when adding or editing a vocabulary term.
public enum VocabularyTermError: Equatable, Sendable {
    /// The term already exists (case-insensitive match). The associated
    /// value is the existing term's text for the inline message.
    case duplicate(String)
    /// The term exceeds `VocabularyLimits.maxSingleTermLength` characters.
    case tooLong
}

/// View model for the Settings screen: calendar include/exclude, permissions
/// overview with inline request actions, and general preferences.
@MainActor @Observable
// swiftlint:disable:next type_body_length
public final class SettingsViewModel {
    /// Exposed (read-only) so `ManageModelsSheet` can be constructed from the
    /// same `AppCore` instance. Not used for direct mutations outside this VM.
    let appCore: AppCore

    /// Legacy alias -- internal code still references `core` throughout.
    private var core: AppCore {
        appCore
    }

    /// Seam for reading the system launch-at-login status. Defaults to
    /// `SMAppService.mainApp.status == .enabled`. Injected in tests.
    private let readLaunchAtLoginStatus: @MainActor () -> Bool

    /// Seam for the CSV open panel. Defaults to a live `NSOpenPanel`
    /// limited to `.csv`, single selection (functional spec §6).
    /// Injected in tests.
    let presentOpenPanel: @MainActor () -> URL?

    /// Seam for the export save panel, handed the generated filename.
    /// Defaults to a live `NSSavePanel` pre-filled with that name
    /// (functional spec §5.2). Injected in tests.
    let presentSavePanel: @MainActor (String) -> URL?

    /// Set to true by the sidebar upgrade prompt or the welcome alert to
    /// open the speech model sheet when Settings next appears. Consumed by
    /// `SettingsView` via `consumeSpeechModelsRequest()`.
    public var showSpeechModelsRequested = false

    /// Returns `true` exactly once per pending request and resets the flag.
    /// Called by `SettingsView`'s `.onChange(initial: true)` so the sheet
    /// opens both when Settings is already mounted *and* when it mounts
    /// after the flag was set.
    public func consumeSpeechModelsRequest() -> Bool {
        guard showSpeechModelsRequested else { return false }
        showSpeechModelsRequested = false
        return true
    }

    // MARK: - General

    /// Launch at login toggle state. Reflects `SMAppService.mainApp.status`
    /// as the source of truth, reconciled on `load()`.
    public private(set) var launchAtLogin: Bool = true

    /// When true, closing the last window or pressing Cmd+Q terminates the
    /// app. When false (default), those actions just hide the window and the
    /// app stays alive in the menu bar.
    public private(set) var exitOnWindowClose: Bool = false

    /// Whether the global ⌘⇧R hotkey is active. Default ON.
    public private(set) var globalRecordShortcutEnabled: Bool = true

    /// How far before a meeting the menu bar shows the detailed text.
    public private(set) var menuBarLeadTime: MenuBarLeadTime = .oneHour

    /// Whether the local MCP server is enabled (persisted intent; the live
    /// state is `mcpServerState`). Off by default.
    public private(set) var mcpServerEnabled = false

    // MARK: - Notification settings

    /// Whether meeting-detected notifications are presented.
    public private(set) var monitorForMeetings: Bool = true

    /// Bundle IDs that never trigger a meeting-detected notification, in the
    /// order added. Internal setter: written by the ignored-apps extension.
    public internal(set) var ignoredMeetingApps: [String] = []

    /// Apps using audio right now that are not already ignored — the
    /// "Add App to Ignore List" choices. Refreshed while the Ignored Apps
    /// sheet is open.
    public internal(set) var addableAudioApps: [String] = []

    /// The most recently queued ignored-apps edit. Each edit awaits the one
    /// before it, so edits apply (and roll back) one at a time, in order.
    @ObservationIgnored var ignoredAppsEdit: Task<Void, Never>?

    /// Which calendar events trigger pre-meeting notifications.
    public private(set) var calendarNotificationMode: CalendarNotificationMode = .allMeetings

    /// Whether recording auto-stops when all mic users leave.
    public private(set) var stopRecordingAutomatically: Bool = true

    /// Folder for the automatic Markdown export after each meeting, or `nil`
    /// when the feature is off.
    public private(set) var autoExportMarkdownDirectory: String?

    /// Seam for the folder picker used by the automatic export setting.
    /// Defaults to a live `NSOpenPanel` in directory mode. Injected in tests.
    let presentDirectoryPanel: @MainActor () -> URL?

    /// Whether the "Notifications Stay Visible" row should be shown.
    /// True only when the macOS alert style is `.banner` (notifications
    /// are enabled but auto-dismiss). Hidden for `.alert` (goal met)
    /// and `.none` (notifications disabled entirely).
    public private(set) var showStayVisibleRow = false

    // MARK: - AI Enhancements

    /// Whether AI analysis (summary + speaker inference) is enabled (persisted).
    public private(set) var aiAnalysisEnabled: Bool = true

    // MARK: - Custom Vocabulary

    /// Master switch for custom vocabulary biasing (stored value). Seeded from
    /// the shipped default so the toggle does not flash "on" before `load()`
    /// resolves it.
    public private(set) var customVocabularyEnabled: Bool =
        AppSettingsData.customVocabularyDefault

    /// Whether custom vocabulary is effectively on (stored AND Whisper target).
    /// The UI toggle and child-row visibility use this, not `customVocabularyEnabled`.
    public var customVocabularyDisplayed: Bool {
        appCore.speechEngines.effectiveCustomVocabulary(
            storedPreference: customVocabularyEnabled
        )
    }

    /// Whether the "Requires {VocabEngine}" alert is showing.
    public var showRequiresVocabularyEngineAlert: Bool = false

    /// The vocabulary-capable engine the app should offer when vocabulary
    /// needs to be enabled but the target can't use it.
    public var vocabularyEngine: SpeechEngine {
        appCore.speechEngines.vocabularyEngine
    }

    /// Whether calendar-derived terms are included.
    public private(set) var calendarVocabularyEnabled: Bool = true

    /// The user's stored vocabulary terms, in insertion order.
    public private(set) var vocabularyTerms: [String] = []

    // MARK: - Calendar state

    /// All calendars grouped by source, for the include/exclude toggles.
    public private(set) var calendarGroups: [CalendarGroup] = []

    /// The set of enabled calendar IDs. nil = all enabled.
    public private(set) var enabledCalendarIDs: Set<String>?

    // MARK: - Import/Export

    /// True while an import or export operation (scan, commit, CSV
    /// generation, or save panel) is in flight. Disables both section
    /// buttons (functional spec §6). Internal setter: written by the
    /// import/export actions extension.
    public internal(set) var importExportBusy = false

    /// True while CSV generation runs; the Export row shows a spinner in
    /// place of its button (functional spec §5.2).
    public internal(set) var exportInFlight = false

    /// True while a CSV file is being scanned or committed; the Import
    /// row shows a spinner in place of its button.
    public internal(set) var importInFlight = false

    /// The scan result held between the review alert and its Cancel /
    /// Continue decision (functional spec §2.1). Internal (not public):
    /// only the section's own views and `@testable` tests read it.
    var pendingImport: ImportScanResult?

    /// The alert currently presented by the Import/Export rows (or, in
    /// debug builds, the delete-imported confirmation).
    var importAlert: ImportAlertState?

    // MARK: - Permissions

    /// True while a system-audio tone-probe is running.
    public private(set) var isValidatingSystemAudio: Bool = false

    /// True when the "Fix permissions" alert should be presented.
    public var showFixPermissionsAlert: Bool = false

    // MARK: - Init

    /// - Parameters:
    ///   - core: The application core coordinator.
    ///   - readLaunchAtLoginStatus: Closure returning the system's
    ///     launch-at-login state. Defaults to `SMAppService.mainApp.status`.
    ///     Override in tests for determinism.
    ///   - presentOpenPanel: Closure presenting the CSV open panel and
    ///     returning the chosen file, or nil when cancelled. Defaults to a
    ///     live `NSOpenPanel`. Override in tests.
    ///   - presentSavePanel: Closure presenting the save panel for the
    ///     generated export filename and returning the chosen destination,
    ///     or nil when cancelled. Defaults to a live `NSSavePanel`.
    ///     Override in tests.
    public init(
        core: AppCore,
        readLaunchAtLoginStatus: (@MainActor () -> Bool)? = nil,
        presentOpenPanel: (@MainActor () -> URL?)? = nil,
        presentSavePanel: (@MainActor (String) -> URL?)? = nil,
        presentDirectoryPanel: (@MainActor () -> URL?)? = nil
    ) {
        appCore = core
        self.readLaunchAtLoginStatus = readLaunchAtLoginStatus ?? {
            #if canImport(ServiceManagement)
                ServiceManagement.SMAppService.mainApp.status == .enabled
            #else
                false
            #endif
        }
        self.presentOpenPanel = presentOpenPanel ?? {
            Self.presentCSVOpenPanel()
        }
        self.presentSavePanel = presentSavePanel ?? { fileName in
            Self.presentCSVSavePanel(fileName: fileName)
        }
        self.presentDirectoryPanel = presentDirectoryPanel ?? {
            Self.presentAutoExportDirectoryPanel()
        }
    }

    // MARK: - General actions

    /// Toggles launch at login on/off. Persists to settings and updates
    /// `SMAppService` registration.
    public func setLaunchAtLogin(_ enabled: Bool) async {
        launchAtLogin = enabled
        do {
            try await core.store.updateSettings { settings in
                settings.launchAtLogin = enabled
            }
        } catch {
            // Revert on failure
            launchAtLogin = !enabled
        }

        // Update SMAppService (best-effort)
        #if canImport(ServiceManagement)
            updateLaunchAtLoginService(enabled)
        #endif
    }

    /// Toggles the "exit app on window close" setting. Persists to the store
    /// and posts `.exitOnWindowCloseDidChange` (defined in AppCore) so the
    /// app delegate can refresh its cached lifecycle policy.
    public func setExitOnWindowClose(_ enabled: Bool) async {
        exitOnWindowClose = enabled
        do {
            try await core.store.updateSettings { settings in
                settings.exitOnWindowClose = enabled
            }
            NotificationCenter.default.post(
                name: .exitOnWindowCloseDidChange,
                object: nil
            )
        } catch {
            // Revert on failure
            exitOnWindowClose = !enabled
        }
    }

    /// Updates the "show next meeting in menu bar" lead time.
    /// Persists to the store and posts `.menuBarLeadTimeDidChange`
    /// so AppCore refreshes its cached lead time for the menu bar icon.
    public func setMenuBarLeadTime(_ value: MenuBarLeadTime) async {
        let previous = menuBarLeadTime
        menuBarLeadTime = value
        do {
            try await core.store.updateSettings { settings in
                settings.menuBarLeadTimeSeconds = value.rawValue
            }
            NotificationCenter.default.post(
                name: .menuBarLeadTimeDidChange,
                object: nil
            )
        } catch {
            // Revert on failure
            menuBarLeadTime = previous
        }
    }

    /// Toggles the global ⌘⇧R recording shortcut. Persists to the store
    /// and posts `.globalRecordShortcutDidChange` so the app delegate can
    /// register/unregister the Carbon hotkey live.
    public func setGlobalRecordShortcut(_ enabled: Bool) async {
        globalRecordShortcutEnabled = enabled
        do {
            try await core.store.updateSettings { settings in
                settings.globalRecordShortcutEnabled = enabled
            }
            NotificationCenter.default.post(
                name: .globalRecordShortcutDidChange,
                object: nil
            )
        } catch {
            // Revert on failure
            globalRecordShortcutEnabled = !enabled
        }
    }

    #if canImport(ServiceManagement)
        private func updateLaunchAtLoginService(_ enabled: Bool) {
            let service = ServiceManagement.SMAppService.mainApp
            do {
                if enabled {
                    try service.register()
                } else {
                    try service.unregister()
                }
            } catch {
                // Non-fatal: service management may fail in
                // sandboxed/debug environments.
            }
        }
    #endif

    // MARK: - Debug actions

    #if DEBUG
        /// Re-runs the onboarding wizard from the beginning.
        /// Debug-only: lets developers verify the onboarding flow
        /// without resetting the app's data.
        public func replayOnboarding() {
            core.showOnboardingReplay()
        }

        /// Debug-only: clears the persisted language-model selection so the
        /// app reverts to the hardware-recommended default.
        public func clearSelectedModel() {
            Task { await core.modelManager.clearSelectedModel() }
        }
    #endif

    // MARK: - Calendar actions

    /// Whether a calendar is enabled (checked).
    public func isCalendarEnabled(_ calendarID: String) -> Bool {
        guard let enabled = enabledCalendarIDs else { return true }
        return enabled.contains(calendarID)
    }

    /// Toggle a calendar on/off. Persists to settings and refreshes upcoming.
    public func toggleCalendar(_ calendarID: String) async {
        let allCalendarIDs = calendarGroups
            .flatMap(\.calendars)
            .map(\.id)

        var newSet: Set<String>
        if let current = enabledCalendarIDs {
            newSet = current
            if newSet.contains(calendarID) {
                newSet.remove(calendarID)
            } else {
                newSet.insert(calendarID)
            }
        } else {
            // Was nil (all enabled) -> switching one off means all-except-one
            newSet = Set(allCalendarIDs)
            newSet.remove(calendarID)
        }

        // If all are now enabled, store nil for simplicity
        if newSet.count == allCalendarIDs.count {
            enabledCalendarIDs = nil
        } else {
            enabledCalendarIDs = newSet
        }

        do {
            let updated = enabledCalendarIDs
            try await core.store.updateSettings { settings in
                settings.enabledCalendarIDs = updated
            }
            // Refresh upcoming to reflect the change
            let now = Date()
            await core.calendar.refreshUpcoming(
                window: DateInterval(
                    start: now,
                    end: now.addingTimeInterval(
                        CalendarService.upcomingWindowSeconds
                    )
                )
            )
        } catch {
            // Revert UI on failure
            enabledCalendarIDs = nil
        }
    }

    // MARK: - System Audio actions

    /// Runs the tone-probe to check system-audio permission.
    /// Used by Request Access, Retry, and Validate buttons.
    public func requestSystemAudio() async {
        isValidatingSystemAudio = true
        await core.requestSystemAudioPermission()
        isValidatingSystemAudio = false
    }

    /// Opens System Settings to the system-audio privacy pane.
    /// Delegates to the shared deeplink helper on `Permissions`.
    public func openSystemAudioSettings() {
        core.permissions.openSystemAudioSettings()
    }

    // MARK: - Permission actions

    /// Open System Settings to the appropriate privacy pane.
    public func openPermissionSettings(for kind: PermissionKind) {
        let url = core.permissions.settingsURL(for: kind)
        NSWorkspace.shared.open(url)
    }

    /// Request access for a specific permission. Only effective when the
    /// permission is `.notDetermined` (macOS won't re-prompt after denial).
    /// After the request completes, the permission state updates automatically
    /// through the observable `core.permissions` properties.
    public func requestPermission(for kind: PermissionKind) async {
        switch kind {
        case .microphone:
            await core.permissions.requestMicrophone()
        case .systemAudio:
            await core.requestSystemAudioPermission()
        case .calendar:
            let result = await core.calendar.requestAccess()
            let mapped: PermissionState = switch result {
            case .authorized: .authorized
            case .denied, .restricted: .denied
            case .notDetermined: .notDetermined
            }
            core.permissions.noteCalendar(mapped)
        case .notifications:
            let granted = await core.permissions.requestNotifications()
            // noteNotifications is called inside requestNotifications
            _ = granted
        }
    }

    // MARK: - Lifecycle

    /// Load initial data (calendars, settings, launch-at-login, and
    /// live permission statuses).
    ///
    /// Launch-at-login reads `SMAppService.mainApp.status` as the source
    /// of truth (the user can toggle it in System Settings > Login Items,
    /// so the stored bool may drift). Permission statuses are refreshed
    /// from their live system sources so the overview reflects reality.
    public func load() async {
        // Refresh all permission statuses from the system
        await core.refreshAllPermissions()

        do {
            let settings = try await core.store.settings()
            enabledCalendarIDs = settings.enabledCalendarIDs
            exitOnWindowClose = settings.exitOnWindowClose
            globalRecordShortcutEnabled = settings.globalRecordShortcutEnabled
            menuBarLeadTime = MenuBarLeadTime(
                seconds: settings.menuBarLeadTimeSeconds
            )
            monitorForMeetings = settings.monitorForMeetings
            ignoredMeetingApps = settings.ignoredMeetingApps
            calendarNotificationMode = settings.calendarNotificationMode
            stopRecordingAutomatically = settings.stopRecordingAutomatically
            autoExportMarkdownDirectory = settings.autoExportMarkdownDirectory
            mcpServerEnabled = settings.mcpServerEnabled
            aiAnalysisEnabled = settings.aiAnalysisEnabled
            customVocabularyEnabled = settings.customVocabularyResolved
            calendarVocabularyEnabled = settings.calendarVocabularyEnabled
            vocabularyTerms = settings.customVocabulary
        } catch {
            enabledCalendarIDs = nil
        }

        await core.modelManager.refresh()
        await core.speechEngines.refresh()

        // SMAppService is the source of truth for launch-at-login
        launchAtLogin = readLaunchAtLoginStatus()

        showStayVisibleRow = await core.notificationsUseBannerStyle()

        let infos = await core.calendar.calendars()
        calendarGroups = Self.groupCalendars(infos)
    }

    /// Re-fetches the calendar list from EventKit. Called on app-foreground
    /// so that newly added accounts appear without restarting.
    public func reloadCalendars() async {
        guard calendarState == .authorized else { return }
        let infos = await core.calendar.calendars()
        calendarGroups = Self.groupCalendars(infos)
    }

    // MARK: - Grouping (pure, testable)

    /// Groups CalendarInfo items by sourceTitle.
    public static func groupCalendars(
        _ infos: [CalendarInfo]
    ) -> [CalendarGroup] {
        let grouped = Dictionary(grouping: infos, by: \.sourceTitle)
        return grouped
            .sorted { $0.key < $1.key }
            .map { source, calendars in
                CalendarGroup(
                    id: source,
                    sourceTitle: source,
                    calendars: calendars.sorted { $0.title < $1.title }
                )
            }
    }
}

// MARK: - Computed forwarding properties (extracted for type_body_length)

public extension SettingsViewModel {
    /// The update checker status, forwarded from AppCore.
    var updateStatus: UpdateStatus {
        core.updateChecker.status
    }

    /// Whether any AI model is available (active model exists).
    var modelAvailable: Bool {
        core.modelManager.isModelAvailable
    }

    /// Display name of the currently active model, or `nil` if none.
    var activeModelDisplayName: String? {
        guard let id = core.modelManager.activeModelID else { return nil }
        return LLMModelCatalog.model(id: id)?.displayName
    }

    /// Permission states for each kind.
    var microphoneState: PermissionState {
        core.permissions.microphone
    }

    var systemAudioState: SystemAudioPermissionState {
        core.permissions.systemAudio
    }

    var calendarState: PermissionState {
        core.permissions.calendar
    }

    var notificationsState: PermissionState {
        core.permissions.notifications
    }

    /// Whether the calendar notification picker should be disabled
    /// (calendar access not authorized).
    var calendarNotificationsDisabled: Bool {
        calendarState != .authorized
    }

    /// The MCP server's live lifecycle state, forwarded from AppCore. The
    /// Settings row renders its caption from this (truth), while the toggle
    /// reflects `mcpServerEnabled` (intent).
    var mcpServerState: MCPServerState {
        core.mcpServer.state
    }

    /// Whether the target speech engine is downloaded and ready.
    var speechTargetReady: Bool {
        core.speechEngines.targetReady
    }

    /// Summary label for the target speech engine (e.g. "Apple Speech
    /// (English only)" or "Whisper").
    var speechSummaryLabel: String {
        core.speechEngines.summaryLabel
    }
}

// MARK: - Notification settings actions

public extension SettingsViewModel {
    /// Toggles the "monitor for meetings" setting. Persists to the store
    /// and posts `.monitorForMeetingsDidChange` so AppCore refreshes its
    /// cached flag.
    func setMonitorForMeetings(_ enabled: Bool) async {
        monitorForMeetings = enabled
        do {
            try await core.store.updateSettings { settings in
                settings.monitorForMeetings = enabled
            }
            NotificationCenter.default.post(
                name: .monitorForMeetingsDidChange,
                object: nil
            )
        } catch {
            monitorForMeetings = !enabled
        }
    }

    /// Updates the calendar notification mode. Persists to the store
    /// and posts `.calendarNotificationModeDidChange` so AppCore
    /// reschedules timers.
    func setCalendarNotificationMode(
        _ mode: CalendarNotificationMode
    ) async {
        let previous = calendarNotificationMode
        calendarNotificationMode = mode
        do {
            try await core.store.updateSettings { settings in
                settings.calendarNotificationMode = mode
            }
            NotificationCenter.default.post(
                name: .calendarNotificationModeDidChange,
                object: nil
            )
        } catch {
            calendarNotificationMode = previous
        }
    }

    /// Re-reads the macOS notification alert style and updates
    /// `showStayVisibleRow`. Called on `NSApplication.didBecomeActive`
    /// so the row disappears right after the user switches to Alerts
    /// in System Settings.
    func refreshAlertStyle() async {
        showStayVisibleRow = await core.notificationsUseBannerStyle()
    }

    /// Opens System Settings to the Notifications pane so the user can
    /// change Biscotti's notification style to Alerts.
    func openNotificationSettings() {
        NSWorkspace.shared.open(
            core.permissions.settingsURL(for: .notifications)
        )
    }

    /// Toggles the "stop recording automatically" setting. Persists to
    /// the store and posts `.stopRecordingAutomaticallyDidChange` so
    /// AppCore refreshes its cached flag.
    func setStopRecordingAutomatically(_ enabled: Bool) async {
        stopRecordingAutomatically = enabled
        do {
            try await core.store.updateSettings { settings in
                settings.stopRecordingAutomatically = enabled
            }
            NotificationCenter.default.post(
                name: .stopRecordingAutomaticallyDidChange,
                object: nil
            )
        } catch {
            stopRecordingAutomatically = !enabled
        }
    }

    // MARK: - Automatic Markdown export

    /// Asks for a folder and turns the automatic export on, saving the
    /// chosen path. Does nothing when the user cancels the panel.
    func chooseAutoExportDirectory() async {
        guard let url = presentDirectoryPanel() else { return }
        await setAutoExportMarkdownDirectory(url.path)
    }

    /// Turns the automatic export off by clearing the saved folder.
    func turnOffAutoExport() async {
        await setAutoExportMarkdownDirectory(nil)
    }

    /// Persists the export folder (`nil` = off) and posts
    /// `.autoExportMarkdownDirectoryDidChange` so AppCore refreshes its cache.
    /// Reverts the local value if the store write fails.
    func setAutoExportMarkdownDirectory(_ path: String?) async {
        let previous = autoExportMarkdownDirectory
        autoExportMarkdownDirectory = path
        do {
            try await core.store.updateSettings { settings in
                settings.autoExportMarkdownDirectory = path
            }
            NotificationCenter.default.post(
                name: .autoExportMarkdownDirectoryDidChange,
                object: nil
            )
        } catch {
            autoExportMarkdownDirectory = previous
        }
    }
}

// MARK: - MCP Server actions

public extension SettingsViewModel {
    /// Toggles the "MCP" setting. Persists to the store and posts
    /// `.mcpServerEnabledDidChange` so AppCore starts/stops the server live.
    /// The optimistic update is kept even when the server later fails to
    /// start — the user's intent is preserved (functional spec §2.3).
    func setMCPServerEnabled(_ enabled: Bool) async {
        mcpServerEnabled = enabled
        do {
            try await core.store.updateSettings { settings in
                settings.mcpServerEnabled = enabled
            }
            NotificationCenter.default.post(
                name: .mcpServerEnabledDidChange,
                object: nil
            )
        } catch {
            // Revert on failure
            mcpServerEnabled = !enabled
        }
    }

    /// Re-attempts the MCP server bind after a failure (the Retry button).
    func retryMCPServer() async {
        await core.mcpServer.start()
    }
}

// MARK: - AI Enhancements actions

public extension SettingsViewModel {
    /// Toggles the "AI Analysis & Summary" setting. Persists to the
    /// store with optimistic update; reverts on failure.
    func setAIAnalysisEnabled(_ enabled: Bool) async {
        aiAnalysisEnabled = enabled
        do {
            try await core.store.updateSettings { settings in
                settings.aiAnalysisEnabled = enabled
            }
        } catch {
            aiAnalysisEnabled = !enabled
        }
    }

    /// Loads the effective summary prompt (custom if set, else factory default).
    func loadEffectivePrompt() async -> String {
        await core.effectiveSummaryPrompt()
    }

    /// The factory-default summary prompt, surfaced for sheet initialization
    /// without importing Intelligence in the view.
    var defaultSummaryPrompt: String {
        core.defaultSummaryPrompt
    }

    /// Persists the summary prompt using the clear-to-default rule.
    ///
    /// No settings reload is needed: no visible Settings row reflects the
    /// stored prompt value. The effective prompt is loaded on-demand when
    /// the sheet reopens (via `loadEffectivePrompt`).
    func saveSummaryPrompt(_ text: String) async {
        try? await core.saveSummaryPrompt(text)
    }
}

// MARK: - Custom Vocabulary actions

public extension SettingsViewModel {
    /// Handles a request to toggle custom vocabulary. When turning on while
    /// the target engine has no vocabulary support, shows the alert instead.
    func requestCustomVocabularyEnabled(_ enabled: Bool) async {
        if enabled, !appCore.speechEngines.isVocabularyCapable(appCore.speechEngines.target) {
            showRequiresVocabularyEngineAlert = true
            return
        }
        await setCustomVocabularyEnabled(enabled)
    }

    /// Switches to the vocabulary-capable engine and enables custom vocabulary.
    /// Called from the "Requires {VocabEngine}" alert's confirm action.
    func switchToVocabularyEngine() async {
        showRequiresVocabularyEngineAlert = false
        let vocabEngine = appCore.speechEngines.vocabularyEngine
        if appCore.speechEngines.isReady(vocabEngine) {
            await appCore.speechEngines.writeSelectionChosen(vocabEngine)
        } else {
            await appCore.speechEngines.download(vocabEngine)
        }
        await setCustomVocabularyEnabled(true)
    }

    /// Alert title: "Requires {VocabEngine}".
    var requiresVocabularyEngineAlertTitle: String {
        let engineName = SpeechEngineDisplay.name(appCore.speechEngines.vocabularyEngine)
        return "Requires \(engineName)"
    }

    /// Button text: "Switch to {VocabEngine}".
    var requiresVocabularyEngineButtonText: String {
        let engineName = SpeechEngineDisplay.name(appCore.speechEngines.vocabularyEngine)
        return "Switch to \(engineName)"
    }

    /// Alert message for "Requires {VocabEngine}". Two variants
    /// depending on whether the vocabulary engine is already downloaded.
    var requiresVocabularyEngineAlertMessage: String {
        let vocabEngine = appCore.speechEngines.vocabularyEngine
        let engineName = SpeechEngineDisplay.name(vocabEngine)
        let capableNames = SpeechEngine.allCases
            .filter(\.supportsCustomVocabulary)
            .map { SpeechEngineDisplay.name($0) }
            .joined(separator: " and ")
        if appCore.speechEngines.isReady(vocabEngine) {
            return "Custom vocabulary works with \(capableNames). Switching uses \(engineName) for new transcripts."
        } else {
            let size = SpeechEngineDisplay.sizeLabel(vocabEngine) ?? ""
            return "Custom vocabulary works with \(capableNames). Switching downloads \(engineName) (\(size)) and uses it for new transcripts."
        }
    }

    /// Toggles the master custom vocabulary switch. Persists with
    /// optimistic update; reverts on failure.
    func setCustomVocabularyEnabled(_ enabled: Bool) async {
        customVocabularyEnabled = enabled
        do {
            try await core.store.updateSettings { settings in
                settings.customVocabularyEnabled = enabled
            }
        } catch {
            customVocabularyEnabled = !enabled
        }
    }

    /// Toggles the calendar-derived vocabulary switch. Persists with
    /// optimistic update; reverts on failure.
    func setCalendarVocabularyEnabled(_ enabled: Bool) async {
        calendarVocabularyEnabled = enabled
        do {
            try await core.store.updateSettings { settings in
                settings.calendarVocabularyEnabled = enabled
            }
        } catch {
            calendarVocabularyEnabled = !enabled
        }
    }

    /// Adds a term to the vocabulary list. Returns a validation error
    /// if the term is invalid, or `nil` on success. Whitespace-only
    /// input is silently ignored (returns `nil`, adds nothing).
    func addVocabularyTerm(_ raw: String) async -> VocabularyTermError? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.count > VocabularyLimits.maxSingleTermLength {
            return .tooLong
        }

        if let existing = vocabularyTerms.first(where: {
            $0.caseInsensitiveCompare(trimmed) == .orderedSame
        }) {
            return .duplicate(existing)
        }

        vocabularyTerms.append(trimmed)
        do {
            let updated = vocabularyTerms
            try await core.store.updateSettings { settings in
                settings.customVocabulary = updated
            }
        } catch {
            vocabularyTerms.removeLast()
        }
        return nil
    }

    /// Removes the term at the given index.
    func removeVocabularyTerm(at index: Int) async {
        guard vocabularyTerms.indices.contains(index) else { return }
        let removed = vocabularyTerms.remove(at: index)
        do {
            let updated = vocabularyTerms
            try await core.store.updateSettings { settings in
                settings.customVocabulary = updated
            }
        } catch {
            vocabularyTerms.insert(removed, at: index)
        }
    }

    /// Updates the term at the given index. Returns a validation error
    /// if the new value is invalid, or `nil` on success.
    func updateVocabularyTerm(
        at index: Int, to raw: String
    ) async -> VocabularyTermError? {
        guard vocabularyTerms.indices.contains(index) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespaces)

        // Empty edit reverts silently
        guard !trimmed.isEmpty else { return nil }

        if trimmed.count > VocabularyLimits.maxSingleTermLength {
            return .tooLong
        }

        // Duplicate check excludes the term being edited
        if let existing = vocabularyTerms.enumerated().first(where: {
            $0.offset != index
                && $0.element.caseInsensitiveCompare(trimmed) == .orderedSame
        }) {
            return .duplicate(existing.element)
        }

        let previous = vocabularyTerms[index]
        vocabularyTerms[index] = trimmed
        do {
            let updated = vocabularyTerms
            try await core.store.updateSettings { settings in
                settings.customVocabulary = updated
            }
        } catch {
            vocabularyTerms[index] = previous
        }
        return nil
    }
}

// MARK: - Update actions

public extension SettingsViewModel {
    /// Triggers a one-off update check.
    func checkForUpdate() async {
        await core.updateChecker.check()
    }

    /// Opens the release page for an available update.
    func openUpdate() {
        guard let url = core.updateChecker.releaseURL else { return }
        NSWorkspace.shared.open(url)
    }
}
