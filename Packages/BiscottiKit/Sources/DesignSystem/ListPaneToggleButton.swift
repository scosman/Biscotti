import SwiftUI

/// The Meetings screen's list-pane toggle: the system `sidebar.left` symbol
/// as a borderless icon button. Sits at the trailing end of the list header
/// to hide the list, and at the top-leading corner of the detail pane to
/// show it again.
public struct ListPaneToggleButton: View {
    /// Height of the bar the button sits in (the list header). The detail
    /// pane's expand button uses the same height so the icon doesn't jump
    /// when the list is hidden.
    public static let barHeight: CGFloat = 36

    private let isListVisible: Bool
    private let action: () -> Void

    public init(isListVisible: Bool, action: @escaping () -> Void) {
        self.isListVisible = isListVisible
        self.action = action
    }

    private var label: String {
        isListVisible ? "Hide Meeting List" : "Show Meeting List"
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: "sidebar.left")
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(.inkSecondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(label)
        .accessibilityLabel(label)
    }
}

#Preview("List Pane Toggle") {
    HStack(spacing: Tokens.spacingMD) {
        ListPaneToggleButton(isListVisible: true) {}
        ListPaneToggleButton(isListVisible: false) {}
    }
    .padding()
    .background(Color.listPaneBackground)
}
