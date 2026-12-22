import AppCore
import AudioImport
import Calendar
import DataStore
import DesignSystem
import HomeUI
import ImportUI
import MeetingDetailUI
import MeetingListUI
import OnboardingUI
import RecordingUI
import SettingsUI
import SwiftUI
import UniformTypeIdentifiers

/// The main app window: a `NavigationSplitView` with a sidebar (Home +
/// Past Meetings section + Upcoming section + Settings) and a detail pane routed by
/// `AppCore.route`. The stateful Record button lives in the toolbar.
public struct AppShellView: View {
    @Bindable private var viewModel: AppShellViewModel

    /// Bound to the search field in the toolbar. Two-way synced with
    /// AppCore's `meetingsQuery` via `.onChange` to avoid feedback loops.
    @State private var searchText = ""

    /// Drives the File > Import Audio File... open panel.
    @State private var showImportPanel = false

    /// Drives focus of the native `.searchable` field via `.searchFocused`
    /// (available on macOS 15+). Set when `focusSearch()` bumps
    /// `searchFocusToken` (⌘F).
    @FocusState private var searchFieldFocused: Bool

    public init(viewModel: AppShellViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        Group {
            if viewModel.showOnboarding {
                // Full-window takeover for onboarding (C5)
                OnboardingView(
                    viewModel: viewModel.onboardingViewModel
                )
                .background(Tokens.contentBackground)
            } else {
                mainWindow
            }
        }
        .background(Color.wall.ignoresSafeArea())
        // A well-formed link whose target vanished foregrounds the app
        // and explains itself; a later failure replaces an earlier one.
        .alert(
            viewModel.linkError?.title ?? "",
            isPresented: Binding(
                get: { viewModel.linkError != nil },
                set: { if !$0 { viewModel.dismissLinkError() } }
            )
        ) {
            Button("OK") { viewModel.dismissLinkError() }
        } message: {
            Text(viewModel.linkError?.message ?? "")
        }
        // Welcome alert (model generation upgrade) — native .alert,
        // same style as the "Apple Speech requires macOS 26" alert
        // (app icon at top, bold title, body, buttons).
        .alert(
            "More accurate, faster transcription",
            isPresented: $viewModel.welcomeAlertPresented
        ) {
            Button("Not Now", role: .cancel) {
                viewModel.welcomeAlertDismiss()
            }
            Button("See New Models") {
                viewModel.welcomeAlertSeeModels()
            }
            .keyboardShortcut(.defaultAction)
        } message: {
            Text("New models make half the errors, or run up to 16\u{00D7} faster.")
        }
        // Two-way sync between the search field and AppCore's query.
        // Harmless during onboarding (no field is shown).
        .onChange(of: searchText) { _, newValue in
            if newValue != viewModel.meetingsQuery {
                viewModel.setMeetingsQuery(newValue)
            }
        }
        .onChange(of: viewModel.meetingsQuery) { _, newValue in
            if newValue != searchText {
                searchText = newValue
            }
        }
        .onChange(of: viewModel.showOnboarding) { _, isOnboarding in
            // Only reset when replaying (VM has advanced past welcome);
            // skip on first launch where the VM is already at defaults.
            if isOnboarding,
               viewModel.onboardingViewModel.currentStep != .welcome
            {
                viewModel.onboardingViewModel.resetForReplay()
            }
        }
        .task {
            // The app delegate normally starts the launch; this waits for it.
            await viewModel.onLaunch()
            viewModel.checkWelcomeAlert()
        }
        .fileImporter(
            isPresented: $showImportPanel,
            allowedContentTypes: ImportFileClassifier.allowedContentTypes,
            allowsMultipleSelection: true
        ) { result in
            if case let .success(urls) = result {
                // Future-proof: acquire security-scoped access even
                // though the non-sandboxed app can read directly.
                let accessing = urls.filter {
                    $0.startAccessingSecurityScopedResource()
                }
                viewModel.importFiles(urls.map(ImportEntry.file))
                for url in accessing {
                    url.stopAccessingSecurityScopedResource()
                }
            }
        }
        .fileDialogConfirmationLabel("Import")
        .onChange(of: viewModel.importPanelRequested) { _, requested in
            if requested {
                showImportPanel = true
                viewModel.consumeImportPanelRequest()
            }
        }
        .onAppear {
            if viewModel.importPanelRequested {
                showImportPanel = true
                viewModel.consumeImportPanelRequest()
            }
        }
        // Window drop target + visual overlay. The installer is a
        // zero-size lifecycle hook: it adds WindowDropView to the
        // window's theme frame (covering toolbar + content) and
        // lets it manage the OverlayPanel child window.
        .background {
            WindowDropTargetInstaller(
                model: viewModel.dropTarget,
                isEnabled: { !viewModel.showOnboarding },
                onDrop: { viewModel.importFiles($0) }
            )
        }
    }

