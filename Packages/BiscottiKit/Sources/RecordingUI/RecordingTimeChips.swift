import DesignSystem
import SwiftUI

/// Chip views for the recording pane: the track chips (or the reconnecting
/// chip) and the time chips.
///
/// Extracted from `RecordingView` to keep the main struct under the
/// lint body-length limit.
extension RecordingView {
    /// The chips row: Mic + Mac audio (or Reconnecting), Elapsed (always),
    /// Remaining/Over (conditional).
    ///
    /// The time chips are computed from the **same** `context.date` inside a
    /// single `TimelineView`, anchored to a whole-second boundary. This
    /// guarantees ELAPSED and REMAINING/OVER flip on the exact same frame --
    /// no desync from the engine's async elapsed pump.
    var timeChipsRow: some View {
        // Read outside the timeline closure so the view body observes it.
        let trackChips = viewModel.trackChips
        return TimelineView(
            .periodic(from: Self.wholeSecondAnchor(), by: 1)
        ) { context in
            let now = context.date
            let elapsed = RecordingViewModel.computeElapsed(
                startDate: viewModel.recordingStartDate,
                now: now
            )
            let chip = RecordingViewModel.remainingChip(
                scheduledEnd: viewModel.scheduledEnd,
                now: now
            )

            // A wrapping row rather than an HStack: with track values
            // ("No audio") and a Remaining chip, four chips can exceed the
            // pane's column; they wrap instead of truncating. One row
            // whenever they fit.
            FlowLayout(horizontalSpacing: 9, verticalSpacing: 9) {
                switch trackChips {
                case let .tracks(mic, system):
                    trackChip(kind: .mic, state: mic)
                    trackChip(kind: .system, state: system)
                case let .reconnecting(serious):
                    ReconnectingChip(serious: serious)
                }

                timeChip(
                    kicker: "ELAPSED",
                    value: elapsed,
                    style: .neutral
                )

                switch chip {
                case .none:
                    EmptyView()
                case let .normal(label):
                    timeChip(
                        kicker: "REMAINING",
                        value: label,
                        style: .neutral
                    )
                case let .warning(label):
                    timeChip(
                        kicker: "REMAINING",
                        value: label,
                        style: .warning
                    )
                case let .overtime(label):
                    timeChip(
                        kicker: "OVER",
                        value: label,
                        style: .warning
                    )
                }
            }
        }
    }

    /// Returns the start of the current clock second, so the periodic
    /// schedule is aligned to whole-second boundaries. Both chips flip
    /// when the wall-clock second changes, not offset by a random
    /// sub-second amount from when the view appeared.
    private static func wholeSecondAnchor() -> Date {
        let now = Date().timeIntervalSinceReferenceDate
        return Date(timeIntervalSinceReferenceDate: now.rounded(.down))
    }

    enum ChipStyle {
        case neutral
        case warning
        case error

        var fill: Color {
            switch self {
            case .neutral: Color.neutralChip
            case .warning: Tokens.warningChipFill
            case .error: Tokens.errorBackground
            }
        }

        var kickerColor: Color {
            switch self {
            case .neutral: Color.inkTertiary
            case .warning: Tokens.warningChipText
            case .error: Color.signalRedText
            }
        }

        var valueColor: Color {
            switch self {
            case .neutral: Color.ink
            case .warning: Tokens.warningChipText
            case .error: Color.signalRedText
            }
        }
    }

    func timeChip(
        kicker: String, value: String, style: ChipStyle
    ) -> some View {
        HStack(spacing: 6) {
            chipKicker(kicker, style: style)
            chipValue(value, style: style)
                .monospacedDigit()

            if style == .warning {
                warningDotView
            }
        }
        .chipPill(style)
    }

