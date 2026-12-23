import Foundation
import SwiftData

// MARK: - AppSettings

/// Singleton-ish application settings stored in SwiftData.
@Model public final class AppSettings {
    /// JSON-encoded backing store for `customVocabulary`. SwiftData cannot materialize
    /// generic `Array<String>` from on-disk stores in SPM modules; `Data` works reliably.
    private var customVocabularyData = Data()

    /// User-defined vocabulary terms for transcription biasing.
    @Transient public var customVocabulary: [String] {
        get { (try? JSONDecoder().decode([String].self, from: customVocabularyData)) ?? [] }
        set { customVocabularyData = (try? JSONEncoder().encode(newValue)) ?? Data() }
    }

    public var launchAtLogin: Bool = false

    /// When true, closing the last window or pressing Cmd+Q terminates the app.
    /// When false (the default), those actions just hide the window and the app
    /// stays alive in the menu bar.
    public var exitOnWindowClose: Bool = false

    /// Whether the global ⌘⇧R hotkey is active. When true, pressing
    /// ⌘⇧R anywhere in the OS starts a Biscotti recording.
    public var globalRecordShortcutEnabled: Bool = true

    /// Lead time (in seconds) before a meeting start at which the menu bar
    /// shows the detailed "next meeting" text. `0` means never show.
    /// Default: 3600 (1 hour before).
    public var menuBarLeadTimeSeconds: Int = 3600

    /// Whether meeting-detected notifications are presented.
    public var monitorForMeetings: Bool = true

    /// JSON-encoded backing store for `ignoredMeetingApps` (same Data-backed
    /// pattern as `customVocabularyData`).
    private var ignoredMeetingAppsData = Data()

    /// Bundle IDs that never trigger a meeting-detected notification, in the
    /// order the user added them.
    @Transient public var ignoredMeetingApps: [String] {
        get { (try? JSONDecoder().decode([String].self, from: ignoredMeetingAppsData)) ?? [] }
        set { ignoredMeetingAppsData = (try? JSONEncoder().encode(newValue)) ?? Data() }
    }

    /// Whether a meeting page open in a browser tab counts as a meeting,
    /// so a call joined muted is detected. Off by default: reading tab
    /// addresses needs the user's permission to control each browser.
    public var detectMeetingTabs: Bool = false

    /// Whether recording auto-stops when all mic users leave.
    public var stopRecordingAutomatically: Bool = true

    /// Raw string backing for `CalendarNotificationMode`. Stored as a
    /// String for SwiftData safety (same pattern as other enum-backed fields).
    public var calendarNotificationModeRaw: String = "allMeetings"

    /// Raw string backing for `MeetingPromptStyle`: whether offers to record
    /// and the auto-stop countdown appear as an on-screen prompt or as a
    /// macOS notification.
    public var meetingPromptStyleRaw: String = "overlay"

    /// Whether the user has completed the onboarding wizard.
    public var onboardingComplete: Bool = false

    /// Whether AI analysis (summary + speaker inference) runs automatically
    /// after transcription completes. Default: on.
    public var aiAnalysisEnabled: Bool = true

    /// The stable ID of the user's chosen LLM model (e.g. "gemma-4-12b").
    /// Empty string means no explicit choice yet (drives migration/fallback).
    public var selectedModelID: String = ""

    /// User's custom meeting-summary instruction prompt. Empty means "use the
    /// built-in default" (so the shipped default can evolve for non-customizers).
    public var summaryPrompt: String = ""

    /// Master switch for custom vocabulary. When false no prompt is sent at all.
    ///
    /// `nil` means the user has never touched the toggle, so the shipped
    /// default still applies. Resolve through
    /// `AppSettingsData.customVocabularyResolved` rather than reading this
    /// directly — that keeps the default in one place, so it can be flipped
    /// for every non-customizer without a migration. Off while in beta.
    public var customVocabularyEnabled: Bool?

    /// Whether per-meeting terms are derived from the associated calendar event.
    public var calendarVocabularyEnabled: Bool = true

    /// Whether the local MCP server (loopback, read-only tools) runs. Off by
    /// default; AppCore starts/stops the server to match.
    public var mcpServerEnabled: Bool = false

    /// The user's STT engine selection: "" (no explicit choice), "apple", or
    /// "whisper". Empty means follow the recommendation policy.
    public var sttEngineSelection: String = ""

    /// The user's chosen Apple Speech locale identifier (e.g. "en_US").
    /// Empty means unresolved (default locale applies).
    public var appleSpeechLocale: String = ""