    // MARK: - Main window

    /// The single, all-native app window for every supported macOS version.
    ///
    /// Uses the system `.searchable` field in the toolbar. macOS anchors that
    /// field trailing-most and re-sorts it to the edge of its placement region,
    /// so the Record button sits to its *left* — we accept the platform's native
    /// ordering rather than fighting it with custom fields or toolbar hacks.
    /// Programmatic focus (⌘F / `focusSearch()`) drives the native field through
    /// `.searchFocused`, which is available on macOS 15+.
    private var mainWindow: some View {
        // The app sidebar is always shown: a constant `.all` visibility plus
        // removing the toolbar's sidebar toggle. The Meetings screen has its
        // own list-pane toggle instead.
        NavigationSplitView(columnVisibility: .constant(.all)) {
            sidebar
                .toolbar(removing: .sidebarToggle)
        } detail: {
            detailContent
        }
        .searchable(text: $searchText, prompt: "Search")
        .searchFocused($searchFieldFocused)
        .toolbar {
            homeToolbarItem
            meetingListToggleToolbarItem
            recordToolbarItem
        }
        .onChange(of: viewModel.searchFocusToken) { _, _ in
            searchFieldFocused = true
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Brand lockup
            sidebarBrandLockup
                .padding(.horizontal, Tokens.spacingSM)
                .padding(.bottom, Tokens.spacingSM)

            // Home row
            homeRow
                .padding(.horizontal, Tokens.spacingSM)

            Divider()
                .padding(.vertical, Tokens.spacingSM)

            // RECORDING NOW section (above Past Meetings while recording)
            if viewModel.isRecording {
                RecordingNowSection(viewModel: viewModel)
            }

            // Past Meetings section
            if !viewModel.pastMeetings.isEmpty {
                PastMeetingsSidebarSection(viewModel: viewModel)
            }

            // Upcoming section
            if viewModel.hasCalendarAccess,
               !viewModel.upcomingEvents.isEmpty
            {
                upcomingSection
            }

            Spacer()

            Divider()
                .padding(.vertical, Tokens.spacingSM)

            // Imported row (visible once the import session starts)
            if viewModel.hasImportSession {
                importedRow
                    .padding(.horizontal, Tokens.spacingSM)
                    .padding(.bottom, 2)
            }

            // Upgrade prompt for Whisper users who never chose intentionally
            if viewModel.showUpgradePrompt {
                upgradePromptRow
                    .padding(.horizontal, Tokens.spacingSM)
                    .padding(.bottom, 2)
            }

            // Settings (pinned bottom)
            settingsRow
                .padding(.horizontal, Tokens.spacingSM)
                .padding(.bottom, Tokens.spacingSM)
        }
        .frame(minWidth: 100, idealWidth: 110)
        .background(Color.sidebarTint)
    }

    private var sidebarBrandLockup: some View {
        HStack(spacing: 6) {
            BrandMark()
            Text("Biscotti")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.ink)
        }
        .padding(.vertical, Tokens.spacingXS)
    }

    private var homeRow: some View {
        Button {
            viewModel.showHome()
        } label: {
            HStack(spacing: Tokens.spacingSM) {
                Image(systemName: "house")
                    .foregroundStyle(
                        viewModel.route == .home
                            ? Color.sage
                            : Tokens.secondaryText
                    )
                Text("Home")
                    .font(.body)
                Spacer()
            }
            .padding(.vertical, Tokens.spacingXS)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(
            viewModel.route == .home
                ? Tokens.accentWashStrong
                : Color.clear,
            in: RoundedRectangle(cornerRadius: 4)
        )
    }

    private var upcomingSection: some View {
        UpcomingSidebarSection(viewModel: viewModel)
    }

    // MARK: - Detail pane

    private var detailContent: some View {
        DetailContentView(viewModel: viewModel)
    }
}

