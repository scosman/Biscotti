import DesignSystem
import SwiftUI

// MARK: - Ignored Apps row (extracted for type_body_length)

extension SettingsView {
    /// Shown under "Monitor for Meetings" while it is on: the ignored-app
    /// count and a Manage button opening `IgnoredAppsSheet`.
    var ignoredAppsRow: some View {
        HStack {
            VStack(alignment: .leading, spacing: Tokens.spacingXS) {
                Text("Ignored Apps")
                Text(viewModel.ignoredAppsSubtitle)
                    .font(Tokens.metadataFont)
                    .foregroundStyle(Tokens.secondaryText)
            }

            Spacer()

            Button("Manage") {
                showIgnoredAppsSheet = true
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .sheet(isPresented: $showIgnoredAppsSheet) {
            IgnoredAppsSheet(viewModel: viewModel)
        }
    }
}
