import AppCore
import AppKit
import Calendar
import DataStore
import DesignSystem
import Intelligence
import ModelManagementUI
import Permissions
import SummaryPromptUI
import SwiftUI

/// In-window settings screen. General preferences, permissions overview
/// with inline request/grant actions, and calendar include/exclude.
public struct SettingsView: View {
    /// Internal (not private) so cross-file extensions in
    /// SettingsSystemAudioRow.swift and SettingsCalendarSection.swift
    /// can bind to it.
    @Bindable var viewModel: SettingsViewModel
    @State private var showAlertsHelp = false
    @State private var showManageModels = false
    @State private var showSpeechModels = false
    /// Internal (not private) so the cross-file calendar section extension
    /// can present the sheet.
    @State var showConnectCalendar = false
    @State private var summaryPromptModel: SummaryPromptModel?
    @State var showVocabularyListSheet = false
    /// Internal (not private) so the cross-file MCP row extension
    /// (`SettingsMCPRow.swift`) can present the help sheet.
    @State var showMCPHelp = false
    /// Internal (not private) so the cross-file MCP row extension
    /// (`SettingsMCPRow.swift`) can present the toggle-on confirmation
    /// alert (functional spec §2.1).
    @State var showMCPConfirm = false
    /// Internal (not private) so the cross-file Ignored Apps row extension
    /// (`SettingsIgnoredAppsRow.swift`) can present its sheet.
    @State var showIgnoredAppsSheet = false

    public init(viewModel: SettingsViewModel) {
        self.viewModel = viewModel
    }

    /// Canonical section titles in display order. Each section's header
    /// is driven from this array (`sectionTitles[N]`), so reordering here
    /// reorders the rendered headers. Debug is appended in debug builds.
    static let sectionTitles = [
        "General",
        "Permissions",
        "Notifications",
        "AI Enhancements",
        "Custom Vocabulary",
        "Import/Export",
        "Calendars"
    ]

    /// Muted caption trailing the AI Enhancements header.
    static let aiEnhancementsHeaderCaption = "AI runs locally on your Mac."