// MARK: - Toolbar content

/// Extracted to keep `AppShellView` under the type-body-length limit.
private extension AppShellView {
    var settingsRow: some View {
        Button {
            viewModel.showSettings()
        } label: {
            HStack(spacing: Tokens.spacingSM) {
                Image(systemName: "gearshape")
                    .foregroundStyle(
                        viewModel.route == .settings
                            ? Color.sage
                            : Tokens.secondaryText
                    )
                Text("Settings")
                    .font(.body)
                Spacer()
                if viewModel.isUpdateAvailable {
                    Circle()
                        .fill(Color.sage)
                        .frame(width: 8, height: 8)
                        .accessibilityLabel("Update available")
                }
            }
            .padding(.vertical, Tokens.spacingXS)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(
            viewModel.route == .settings
                ? Tokens.accentWashStrong
                : Color.clear,
            in: RoundedRectangle(cornerRadius: 4)
        )
    }

    var importedRow: some View {
        Button {
            viewModel.showImport()
        } label: {
            HStack(spacing: Tokens.spacingSM) {
                Image(systemName: "square.and.arrow.down")
                    .foregroundStyle(
                        viewModel.route == .importing
                            ? Color.sage
                            : Tokens.secondaryText
                    )
                Text("Imported")
                    .font(.body)
                Spacer()
                if viewModel.isImportConverting {
                    ProgressView()
                        .controlSize(.mini)
                }
            }
            .padding(.vertical, Tokens.spacingXS)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(
            viewModel.route == .importing
                ? Tokens.accentWashStrong
                : Color.clear,
            in: RoundedRectangle(cornerRadius: 4)
        )
    }

    /// Sidebar row telling the user about new model choices. No dismiss action
    /// — clicking opens Settings and the model-choice sheet. The prompt appears
    /// whenever `sttEngineChosenInGeneration < currentModelGeneration`
    /// (functional spec SS8.6 item 4, ui_design SS7.2). Small (metaText) size
    /// — the welcome alert carries the prominent upgrade copy.
    var upgradePromptRow: some View {
        Button {
            viewModel.handleUpgradePromptTapped()
        } label: {
            HStack(spacing: Tokens.spacingSM) {
                Image(systemName: "arrow.up.circle")
                    .foregroundStyle(.sage)
                Text("New models available")
                    .font(Tokens.metaText)
                    .foregroundStyle(.inkSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
            }
            .padding(.vertical, Tokens.spacingXS)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ToolbarContentBuilder
    var homeToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button {
                viewModel.showHome()
            } label: {
                Image(systemName: "house")
            }
            .help("Home")
            .disabled(viewModel.isHome)
        }
    }

    /// The Meetings list hide/show toggle, right of Home. Only on the
    /// Meetings screen.
    @ToolbarContentBuilder
    var meetingListToggleToolbarItem: some ToolbarContent {
        if viewModel.showsMeetingListToggle {
            ToolbarItem(placement: .navigation) {
                let label = viewModel.isMeetingListVisible
                    ? "Hide Meeting List"
                    : "Show Meeting List"
                Button {
                    viewModel.toggleMeetingList()
                } label: {
                    Image(systemName: "sidebar.left")
                }
                .help(label)
                .accessibilityLabel(label)
            }
        }
    }

    /// Wraps `recordButton` in a `ToolbarItem`. On macOS 26+, hides the
    /// shared (Liquid Glass) background so the custom sage/red fill renders
    /// without extra system-drawn edges.
    @ToolbarContentBuilder
    var recordToolbarItem: some ToolbarContent {
        if #available(macOS 26.0, *) {
            ToolbarItem(placement: .primaryAction) {
                recordButton
            }
            .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .primaryAction) {
                recordButton
            }
        }
    }

    /// The stateful Record affordance: a live recording indicator while
    /// recording, otherwise the idle "Record" button.
    @ViewBuilder
    var recordButton: some View {
        if viewModel.isRecording {
            RecordingToolbarButton(viewModel: viewModel)
                .disabled(viewModel.isOnRecordingPage)
        } else {
            Button {
                Task { await viewModel.startRecording() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "record.circle")
                    Text("Record")
                }
            }
            .buttonStyle(ToolbarRecordButtonStyle(fill: .accentFill))
            .help("Start recording")
        }
    }
}