    /// Generation counter for model awareness. Default 0 (never seen the
    /// selection screen). Set to `SpeechEnginePolicy.currentModelGeneration`
    /// when the user sees the model-choice sheet (any entry point), completes
    /// onboarding's model step, or clicks the sidebar upgrade prompt. App-made
    /// writes (persistTargetIfUnset, existing-user pin) do NOT set it.
    /// The sidebar "New models available" prompt appears whenever this value
    /// is less than the current generation.
    public var sttEngineChosenInGeneration: Int = 0

    /// Generation counter for the welcome alert. Default 0 (never shown).
    /// Set to `SpeechEnginePolicy.currentModelGeneration` the first time the
    /// welcome alert is presented. The alert shows on the first main-window
    /// appearance when both `sttGenerationWelcomeShown` and
    /// `sttEngineChosenInGeneration` are less than `currentModelGeneration`.
    public var sttGenerationWelcomeShown: Int = 0

    /// JSON-encoded backing store for `enabledCalendarIDs`. Uses the same
    /// Data-backed pattern as `customVocabularyData` to avoid SwiftData's
    /// `[String]` materialization issues in SPM modules.
    private var enabledCalendarIDsData = Data()

    /// The set of calendar identifiers the user has enabled. `nil` means all
    /// calendars are enabled (the default).
    @Transient public var enabledCalendarIDs: Set<String>? {
        get {
            guard !enabledCalendarIDsData.isEmpty else { return nil }
            guard let array = try? JSONDecoder().decode([String].self, from: enabledCalendarIDsData) else {
                return nil
            }
            return Set(array)
        }
        set {
            if let newValue {
                enabledCalendarIDsData = (try? JSONEncoder().encode(Array(newValue).sorted())) ?? Data()
            } else {
                enabledCalendarIDsData = Data()
            }
        }
    }

    public init(
        customVocabulary: [String] = [],
        launchAtLogin: Bool = false,
        exitOnWindowClose: Bool = false,
        globalRecordShortcutEnabled: Bool = true,
        menuBarLeadTimeSeconds: Int = 3600,
        monitorForMeetings: Bool = true,
        ignoredMeetingApps: [String] = [],
        stopRecordingAutomatically: Bool = true,
        detectMeetingTabs: Bool = false,
        calendarNotificationModeRaw: String = "allMeetings",
        meetingPromptStyleRaw: String = "overlay",
        onboardingComplete: Bool = false,
        enabledCalendarIDs: Set<String>? = nil,
        aiAnalysisEnabled: Bool = true,
        selectedModelID: String = "",
        summaryPrompt: String = "",
        customVocabularyEnabled: Bool? = nil,
        calendarVocabularyEnabled: Bool = true,
        mcpServerEnabled: Bool = false,
        sttEngineSelection: String = "",
        appleSpeechLocale: String = "",
        sttEngineChosenInGeneration: Int = 0,
        sttGenerationWelcomeShown: Int = 0
    ) {
        customVocabularyData = (try? JSONEncoder().encode(customVocabulary)) ?? Data()
        self.launchAtLogin = launchAtLogin
        self.exitOnWindowClose = exitOnWindowClose
        self.globalRecordShortcutEnabled = globalRecordShortcutEnabled
        self.menuBarLeadTimeSeconds = menuBarLeadTimeSeconds
        self.monitorForMeetings = monitorForMeetings
        ignoredMeetingAppsData = (try? JSONEncoder().encode(ignoredMeetingApps)) ?? Data()
        self.stopRecordingAutomatically = stopRecordingAutomatically
        self.detectMeetingTabs = detectMeetingTabs
        self.calendarNotificationModeRaw = calendarNotificationModeRaw
        self.meetingPromptStyleRaw = meetingPromptStyleRaw
        self.onboardingComplete = onboardingComplete
        if let enabledCalendarIDs {
            enabledCalendarIDsData = (try? JSONEncoder().encode(Array(enabledCalendarIDs).sorted())) ?? Data()
        }
        self.aiAnalysisEnabled = aiAnalysisEnabled
        self.selectedModelID = selectedModelID
        self.summaryPrompt = summaryPrompt
        self.customVocabularyEnabled = customVocabularyEnabled
        self.calendarVocabularyEnabled = calendarVocabularyEnabled
        self.mcpServerEnabled = mcpServerEnabled
        self.sttEngineSelection = sttEngineSelection
        self.appleSpeechLocale = appleSpeechLocale
        self.sttEngineChosenInGeneration = sttEngineChosenInGeneration
        self.sttGenerationWelcomeShown = sttGenerationWelcomeShown
    }
}
