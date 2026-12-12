import DesignSystem
import LicenceData
import SwiftUI

// MARK: - View

struct LicenceNoticesView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            Text("Third-Party Licenses")
                .font(.biscottiSerif(22))
                .tracking(-0.22)
                .foregroundStyle(.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Tokens.spacingLG)
                .padding(.top, Tokens.spacingLG)
                .padding(.bottom, Tokens.spacingMD)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(LicenceCatalog.entries) { entry in
                        entryRow(entry)
                        if entry.id != LicenceCatalog.entries.last?.id {
                            Divider()
                                .padding(.horizontal, Tokens.spacingLG)
                        }
                    }
                }
            }

            Divider()

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.regular)
            }
            .padding(.horizontal, Tokens.spacingLG)
            .padding(.vertical, Tokens.spacingSM)
        }
        .frame(width: 600)
        .frame(minHeight: 480)
    }

    private func entryRow(_ entry: LicenceEntry) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: Tokens.spacingSM) {
                Text(entry.copyright)
                    .font(Tokens.metadataFont)
                    .foregroundStyle(Tokens.secondaryText)

                if let url = URL(string: entry.url) {
                    Link(entry.url, destination: url)
                        .font(Tokens.metadataFont)
                        .foregroundStyle(.sage)
                }

                if let text = entry.text {
                    Text(text)
                        .font(.biscottiMono(11))
                        .foregroundStyle(.ink)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Licence text not bundled. See the URL above.")
                        .font(Tokens.metadataFont)
                        .foregroundStyle(Tokens.secondaryText)
                        .italic()
                }
            }
            .padding(.top, Tokens.spacingXS)
            .padding(.bottom, Tokens.spacingSM)
        } label: {
            HStack(spacing: Tokens.spacingSM) {
                Text(entry.name)
                    .foregroundStyle(.ink)

                Text(entry.licence)
                    .font(.biscottiMono(10))
                    .foregroundStyle(Tokens.secondaryText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Tokens.neutralChip)
                    )
            }
        }
        .padding(.horizontal, Tokens.spacingLG)
        .padding(.vertical, Tokens.spacingSM)
    }
}