    /// Page-level heading, styled like content-page serif titles
    /// (EventPreview, MeetingDetail).
    static let pageTitle = "Settings"

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.spacingMD) {
                Text(Self.pageTitle)
                    .font(.biscottiSerif(27))
                    .tracking(-0.27)
                    .foregroundStyle(.ink)
                    // Match the grouped Form's internal leading inset
                    .padding(.leading, Tokens.groupedFormLeadingInset)

                Form {
                    generalSection
                    permissionsSection
                    notificationsSection
                    aiEnhancementsSection
                    customVocabularySection
                    importExportSection
                    calendarSection

                    #if DEBUG
                        debugSection
                    #endif
                }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
                .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: Tokens.contentColumnMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.vertical, Tokens.homeVerticalPadding)
        }
        .background(Tokens.contentBackground)
        .task { await viewModel.load() }
    }

    // MARK: - General section

    private var generalSection: some View {
        Section(Self.sectionTitles[0]) {
            Toggle(
                "Launch at login",
                isOn: launchAtLoginBinding
            )
            VStack(alignment: .leading, spacing: Tokens.spacingXS) {
                Toggle(
                    "Keep app running in tray",
                    isOn: keepRunningInTrayBinding
                )
                Text("Biscotti will continue running in menu bar, even if window is closed.")
                    .font(Tokens.metadataFont)
                    .foregroundStyle(Tokens.secondaryText)
            }
            Toggle(
                "Global shortcut to start recording (\u{2318}\u{21E7}R)",
                isOn: globalRecordShortcutBinding
            )
            VStack(alignment: .leading, spacing: Tokens.spacingXS) {
                Toggle(
                    "Stop Recording Automatically",
                    isOn: stopRecordingAutomaticallyBinding
                )
                Text("Stop recording when we detect your meeting has ended.")
                    .font(Tokens.metadataFont)
                    .foregroundStyle(Tokens.secondaryText)
            }
            Picker(
                "Show next meeting in menu bar",
                selection: menuBarLeadTimeBinding
            ) {
                ForEach(MenuBarLeadTime.allCases) { option in
                    Text(option.displayText).tag(option)
                }
            }
            appUpdatesRow
            mcpRow
        }
    }

    // MARK: - Calendar helpers (section body is in SettingsCalendarSection.swift)

    func calendarRow(_ cal: CalendarInfo) -> some View {
        Toggle(isOn: calendarBinding(cal.id)) {
            HStack(spacing: Tokens.spacingSM) {
                Circle()
                    .fill(Color(hex: cal.colorHex))
                    .frame(width: 10, height: 10)
                Text(cal.title)
            }
        }
    }

    func calendarBinding(_ id: String) -> Binding<Bool> {
        Binding(
            get: { viewModel.isCalendarEnabled(id) },
            set: { _ in Task { await viewModel.toggleCalendar(id) } }
        )
    }

    // MARK: - Permissions section

    private var permissionsSection: some View {
        Section(Self.sectionTitles[1]) {
            permissionRow(
                "Microphone", state: viewModel.microphoneState, kind: .microphone
            )
            systemAudioRow
            permissionRow(
                "Calendar", state: viewModel.calendarState, kind: .calendar
            )
            permissionRow(
                "Notifications", state: viewModel.notificationsState, kind: .notifications
            )
        }
    }

    private func permissionRow(
        _ label: String,
        state: PermissionState,
        kind: PermissionKind
    ) -> some View {
        HStack {
            Image(
                systemName: state == .authorized
                    ? "checkmark.circle.fill"
                    : "exclamationmark.triangle.fill"
            )
            .foregroundStyle(
                state == .authorized ? .sage : .warningOchre
            )

            Text(label)

            Spacer()

            Text(state.displayText)
                .font(Tokens.metadataFont)
                .foregroundStyle(Tokens.secondaryText)

            permissionActionButton(state: state, kind: kind)
        }
    }

    /// Shows the appropriate action button for a permission's current state:
    /// - `.notDetermined` -> "Request Access" (triggers the OS permission prompt)
    /// - `.denied` -> "Open Settings" (deep link to System Settings)
    /// - `.authorized` -> no button
    @ViewBuilder
    func permissionActionButton(
        state: PermissionState,
        kind: PermissionKind
    ) -> some View {
        switch state {
        case .notDetermined:
            Button("Request Access") {
                Task { await viewModel.requestPermission(for: kind) }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

        case .denied:
            Button("Open Settings") {
                viewModel.openPermissionSettings(for: kind)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

        case .authorized:
            EmptyView()
        }
    }

    // MARK: - Debug section

    #if DEBUG
        private var debugSection: some View {
            Section("Debug") {
                Button {
                    viewModel.replayOnboarding()
                } label: {
                    Label("Replay Onboarding", systemImage: "arrow.counterclockwise")
                }
                .foregroundStyle(.sage)

                Button {
                    viewModel.clearSelectedModel()
                } label: {
                    Label("Clear Selected LLM", systemImage: "arrow.uturn.backward")
                }
                .foregroundStyle(.sage)

                deleteImportedMeetingsRow
            }
        }
    #endif
}

// MARK: - AI Enhancements section

private extension SettingsView {
    var aiEnhancementsSection: some View {
        Section {
            VStack(alignment: .leading, spacing: Tokens.spacingXS) {
                Toggle(
                    "AI Analysis & Summary",
                    isOn: aiAnalysisEnabledBinding
                )
                .disabled(!viewModel.modelAvailable)
                Text(
                    "Generate a title and summary from the transcript, and guess the names of speakers from context."
                )
                .font(Tokens.metadataFont)
                .foregroundStyle(Tokens.secondaryText)
            }

            summaryPromptRow

            speechToTextModelRow

            aiLanguageModelRow
        } header: {
            HStack {
                Text(Self.sectionTitles[3])
                Spacer()
                Text(Self.aiEnhancementsHeaderCaption)
                    .font(Tokens.metadataFont)
                    .foregroundStyle(Tokens.secondaryText)
            }
        }
        .sheet(isPresented: $showManageModels) {
            ManageModelsSheet(
                viewModel: ManageModelsViewModel(core: viewModel.appCore)
            )
        }
        .sheet(isPresented: $showSpeechModels) {
            SpeechModelSheet(
                viewModel: SpeechModelSheetViewModel(core: viewModel.appCore)
            )
        }
        .onChange(of: viewModel.showSpeechModelsRequested, initial: true) { _, _ in
            if viewModel.consumeSpeechModelsRequest() {
                showSpeechModels = true
            }
        }
        .sheet(item: $summaryPromptModel) { model in
            SummaryPromptSheet(
                model: model,
                onSave: { text in
                    Task {
                        await viewModel.saveSummaryPrompt(text)
                    }
                    summaryPromptModel = nil
                },
                onRegenerate: { _, _ in },
                onCancel: {
                    summaryPromptModel = nil
                }
            )
        }
    }

    var summaryPromptRow: some View {
        HStack {
            VStack(alignment: .leading, spacing: Tokens.spacingXS) {
                Text("Summary Prompt")
                Text("Customize the instructions used to write meeting summaries.")
                    .font(Tokens.metadataFont)
                    .foregroundStyle(Tokens.secondaryText)
            }

            Spacer()

            Button("Customize\u{2026}") {
                Task {
                    let effective = await viewModel.loadEffectivePrompt()
                    // Setting summaryPromptModel drives the .sheet(item:)
                    // presentation, so the model is guaranteed to be populated
                    // when the sheet content is first evaluated.
                    summaryPromptModel = SummaryPromptModel(
                        workingText: effective,
                        initialText: effective,
                        defaultText: viewModel.defaultSummaryPrompt,
                        mode: .global
                    )
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .disabled(!viewModel.aiAnalysisEnabled)
    }

    var speechToTextModelRow: some View {
        HStack {
            VStack(alignment: .leading, spacing: Tokens.spacingXS) {
                Text("Speech to Text Model")
                Text("The model used to transcribe meetings")
                    .font(Tokens.metadataFont)
                    .foregroundStyle(Tokens.secondaryText)
            }

            Spacer()

            if viewModel.speechTargetReady {
                Text(viewModel.speechSummaryLabel)
                    .font(Tokens.metadataFont)
                    .foregroundStyle(Tokens.secondaryText)
                Button("Manage") {
                    showSpeechModels = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else {
                Button("Download\u{2026}") {
                    showSpeechModels = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    var aiLanguageModelRow: some View {
        HStack {
            VStack(alignment: .leading, spacing: Tokens.spacingXS) {
                Text("AI Language Model")
                Text("The AI model used to summarize meetings")
                    .font(Tokens.metadataFont)
                    .foregroundStyle(Tokens.secondaryText)
            }

            Spacer()

            if let displayName = viewModel.activeModelDisplayName {
                Text(displayName)
                    .font(Tokens.metadataFont)
                    .foregroundStyle(Tokens.secondaryText)
                Button("Manage") {
                    showManageModels = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else {
                Button("Download\u{2026}") {
                    showManageModels = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    var aiAnalysisEnabledBinding: Binding<Bool> {
        Binding(
            get: {
                viewModel.modelAvailable
                    ? viewModel.aiAnalysisEnabled
                    : false
            },
            set: { newValue in
                Task { await viewModel.setAIAnalysisEnabled(newValue) }
            }
        )
    }
}

// MARK: - Notifications section

private extension SettingsView {
    var notificationsSection: some View {
        Section(Self.sectionTitles[2]) {
            // Row 1: Monitor for Meetings
            VStack(alignment: .leading, spacing: Tokens.spacingXS) {
                Toggle(
                    "Monitor for Meetings",
                    isOn: monitorForMeetingsBinding
                )
                Text(
                    "Notify when ad-hoc meeting detected."
                )
                .font(Tokens.metadataFont)
                .foregroundStyle(Tokens.secondaryText)
            }

            // Ignored Apps (only while Monitor for Meetings is on)
            if viewModel.monitorForMeetings {
                ignoredAppsRow
                detectMeetingTabsRow
            }

            // Meeting prompt style: on-screen prompt vs macOS notification
            VStack(alignment: .leading, spacing: Tokens.spacingXS) {
                Picker(
                    "Meeting Prompts",
                    selection: meetingPromptStyleBinding
                ) {
                    ForEach(MeetingPromptStyle.allCases) { style in
                        Text(style.displayText).tag(style)
                    }
                }
                Text(
                    "Show offers to record, and the auto-stop countdown, as a prompt at the top of the screen or as a notification."
                )
                .font(Tokens.metadataFont)
                .foregroundStyle(Tokens.secondaryText)
            }

            // Row 2: Calendar Event Notifications
            VStack(alignment: .leading, spacing: Tokens.spacingXS) {
                Picker(
                    "Calendar Event Notifications",
                    selection: calendarNotificationModeBinding
                ) {
                    ForEach(CalendarNotificationMode.allCases) { mode in
                        Text(mode.displayText).tag(mode)
                    }
                }
                .disabled(viewModel.calendarNotificationsDisabled)

                if viewModel.calendarNotificationsDisabled {
                    requiresCalendarAccessBadge
                }

                Text(
                    "Show a notification to record and join when a calendar event starts."
                )
                .font(Tokens.metadataFont)
                .foregroundStyle(Tokens.secondaryText)
            }

            // Row 3: Notifications Stay Visible (only when alertStyle == .banner)
            if viewModel.showStayVisibleRow {
                stayVisibleRow
            }
        }
        .onReceive(
            NotificationCenter.default.publisher(
                for: NSApplication.didBecomeActiveNotification
            )
        ) { _ in
            Task { await viewModel.refreshAlertStyle() }
        }
        .sheet(isPresented: $showAlertsHelp) {
            AlertsHelpSheet(viewModel: viewModel)
        }
    }

    var stayVisibleRow: some View {
        HStack {
            VStack(alignment: .leading, spacing: Tokens.spacingXS) {
                Text("Notifications Stay Visible")
                Text(
                    "Make notifications stay open until clicked or dismissed."
                )
                .font(Tokens.metadataFont)
                .foregroundStyle(Tokens.secondaryText)
            }
            Spacer()
            Button("Enable") {
                showAlertsHelp = true
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    var requiresCalendarAccessBadge: some View {
        HStack(spacing: 4) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption2)
            Text("Requires Calendar Access")
                .font(.caption)
        }
        .foregroundStyle(Tokens.warningChipText)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            Capsule().fill(Tokens.warningChipFill)
        )
    }

    var monitorForMeetingsBinding: Binding<Bool> {
        Binding(
            get: { viewModel.monitorForMeetings },
            set: { newValue in
                Task { await viewModel.setMonitorForMeetings(newValue) }
            }
        )
    }

    /// Opt-in: also treat a meeting page open in a browser as a meeting.
    var detectMeetingTabsRow: some View {
        VStack(alignment: .leading, spacing: Tokens.spacingXS) {
            Toggle(
                "Detect Meetings in Browser Tabs",
                isOn: Binding(
                    get: { viewModel.detectMeetingTabs },
                    set: { newValue in
                        Task { await viewModel.setDetectMeetingTabs(newValue) }
                    }
                )
            )
            Text(
                "Also notify for a meeting open in Safari or a Chromium-based browser (Chrome, Edge, Brave, Arc…) while you are muted. macOS asks once to let Biscotti read each browser's tabs; addresses are only checked for meeting links."
            )
            .font(Tokens.metadataFont)
            .foregroundStyle(Tokens.secondaryText)
        }
    }

    var meetingPromptStyleBinding: Binding<MeetingPromptStyle> {
        Binding(
            get: { viewModel.meetingPromptStyle },
            set: { newValue in
                Task { await viewModel.setMeetingPromptStyle(newValue) }
            }
        )
    }

    var calendarNotificationModeBinding: Binding<CalendarNotificationMode> {
        Binding(
            get: {
                viewModel.calendarNotificationsDisabled
                    ? .never
                    : viewModel.calendarNotificationMode
            },
            set: { newValue in
                Task {
                    await viewModel.setCalendarNotificationMode(newValue)
                }
            }
        )
    }
}

// MARK: - General section bindings & App Updates row

private extension SettingsView {
    var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { viewModel.launchAtLogin },
            set: { newValue in
                Task { await viewModel.setLaunchAtLogin(newValue) }
            }
        )
    }

    /// Inverted binding: "Keep running in tray" is the logical
    /// opposite of the stored "exit on window close" setting.
    var keepRunningInTrayBinding: Binding<Bool> {
        Binding(
            get: { !viewModel.exitOnWindowClose },
            set: { newValue in
                Task { await viewModel.setExitOnWindowClose(!newValue) }
            }
        )
    }

    var globalRecordShortcutBinding: Binding<Bool> {
        Binding(
            get: { viewModel.globalRecordShortcutEnabled },
            set: { newValue in
                Task { await viewModel.setGlobalRecordShortcut(newValue) }
            }
        )
    }

    var stopRecordingAutomaticallyBinding: Binding<Bool> {
        Binding(
            get: { viewModel.stopRecordingAutomatically },
            set: { newValue in
                Task {
                    await viewModel.setStopRecordingAutomatically(newValue)
                }
            }
        )
    }

    var menuBarLeadTimeBinding: Binding<MenuBarLeadTime> {
        Binding(
            get: { viewModel.menuBarLeadTime },
            set: { newValue in
                Task { await viewModel.setMenuBarLeadTime(newValue) }
            }
        )
    }

    /// Static title for the update row.
    static let appUpdatesTitle = "App Version"

    var appUpdatesRow: some View {
        HStack {
            VStack(alignment: .leading, spacing: Tokens.spacingXS) {
                Text(Self.appUpdatesTitle)
                Text(updateSubtitle)
                    .font(Tokens.metadataFont)
                    .foregroundStyle(Tokens.secondaryText)
            }

            Spacer()

            updateActionButton
        }
    }

    var updateSubtitle: String {
        switch viewModel.updateStatus {
        case .idle, .checking:
            "Checking\u{2026}"
        case let .upToDate(version):
            "You're up to date: \(version)"
        case let .updateAvailable(version, _):
            "Update available: \(version)"
        case let .failed(version):
            if let version {
                "Update check failed. Current version: \(version)"
            } else {
                "Update check failed."
            }
        }
    }

    @ViewBuilder
    var updateActionButton: some View {
        switch viewModel.updateStatus {
        case .idle, .checking:
            Button("Check for Update") {}
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(true)

        case .upToDate, .failed:
            Button("Check for Update") {
                Task { await viewModel.checkForUpdate() }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

        case .updateAvailable:
            Button("Update") {
                viewModel.openUpdate()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }
}

// Color(hex:) initializer is in DesignSystem/CalendarContextBlock.swift

#if DEBUG
    #Preview("Settings") {
        let core = try! PreviewAppCore.make() // swiftlint:disable:this force_try
        let viewModel = SettingsViewModel(core: core)
        SettingsView(viewModel: viewModel)
            .frame(width: 500, height: 600)
    }
#endif
