import AppCore
import DesignSystem
import SwiftUI
import TranscriptionService

// MARK: - SpeechModelSheet

/// Sheet listing speech engines with per-state actions.
/// Presented from Settings "Speech to Text Model" row and onboarding.
public struct SpeechModelSheet: View {
    @Bindable var viewModel: SpeechModelSheetViewModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    public init(viewModel: SpeechModelSheetViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Tokens.spacingMD) {
            // Header
            Text("Speech to Text Model")
                .font(.headline)

            Text(
                "Choose the model used to transcribe your meetings. All run entirely on your Mac."
            )
            .font(Tokens.metadataFont)
            .foregroundStyle(Tokens.secondaryText)

            // Engine rows
            VStack(spacing: Tokens.spacingSM) {
                ForEach(viewModel.rows) { row in
                    SpeechEngineRowView(
                        row: row,
                        localeOptions: viewModel.localeOptions,
                        selectedLocale: viewModel.selectedLocale,
                        onDownload: { viewModel.tapDownload(row.engine) },
                        onRetry: { viewModel.tapRetry(row.engine) },
                        onChoose: { viewModel.tapChoose(row.engine) },
                        onDelete: { viewModel.tapDelete(row.engine) },
                        onLearnMore: { viewModel.showLearnMore = true },
                        onLocale: { viewModel.setLocale($0) }
                    )
                }
            }

            // Footer
            HStack {
                Spacer()
                Button("Done") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(Tokens.spacingMD * 1.5)
        .frame(width: 520)
        .task { await viewModel.onAppear() }
        // Learn more alert (macOS 15)
        .alert(
            "Apple Speech requires macOS 26",
            isPresented: $viewModel.showLearnMore
        ) {
            Button("Not Now", role: .cancel) {}
            Button("Software Update\u{2026}") {
                if let url = URL(
                    string:
                    "x-apple.systempreferences:com.apple.Software-Update-Settings.extension"
                ) {
                    openURL(url)
                }
            }
        } message: {
            Text(viewModel.learnMoreMessage)
        }
        // Turn off vocabulary alert
        .alert(
            "Turn Off Custom Vocabulary?",
            isPresented: $viewModel.showTurnOffVocabulary
        ) {
            Button("Cancel", role: .cancel) {
                viewModel.cancelTurnOffVocabulary()
            }
            Button("Turn Off and Switch") {
                viewModel.confirmTurnOffVocabulary()
            }
        } message: {
            Text(viewModel.turnOffVocabularyMessage)
        }
        // Can't delete while transcribing
        .alert(
            "Can\u{2019}t Delete While Transcribing",
            isPresented: $viewModel.showCantDeleteWhileTranscribing
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(
                "Wait until the current transcription is done before deleting models."
            )
        }
        // Delete engine confirmation
        .confirmationDialog(
            deleteDialogTitle,
            isPresented: showDeleteBinding,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                viewModel.confirmDelete()
            }
        } message: {
            if let engine = viewModel.deleteCandidate {
                Text(viewModel.deleteMessage(for: engine))
            }
        }
    }

    private var deleteDialogTitle: String {
        if let engine = viewModel.deleteCandidate {
            return "Delete \(SpeechEngineDisplay.name(engine))?"
        }
        return "Delete Model?"
    }

    private var showDeleteBinding: Binding<Bool> {
        Binding(
            get: { viewModel.deleteCandidate != nil },
            set: { if !$0 { viewModel.deleteCandidate = nil } }
        )
    }
}

// MARK: - SpeechEngineRowView

/// A single engine row in the Speech to Text Model sheet.
struct SpeechEngineRowView: View {
    let row: SpeechEngineRow
    let localeOptions: [AppleLocaleOption]
    let selectedLocale: String
    let onDownload: () -> Void
    let onRetry: () -> Void
    let onChoose: () -> Void
    let onDelete: () -> Void
    let onLearnMore: () -> Void
    let onLocale: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            // Content area (trait grid hidden when unavailable)
            VStack(alignment: .leading, spacing: 9) {
                // Recommended badge (own line)
                if row.isRecommended {
                    RecommendedBadge()
                }

                // Name line + selection control
                HStack {
                    Text(row.name)
                        .font(.system(size: 13.5, weight: .semibold))

                    Spacer()

                    selectionControl
                }

                // Trait grid
                traitGrid

                // Apple locale picker line (below grid, only when available)
                if row.showLocaleLine {
                    localeLine
                }

                // Progress / failure
                progressContent
            }