/// Extracted to keep `AppShellView` under the type-body-length limit.
/// Routes the detail pane based on `AppCore.route`.
private struct DetailContentView: View {
    let viewModel: AppShellViewModel

    var body: some View {
        switch viewModel.route {
        case .home:
            // Home paints its own paper background internally.
            HomeView(viewModel: viewModel.homeViewModel)

        case .recording:
            RecordingView(
                viewModel: viewModel.recordingViewModel
            )
            .background(Tokens.contentBackground)

        case .meetings:
            MeetingsSplitView(viewModel: viewModel)

        case let .event(key):
            EventPreviewView(
                viewModel: viewModel.eventPreviewViewModel(for: key)
            )
            .id(key)
            .background(Tokens.contentBackground)

        case .settings:
            SettingsView(viewModel: viewModel.settingsViewModel)

        case .onboarding:
            // Handled by the full-window takeover above; should not reach here.
            EmptyView()

        case .importing:
            ImportView(viewModel: viewModel.importViewModel)
                .background(Tokens.contentBackground)
        }
    }
}

/// Extracted to keep `AppShellView` under the type-body-length limit.
/// The past-meetings sidebar section: the most recent meetings, then a
/// "See all" row that opens the full Meetings screen.
private struct PastMeetingsSidebarSection: View {
    let viewModel: AppShellViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("PAST MEETINGS")
                .kicker()
                .foregroundStyle(.inkSecondary)
                .padding(.horizontal, Tokens.spacingMD)
                .padding(.bottom, Tokens.spacingXS)

            ForEach(viewModel.pastMeetings) { meeting in
                Button {
                    viewModel.selectMeeting(meeting.id)
                } label: {
                    UpcomingEventRow(
                        title: meeting.title,
                        timeText: viewModel.pastMeetingDateText(for: meeting),
                        twoLine: true
                    )
                    .padding(.vertical, Tokens.spacingXS)
                    .padding(.horizontal, Tokens.spacingSM)
                }
                .buttonStyle(.plain)
                .background(
                    viewModel.isPastMeetingRowHighlighted(meeting.id)
                        ? Tokens.accentWashStrong
                        : Color.clear,
                    in: RoundedRectangle(cornerRadius: 4)
                )
            }

            if viewModel.showsSeeAllPastMeetings {
                seeAllRow
            }

            Divider()
                .padding(.vertical, Tokens.spacingSM)
        }
    }

    private var seeAllRow: some View {
        Button {
            viewModel.showMeetings()
        } label: {
            HStack(spacing: Tokens.spacingXS) {
                Text("See all")
                    .font(.body)
                Text("\(viewModel.pastMeetingsCount)")
                    .font(.monoMeta)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                Spacer()
            }
            .foregroundStyle(.inkSecondary)
            .padding(.vertical, Tokens.spacingXS)
            .padding(.horizontal, Tokens.spacingSM)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(
            viewModel.isSeeAllPastMeetingsSelected
                ? Tokens.accentWashStrong
                : Color.clear,
            in: RoundedRectangle(cornerRadius: 4)
        )
    }
}

/// Extracted to keep `AppShellView` under the type-body-length limit.
/// The upcoming-events sidebar section.
private struct UpcomingSidebarSection: View {
    let viewModel: AppShellViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("UPCOMING")
                .kicker()
                .foregroundStyle(.inkSecondary)
                .padding(.horizontal, Tokens.spacingMD)
                .padding(.bottom, Tokens.spacingXS)

            ForEach(viewModel.upcomingEvents) { event in
                Button {
                    viewModel.selectEvent(event.id)
                } label: {
                    UpcomingEventRow(
                        title: event.title,
                        timeText: viewModel.tickTimeText(for: event),
                        platformBadge: event.conferencePlatform,
                        twoLine: true
                    )
                    .padding(.vertical, Tokens.spacingXS)
                    .padding(.horizontal, Tokens.spacingSM)
                }
                .buttonStyle(.plain)
                .background(
                    viewModel.route == .event(event.id)
                        ? Tokens.accentWashStrong
                        : Color.clear,
                    in: RoundedRectangle(cornerRadius: 4)
                )
            }

