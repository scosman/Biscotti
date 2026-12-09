import AppKit
import ManualTestKit
import SwiftUI

/// The Meeting Detection tab: the standard step list under a live panel
/// that runs the detector, tracks the active playbook step, and shows the
/// timeline plus the session log file the human hands to Claude.
struct MeetingDetectionPlaybookView: View {
    let script: TestScript
    let store: ResultsStore

    @State private var session: MeetingDetectionSession

    init(script: TestScript, store: ResultsStore) {
        self.script = script
        self.store = store
        _session = State(initialValue: MeetingDetectionSession(logsDirectory: store.logsDirectory))
    }

    var body: some View {
        ScriptRunnerView(script: script, store: store) {
            MeetingDetectionPanel(session: session)
            Divider()
        }
    }
}

private struct MeetingDetectionPanel: View {
    let session: MeetingDetectionSession

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            controls
            stepPicker
            logFileRow
            if let error = session.errorMessage {
                Text(error)
                    .foregroundStyle(.red)
                    .font(.caption)
            }
            MeetingDetectionTimeline(entries: session.entries)
        }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Button("Start Detector") { session.start() }
                .disabled(session.isRunning)
            Button("Stop Detector") { session.stop() }
                .disabled(!session.isRunning)
            Label(
                session.isRunning ? "Detector running" : "Detector stopped",
                systemImage: session.isRunning ? "waveform" : "pause.circle"
            )
            .foregroundStyle(session.isRunning ? Color.green : Color.secondary)
        }
    }

    private var stepPicker: some View {
        Picker("Current step", selection: Binding(
            get: { session.activeStepID ?? TestScript.meetingDetectionPhases.first?.id ?? "" },
            set: { session.beginStep($0) }
        )) {
            ForEach(TestScript.meetingDetectionPhases) { phase in
                Text(phase.title).tag(phase.id)
            }
        }
        .pickerStyle(.segmented)
        .frame(maxWidth: 560)
    }

    @ViewBuilder
    private var logFileRow: some View {
        if let url = session.logFileURL {
            HStack(spacing: 8) {
                Text(url.path)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button("Reveal in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
                Button("Copy Path") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url.path, forType: .string)
                }
            }
        } else {
            Text("Start the detector to open a session log in \(session.logsDirectoryPath).")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// Live, auto-scrolling list of the session's log lines.
private struct MeetingDetectionTimeline: View {
    let entries: [MeetingDetectionSession.Entry]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(entries) { entry in
                        row(entry).id(entry.id)
                    }
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 240)
            .background(Color(nsColor: .textBackgroundColor))
            .border(Color.secondary.opacity(0.3))
            .onChange(of: entries.count) {
                if let last = entries.last {
                    proxy.scrollTo(last.id, anchor: .bottom)
                }
            }
        }
    }

    private func row(_ entry: MeetingDetectionSession.Entry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(entry.date, format: .dateTime.hour().minute().second().secondFraction(.fractional(3)))
                .foregroundStyle(.secondary)
            Text(entry.stepID ?? "-")
                .foregroundStyle(.secondary)
                .frame(width: 170, alignment: .leading)
            Text(entry.text)
                .foregroundStyle(entry.isEvent ? Color.accentColor : Color.primary)
                .fontWeight(entry.isEvent ? .semibold : .regular)
                .textSelection(.enabled)
        }
        .font(.caption.monospaced())
    }
}
