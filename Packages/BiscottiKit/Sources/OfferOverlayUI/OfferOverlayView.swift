import AppKit
import DesignSystem
import Notifications
import SwiftUI

/// The floating prompt: source icon, title, the action button, a close button,
/// and a bar along the bottom that drains as the display time runs out.
public struct OfferOverlayView: View {
    /// Fixed width of the pill; the height follows the content.
    public static let width: CGFloat = 480

    private static let cornerRadius: CGFloat = 20
    private static let barHeight: CGFloat = 3
    private static let iconSize: CGFloat = 34

    let model: OfferOverlayModel
    let icon: NSImage?

    public init(model: OfferOverlayModel, icon: NSImage?) {
        self.model = model
        self.icon = icon
    }

    public var body: some View {
        HStack(spacing: 12) {
            iconView
            titles
            Spacer(minLength: 8)
            actionButton
            closeButton
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .padding(.vertical, 12)
        .frame(width: Self.width)
        .background(Tokens.cardFill)
        .overlay(alignment: .bottomLeading) { progressBar }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Tokens.cardStroke, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.22), radius: 14, y: 6)
        // Room for the shadow, so the panel does not clip it.
        .padding(.horizontal, 24)
        .padding(.top, 8)
        .padding(.bottom, 26)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilitySummary)
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
    }

    @ViewBuilder
    private var iconView: some View {
        if let icon {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: Self.iconSize, height: Self.iconSize)
                .accessibilityHidden(true)
        }
    }

    private var titles: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(model.prompt.title)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(Color.ink)
                .lineLimit(1)
                .truncationMode(.tail)
            if let subtitle = model.visibleSubtitle {
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(Tokens.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .layoutPriority(-1)
    }

    private var actionButton: some View {
        Button(model.prompt.button.title) { model.pressButton() }
            .buttonStyle(JoinRecordButtonStyle())
            .fixedSize()
    }

    private var closeButton: some View {
        Button {
            model.close()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Tokens.secondaryText)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Tokens.neutralChip))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Dismiss")
        .accessibilityLabel("Dismiss")
    }

    /// Drains from full width to nothing as the display time runs out.
    private var progressBar: some View {
        GeometryReader { proxy in
            Rectangle()
                .fill(Tokens.accentFill)
                .frame(width: proxy.size.width * model.remainingFraction)
        }
        .frame(height: Self.barHeight)
        .accessibilityHidden(true)
    }

    private var accessibilitySummary: String {
        // VoiceOver is local to the user, so it may read the private detail.
        [model.prompt.title, model.prompt.privateDetail ?? model.prompt.subtitle]
            .compactMap(\.self)
            .joined(separator: ", ")
    }
}

#Preview("Meeting detected") {
    OfferOverlayView(
        model: OfferOverlayModel(
            prompt: OfferPrompt(
                id: "preview.adhoc",
                categoryID: "",
                userInfo: [:],
                title: "Meeting detected",
                subtitle: "Safari",
                sourceBundleID: "com.apple.Safari",
                button: OfferPromptButton(title: "Start Recording", actionID: "record")
            ),
            onOutcome: { _ in }
        ),
        icon: NSApp.applicationIconImage
    )
    .padding()
}

#Preview("Calendar meeting with join link") {
    OfferOverlayView(
        model: OfferOverlayModel(
            prompt: OfferPrompt(
                id: "preview.calendar",
                categoryID: "",
                userInfo: [:],
                title: "Meeting starting",
                subtitle: "From your calendar",
                privateDetail: "Weekly product sync with a rather long title",
                sourceBundleID: nil,
                button: OfferPromptButton(title: "Record & Join", actionID: "join")
            ),
            onOutcome: { _ in }
        ),
        icon: NSApp.applicationIconImage
    )
    .padding()
}