            // Footer: hairline + technical/unavailable line + primary action
            footerLine
        }
        .padding(.top, 12)
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
        .background(Color.neutralChip.opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: Tokens.buttonRadius))
    }

    // MARK: - Selection control

    @ViewBuilder
    private var selectionControl: some View {
        switch row.selection {
        case .isDefault:
            DefaultIndicator()
        case .choose:
            Button("Choose Model") {
                onChoose()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        case .none:
            EmptyView()
        }
    }

    // MARK: - Trait grid

    /// Uses a regular Grid (not LazyVGrid) so each cell retains its
    /// NSView tracking area and `.help()` tooltips work on hover.
    @ViewBuilder
    private var traitGrid: some View {
        let traits = row.traits
        let pairCount = (traits.count + 1) / 2
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 7) {
            ForEach(0 ..< pairCount, id: \.self) { pairIndex in
                let first = traits[pairIndex * 2]
                GridRow {
                    traitCell(first)
                    if pairIndex * 2 + 1 < traits.count {
                        traitCell(traits[pairIndex * 2 + 1])
                    }
                }
            }
        }
    }

    private func traitCell(_ trait: SpeechEngineRow.Trait) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(trait.isPro ? Color.sage.opacity(0.14) : Color.neutralChip)
                .frame(width: 15, height: 15)
                .overlay(
                    Image(systemName: trait.isPro ? "checkmark" : "minus")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(trait.isPro ? .sage : .inkTertiary)
                )

            Text(trait.text)
                .font(.system(size: 12.5))
                .foregroundStyle(trait.isPro ? .ink : .inkSecondary)
        }
        .contentShape(Rectangle())
        .help(trait.help ?? "")
    }

    /// "Language:" line with the locale picker, shown below the Apple
    /// trait grid when Apple is available (UI design SS2.7).
    private var localeLine: some View {
        HStack(spacing: 4) {
            Text("Language:")
                .font(Tokens.metadataFont)
                .foregroundStyle(Tokens.secondaryText)

            Picker("", selection: Binding(
                get: { selectedLocale },
                set: { onLocale($0) }
            )) {
                ForEach(localeOptions) { option in
                    Text(option.displayName).tag(option.id)
                }
            }
            .pickerStyle(.menu)
            .controlSize(.small)
            .labelsHidden()

            Spacer()
        }
    }

    // MARK: - Progress content

    @ViewBuilder
    private var progressContent: some View {
        switch row.progress {
        case let .determinate(fraction):
            VStack(alignment: .leading, spacing: 0) {
                ProgressView(value: fraction)
                Text("Downloading\u{2026}")
                    .padding(.top, -3)
                    .font(Tokens.metadataFont)
                    .foregroundStyle(Tokens.secondaryText)
            }

        case .indeterminate:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("Downloading\u{2026}")
                    .font(Tokens.metadataFont)
                    .foregroundStyle(Tokens.secondaryText)
            }

        case .preparing:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("Preparing\u{2026}")
                    .font(Tokens.metadataFont)
                    .foregroundStyle(Tokens.secondaryText)
            }

        case let .failed(message):
            Text("Download failed: \(message)")
                .font(Tokens.metadataFont)
                .foregroundStyle(.signalRedText)

        case .insufficientDisk:
            WarningChip(text: "Insufficient free space on disk")

        case .none:
            EmptyView()
        }
    }

    // MARK: - Footer line

    private var footerLine: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(Color.hairline)
                .frame(height: 0.5)
                .padding(.bottom, 8)

            if let unavailable = row.unavailable {
                HStack(spacing: 6) {
                    switch unavailable {
                    case .requiresOSUpdate:
                        WarningChip(text: "Requires macOS 26 or later")
                        Button("Learn more\u{2026}") {
                            onLearnMore()
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.sage)
                        .font(.system(size: 12))
                    case .notAvailable:
                        WarningChip(text: "Not available on this Mac")
                    }
                    Spacer()
                }
            } else {
                HStack {
                    Text(row.technicalLine)
                        .font(.biscottiMono(10.5))
                        .foregroundStyle(.inkTertiary)
                        .tracking(0.02 * 10.5)

                    Spacer()

                    primaryAction
                }
            }
        }
    }

    // MARK: - Primary action

    @ViewBuilder
    private var primaryAction: some View {
        switch row.action {
        case let .download(enabled):
            Button("Download") {
                onDownload()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!enabled)

        case .retry:
            Button("Retry") {
                onRetry()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

        case let .delete(enabled):
            Button("Delete") {
                onDelete()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!enabled)

        case .none:
            EmptyView()
        }
    }
}
