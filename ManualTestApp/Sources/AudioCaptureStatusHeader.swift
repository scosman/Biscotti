import AudioCapture
import Observation
import SwiftUI

/// The live route-supervisor status of the Audio Capture tab's recording,
/// fed from the recorder's `stateStream()` by `ac_start_recording` and by each
/// route-supervisor scenario.
@MainActor @Observable
final class AudioCaptureLiveStatus {
    static let shared = AudioCaptureLiveStatus()

    private(set) var isRecording = false
    private(set) var state: PipelineState = .recording
    private(set) var warnings: CaptureWarnings = []

    @ObservationIgnored private var followTask: Task<Void, Never>?

    /// One line: `Not recording`, or `Recording · <state> · <warnings>`.
    var summary: String {
        guard isRecording else { return "Not recording" }
        let stateText = switch state {
        case .recording: "recording"
        case .reconnecting: "reconnecting"
        }
        let names = Self.warningNames.filter { warnings.contains($0.warning) }.map(\.name)
        let warningsText = names.isEmpty ? "no warnings" : names.joined(separator: ", ")
        return "Recording · \(stateText) · \(warningsText)"
    }

    /// Follows a recording's state until its stream ends (the recorder
    /// stopped). Replaces any earlier recording's stream.
    func follow(_ stream: AsyncStream<CaptureState>) {
        followTask?.cancel()
        followTask = Task { [weak self] in
            for await captureState in stream {
                self?.apply(captureState)
            }
            // A cancelled follow was replaced by a newer recording's: leave
            // its state alone.
            guard !Task.isCancelled else { return }
            self?.apply(.idle)
        }
    }

    private func apply(_ captureState: CaptureState) {
        isRecording = captureState.isRecording
        state = captureState.state
        warnings = captureState.warnings
    }

    /// Display names, in the order the status line lists them.
    private static let warningNames: [(warning: CaptureWarnings, name: String)] = [
        (.noMicAudio, "noMicAudio"),
        (.noSystemAudio, "noSystemAudio"),
        (.silentMicAudio, "silentMicAudio"),
        (.silentSystemAudio, "silentSystemAudio")
    ]
}

/// The Audio Capture tab's header: the live status line and Force Reconnect.
struct AudioCaptureStatusHeader: View {
    private var status: AudioCaptureLiveStatus {
        .shared
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Text(status.summary)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                Spacer()
                Button("Force Reconnect") {
                    Task {
                        await WiredScripts.forceReconnect(reason: "ManualTestApp button")
                    }
                }
                .disabled(!status.isRecording)
            }
            Divider()
        }
    }
}