    /// A track chip: icon, kicker, then the sage live dot when healthy or a
    /// one-word value when the track has a warning.
    func trackChip(kind: TrackKind, state: TrackChipState) -> some View {
        let style = state.chipStyle
        return HStack(spacing: 6) {
            Image(systemName: state == .healthy ? kind.symbol : kind.slashedSymbol)
                .font(.system(size: 12))
                .foregroundStyle(style.kickerColor)
            chipKicker(kind.kicker, style: style)

            switch state {
            case .healthy:
                RecordingPulseDot(color: Color.sage, diameter: 7)
            case .noAudio:
                chipValue("No audio", style: style)
            case .silent:
                chipValue("Silent", style: style)
            }
        }
        .chipPill(style)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(kind.accessibilityLabel)
        .accessibilityValue(state.accessibilityValue)
    }

    private func chipKicker(_ text: String, style: ChipStyle) -> Text {
        Text(text)
            .font(.biscottiMono(9.5, weight: .medium))
            .tracking(1.4)
            .foregroundStyle(style.kickerColor)
    }

    private func chipValue(_ text: String, style: ChipStyle) -> Text {
        Text(text)
            .font(.biscottiMono(14, weight: .medium))
            .foregroundStyle(style.valueColor)
    }

    var warningDotView: some View {
        WarningDot(reduceMotion: reduceMotion)
    }
}

/// Pulsing 6pt warningOchre dot for warning/overtime time chips.
///
/// Owns its own `@State` for the opacity animation. Steady (no pulse)
/// when Reduce Motion is on. Uses explicit opacity animation because
/// `.symbolEffect(.pulse)` only works on SF Symbol `Image` views.
private struct WarningDot: View {
    let reduceMotion: Bool
    @State private var pulseActive = false

    var body: some View {
        Circle()
            .fill(Color.warningOchre)
            .frame(width: 6, height: 6)
            .opacity(pulseActive ? 0.25 : 1)
            .animation(
                reduceMotion
                    ? nil
                    : .easeInOut(duration: 0.8)
                    .repeatForever(autoreverses: true),
                value: pulseActive
            )
            .onAppear {
                guard !reduceMotion else { return }
                pulseActive = true
            }
    }
}

// MARK: - Track chips

/// The two recorded tracks, as named on their chips.
enum TrackKind {
    case mic
    case system

    var kicker: String {
        switch self {
        case .mic: "MIC"
        case .system: "MAC AUDIO"
        }
    }

    var symbol: String {
        switch self {
        case .mic: "mic"
        case .system: "speaker.wave.2"
        }
    }

    var slashedSymbol: String {
        switch self {
        case .mic: "mic.slash"
        case .system: "speaker.slash"
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .mic: "Microphone"
        case .system: "Mac audio"
        }
    }
}

extension TrackChipState {
    var chipStyle: RecordingView.ChipStyle {
        switch self {
        case .healthy: .neutral
        case .noAudio: .error
        case let .silent(serious): serious ? .error : .warning
        }
    }

    var accessibilityValue: String {
        switch self {
        case .healthy: "recording"
        case .noAudio: "no audio"
        case .silent: "silent"
        }
    }
}

/// The single chip shown instead of both track chips while a track is
/// being recovered: grey for an ordinary switch, red once it runs long.
private struct ReconnectingChip: View {
    let serious: Bool

    private static let text = "Reconnecting audio\u{2026}"

    var body: some View {
        let style: RecordingView.ChipStyle = serious ? .error : .neutral
        HStack(spacing: 6) {
            ProgressView()
                .controlSize(.mini)
                .tint(serious ? Color.signalRedText : nil)
            Text(Self.text)
                .font(.biscottiMono(12.5, weight: .medium))
                .foregroundStyle(style.valueColor)
        }
        .chipPill(style)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Reconnecting audio")
        .onAppear {
            // Polite live region: announce once when the chip appears; a
            // switch from grey to red keeps the same chip and stays quiet.
            AccessibilityNotification.Announcement("Reconnecting audio").post()
        }
    }
}

private extension View {
    /// The shared pill of the recording pane's chips.
    func chipPill(_ style: RecordingView.ChipStyle) -> some View {
        padding(.horizontal, 14)
            .frame(height: 34)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(style.fill)
            )
    }
}