            Divider()
                .padding(.vertical, Tokens.spacingSM)
        }
    }
}

/// Extracted to keep `AppShellView` under the type-body-length limit.
/// The Meetings two-pane: native list + detail or placeholder.
private struct MeetingsSplitView: View {
    let viewModel: AppShellViewModel

    /// The list pane's preferred width, set by dragging the divider.
    /// Persisted (on drag end) so it survives hiding the list and relaunching.
    @AppStorage("meetingListWidth")
    private var storedListWidth: Double = MeetingListPaneLayout.defaultWidth

    /// The live preferred width while the divider is being dragged.
    @State private var dragListWidth: Double?

    /// The list's actual rendered width, which is below the preferred
    /// width when the window is too narrow. Drags start from this.
    @State private var renderedListWidth: Double = MeetingListPaneLayout.defaultWidth

    var body: some View {
        // A plain HStack with our own divider instead of `HSplitView`:
        // inserting a column into a live `HSplitView` lays it out at its
        // minimum width, so re-showing the list came back cramped. Here the
        // width is ours. The list is an optional first child and the detail
        // keeps its position, so hiding/showing the list doesn't rebuild
        // the meeting view (which would reload it and reset playback).
        HStack(spacing: 0) {
            if viewModel.isMeetingListVisible {
                // Layout priority: the list takes its preferred width when
                // there's room, and otherwise only what's left after the
                // detail's minimum, shrinking to its own minimum before the
                // detail gives way.
                MeetingListView(
                    viewModel: viewModel.meetingListViewModel
                )
                .frame(
                    minWidth: MeetingListPaneLayout.minWidth,
                    maxWidth: MeetingListPaneLayout.clamp(
                        dragListWidth ?? storedListWidth
                    )
                )
                .layoutPriority(1)
                .onGeometryChange(for: Double.self) { proxy in
                    Double(proxy.size.width)
                } action: { width in
                    renderedListWidth = width
                }

                PaneResizeDivider(
                    renderedWidth: renderedListWidth,
                    onDrag: { dragListWidth = $0 },
                    onEnd: {
                        if let width = dragListWidth {
                            storedListWidth = width
                        }
                        dragListWidth = nil
                    }
                )
                .zIndex(1) // drag area overlaps the detail's edge
            }

            detailPane
                .frame(minWidth: 360, maxWidth: .infinity)
                .background(Tokens.contentBackground)
        }
    }

