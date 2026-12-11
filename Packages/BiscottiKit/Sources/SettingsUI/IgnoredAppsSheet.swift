import AppKit
import DesignSystem
import SwiftUI

/// Manages the apps whose meetings never trigger a notification. Top: the
/// ignored apps, each removable. Bottom: the apps using audio right now
/// (re-read every second while the sheet is open), each addable. Same
/// header/footer treatment as `VocabularyListSheet`.
struct IgnoredAppsSheet: View {
    @Bindable var viewModel: SettingsViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.spacingMD) {
            headerSection
            ignoredSection
            addableSection
            Divider()
            footerSection
        }
        .padding(Tokens.spacingLG)
        .frame(width: 520)
        .task { await viewModel.pollAddableAudioApps() }
    }

    // MARK: - Header

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: Tokens.spacingXS) {
            Text("SETTINGS")
                .kicker()
                .foregroundStyle(.sage)

            Text("Ignored Apps")
                .font(.biscottiSerif(27))
                .tracking(-0.27)
                .foregroundStyle(.ink)

            Text("These apps won\u{2019}t trigger meeting notifications.")
                .font(.system(size: 13))
                .foregroundStyle(.inkSecondary)
        }
    }

    // MARK: - Lists

    private var ignoredSection: some View {
        appListSection(title: "Ignored Apps") {
            if viewModel.ignoredMeetingApps.isEmpty {
                listMessage("None")
            } else {
                appRows(viewModel.ignoredMeetingApps, actionTitle: "Remove") { bundleID in
                    await viewModel.removeIgnoredApp(bundleID)
                }
            }
        }
    }

    private var addableSection: some View {
        appListSection(title: "Add App to Ignore List") {
            appRows(viewModel.addableAudioApps, actionTitle: "Ignore") { bundleID in
                await viewModel.addIgnoredApp(bundleID)
            }
            if !viewModel.addableAudioApps.isEmpty {
                InsetDivider()
            }
            listMessage("Any app using the microphone or speakers appears here.")
        }
    }

    private func appListSection(
        title: String,
        @ViewBuilder content: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: Tokens.spacingSM) {
            Text(title)
                .kicker()
                .foregroundStyle(.inkTertiary)

            ScrollView {
                VStack(spacing: 0) {
                    content()
                }
            }
            // Hug the rows, scrolling only past 200pt.
            .frame(maxHeight: 200)
            .fixedSize(horizontal: false, vertical: true)
            .homeCard()
        }
    }

    private func appRows(
        _ bundleIDs: [String],
        actionTitle: String,
        action: @escaping @MainActor (String) async -> Void
    ) -> some View {
        ForEach(bundleIDs, id: \.self) { bundleID in
            IgnoredAppRow(bundleID: bundleID, actionTitle: actionTitle) {
                Task { await action(bundleID) }
            }
            if bundleID != bundleIDs.last {
                InsetDivider()
            }
        }
    }

    private func listMessage(_ text: String) -> some View {
        Text(text)
            .font(Tokens.metadataFont)
            .foregroundStyle(Tokens.secondaryText)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 10)
            .padding(.horizontal, 14)
    }

    // MARK: - Footer

    private var footerSection: some View {
        HStack {
            Spacer()
            Button("Done") {
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
        }
    }
}

// MARK: - Row

/// One app in either list: icon, name, bundle ID, and a trailing action.
/// Falls back to the bundle ID alone when no installed app matches it.
private struct IgnoredAppRow: View {
    let bundleID: String
    let actionTitle: String
    let action: () -> Void

    var body: some View {
        let info = InstalledAppInfo(bundleID: bundleID)
        HStack(spacing: 10) {
            icon(info.icon)

            VStack(alignment: .leading, spacing: 1) {
                Text(info.name ?? bundleID)
                    .font(.system(size: 13))
                    .foregroundStyle(.ink)
                if info.name != nil {
                    Text(bundleID)
                        .font(Tokens.metadataFont)
                        .foregroundStyle(Tokens.secondaryText)
                }
            }
            .lineLimit(1)
            .truncationMode(.middle)
            .textSelection(.enabled)

            Spacer()

            Button(actionTitle, action: action)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 14)
    }

    @ViewBuilder
    private func icon(_ image: NSImage?) -> some View {
        if let image {
            Image(nsImage: image)
                .resizable()
                .frame(width: 24, height: 24)
        } else {
            Image(systemName: "app.dashed")
                .font(.system(size: 18))
                .foregroundStyle(Tokens.secondaryText)
                .frame(width: 24, height: 24)
        }
    }
}

// MARK: - Installed app lookup

/// Display name and icon for a bundle ID: from the running app when there
/// is one, else from the installed app bundle. Both nil when neither is
/// found (e.g. a background helper with no app bundle).
@MainActor
private struct InstalledAppInfo {
    let name: String?
    let icon: NSImage?

    init(bundleID: String) {
        if let running = NSRunningApplication
            .runningApplications(withBundleIdentifier: bundleID).first,
            let name = running.localizedName
        {
            self.name = name
            icon = running.icon
        } else if let url = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: bundleID
        ) {
            name = url.deletingPathExtension().lastPathComponent
            icon = NSWorkspace.shared.icon(forFile: url.path)
        } else {
            name = nil
            icon = nil
        }
    }
}
