import DesignSystem
import SwiftUI

/// Custom About window content. Shows the app icon, name, version/build,
/// and a "See Licenses" button that opens the licence window.
struct AboutView: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)

            Text("Biscotti")
                .font(.biscottiSerif(22))
                .tracking(-0.22)
                .foregroundStyle(.ink)

            Text(versionString)
                .font(Tokens.metadataFont)
                .foregroundStyle(Tokens.secondaryText)

            Button("See Licenses") {
                openWindow(id: "licences")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.sage)
            .font(.system(size: 12))
            .padding(.top, 4)
        }
        .padding(.horizontal, 40)
        .padding(.top, 24)
        .padding(.bottom, 20)
        .frame(width: 280)
    }

    private var versionString: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "Version \(version) (\(build))"
    }
}