    private var detailPane: some View {
        ZStack {
            let selection = viewModel.meetingsSelection
            if selection.count == 1, let id = selection.first {
                MeetingDetailView(
                    viewModel: viewModel.meetingDetailViewModel(
                        for: id
                    )
                )
                .id(id)
            } else if selection.count > 1 {
                MultiSelectPlaceholder(
                    count: selection.count,
                    listViewModel: viewModel.meetingListViewModel
                )
            } else {
                ContentUnavailableView {
                    Label {
                        Text("No Meeting Selected")
                            .font(.serifHeadline)
                    } icon: {
                        Image(systemName: "quote.bubble")
                    }
                } description: {
                    Text(
                        "Select a meeting to see its transcript and details."
                    )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

/// Width limits for the Meetings list pane.
enum MeetingListPaneLayout {
    static let minWidth: Double = 200
    static let maxWidth: Double = 420
    static let defaultWidth: Double = 300

    static func clamp(_ width: Double) -> Double {
        min(max(width, minWidth), maxWidth)
    }
}

/// The draggable divider between the Meetings list and detail: a hairline
/// with a wider invisible grab area and the column-resize pointer. Reports
/// the clamped preferred width while dragging and signals the drag's end.
private struct PaneResizeDivider: View {
    /// The list's current rendered width (the drag's starting point).
    let renderedWidth: Double
    let onDrag: (Double) -> Void
    let onEnd: () -> Void

    /// The list width when the current drag began.
    @State private var dragStartWidth: Double?

    var body: some View {
        Rectangle()
            .fill(Tokens.hairline)
            .frame(width: 1)
            .frame(maxHeight: .infinity)
            .overlay {
                Color.clear
                    .frame(width: 9)
                    .contentShape(Rectangle())
                    .pointerStyle(.columnResize)
                    .gesture(drag)
            }
            .accessibilityHidden(true)
            .onDisappear {
                // A drag cut off by the list hiding never reaches `.onEnded`.
                if dragStartWidth != nil {
                    dragStartWidth = nil
                    onEnd()
                }
            }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { value in
                let start = dragStartWidth ?? renderedWidth
                dragStartWidth = start
                onDrag(
                    MeetingListPaneLayout.clamp(start + value.translation.width)
                )
            }
            .onEnded { _ in
                dragStartWidth = nil
                onEnd()
            }
    }
}

/// Placeholder shown when more than one meeting is selected.
/// Displays a count and a Delete button that triggers the confirmation.
private struct MultiSelectPlaceholder: View {
    let count: Int
    let listViewModel: MeetingListViewModel

    var body: some View {
        ContentUnavailableView {
            Label {
                Text("\(count) Meetings Selected")
                    .font(.serifHeadline)
            } icon: {
                Image(systemName: "checkmark.circle")
            }
        } actions: {
            Button(role: .destructive) {
                listViewModel.requestDeleteSelection()
            } label: {
                Text("Delete \(count) Meetings")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Recording toolbar button (light alert style)

/// The toolbar recording button: light alert style with a pulsing dot
/// and "REC m:ss" label. Extracted to keep `AppShellView` under the
/// type-body-length limit.
private struct RecordingToolbarButton: View {
    let viewModel: AppShellViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulsing = false

    var body: some View {
        Button {
            viewModel.showRecording()
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(Color.signalRed)
                    .frame(width: 8, height: 8)
                    .opacity(pulsing ? 0.4 : 1.0)
                    .animation(
                        reduceMotion
                            ? nil
                            : .easeInOut(duration: 0.8)
                            .repeatForever(autoreverses: true),
                        value: pulsing
                    )

                Text("REC \(viewModel.recordingElapsedText)")
                    .font(.monoMetaMedium)
                    .contentTransition(.identity)
                    .animation(nil, value: viewModel.recordingElapsedText)
            }
            .padding(.horizontal, 16)
            .frame(height: 32)
        }
        .buttonStyle(LightAlertButtonStyle())
        .help("Go to recording")
        .animation(nil, value: viewModel.isRecording)
        .onAppear {
            guard !reduceMotion else { return }
            pulsing = true
        }
    }
}

// MARK: - Sidebar RECORDING NOW section

/// A sidebar section showing the in-progress recording's title with a
/// "Recording" subtitle. Tapping navigates to the recording pane.
private struct RecordingNowSection: View {
    let viewModel: AppShellViewModel

    private var isSelected: Bool {
        viewModel.route == .recording
    }

    /// "Recording", with a serious capture issue appended in the heavier
    /// face: "Recording · **No mic audio**".
    private var subtitle: Text {
        guard let note = viewModel.recordingStatusNote else {
            return Text("Recording")
        }
        // Medium, not `.bold()`: only the Regular and Medium JetBrains Mono
        // faces are bundled, so Medium is the heaviest weight that renders.
        return Text("Recording \u{00B7} \(Text(note).font(.monoMetaMedium))")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("RECORDING NOW")
                .kicker()
                .foregroundStyle(Color.inkSecondary)
                .padding(.horizontal, Tokens.spacingMD)
                .padding(.bottom, Tokens.spacingXS)

            Button {
                viewModel.showRecording()
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(viewModel.recordingMeetingTitle)
                        .font(.body)
                        .foregroundStyle(Color.ink)
                        .lineLimit(1)

                    subtitle
                        .font(.monoMeta)
                        .foregroundStyle(Color.inkSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, Tokens.spacingXS)
                .padding(.horizontal, Tokens.spacingSM)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(
                isSelected
                    ? Tokens.accentWashStrong
                    : Color.clear,
                in: RoundedRectangle(cornerRadius: 4)
            )

            Divider()
                .padding(.vertical, Tokens.spacingSM)
        }
    }
}

#if DEBUG
    #Preview("App Shell") {
        let core = try! PreviewAppCore.make() // swiftlint:disable:this force_try
        let viewModel = AppShellViewModel(core: core)
        AppShellView(viewModel: viewModel)
            .frame(width: 700, height: 500)
    }
#endif
