import AppKit
import ManualTestKit
import SwiftUI

/// The state of one scenario step: whether it runs, where it is, and its
/// last outcome. Progress arrives off the main actor from the scenario.
@MainActor
final class ScenarioRunModel: ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var stopPressed = false
    @Published private(set) var progress: ScenarioProgress?
    @Published private(set) var outcome: ScenarioOutcome?

    private var context: ScenarioContext?

    func run(_ scenario: @escaping @Sendable (ScenarioContext) async -> ScenarioOutcome) async -> ScenarioOutcome {
        isRunning = true
        stopPressed = false
        progress = nil
        outcome = nil
        // Holds the model until the run ends (`context` is cleared then).
        let context = ScenarioContext { progress in
            Task { @MainActor in self.show(progress) }
        }
        self.context = context
        let result = await scenario(context)
        outcome = result
        progress = nil
        isRunning = false
        self.context = nil
        return result
    }

    func stop() {
        stopPressed = true
        context?.requestStop()
    }

    /// A late update from a finished run is dropped.
    private func show(_ update: ScenarioProgress) {
        guard isRunning else { return }
        progress = update
    }
}

/// A `.scenario` step: title and setup text, Run and Stop, every cue (the
/// current one highlighted, commands with a Copy button), the live status,
/// and the outcome with a Copy button for pasting into a bug report.
struct ScenarioStepView: View {
    let id: String
    let label: String
    let cues: [ScenarioCue]
    let run: @Sendable (ScenarioContext) async -> ScenarioOutcome
    let onResult: (TestResult) -> Void

    @StateObject private var model = ScenarioRunModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            controls
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(cues.enumerated()), id: \.offset) { index, cue in
                    cueRow(cue, number: index + 1, current: model.progress?.cueIndex == index)
                }
            }
            if let progress = model.progress {
                Text(verbatim: progress.text)
                    .font(.body.monospaced())
                    .textSelection(.enabled)
            }
            if let outcome = model.outcome {
                outcomeView(outcome)
            }
        }
    }

    // MARK: - Parts

    @ViewBuilder
    private var header: some View {
        let lines = label.split(separator: "\n", maxSplits: 1)
        Text(verbatim: String(lines.first ?? ""))
            .font(.headline)
        if lines.count > 1 {
            Text(verbatim: String(lines[1]))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Button("Run") {
                Task { await start() }
            }
            .disabled(model.isRunning)

            if model.isRunning {
                Button("Stop") {
                    model.stop()
                }
                .disabled(model.stopPressed)
                ProgressView()
                    .controlSize(.small)
            }
        }
    }

    private func cueRow(_ cue: ScenarioCue, number: Int, current: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: cue.byHuman ? "person.fill" : "gearshape")
                .foregroundStyle(.secondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: "\(number). \(cue.text)")
                    .fontWeight(current ? .semibold : .regular)
                if let command = cue.command {
                    commandRow(command)
                }
            }
        }
        .padding(.vertical, 2)
        .padding(.horizontal, 6)
        .background(current ? Color.accentColor.opacity(0.15) : Color.clear, in: RoundedRectangle(cornerRadius: 4))
    }

    private func commandRow(_ command: String) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: command)
                .font(.body.monospaced())
                .textSelection(.enabled)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
            Button("Copy") {
                copy(command)
            }
        }
    }

    @ViewBuilder
    private func outcomeView(_ outcome: ScenarioOutcome) -> some View {
        if outcome.refused {
            // Nothing was recorded, and no result is saved.
            Label {
                Text(verbatim: outcome.detail)
            } icon: {
                Image(systemName: "exclamationmark.triangle")
            }
            .foregroundStyle(.orange)
            .textSelection(.enabled)
        } else {
            verdictView(outcome)
        }
    }

    private func verdictView(_ outcome: ScenarioOutcome) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: outcome.detail)
                .font(.caption.monospaced())
                .foregroundStyle(outcome.passed ? .green : .red)
                .textSelection(.enabled)
            let title = outcome.logExcerpt == nil ? "Copy details" : "Copy details and log lines"
            Button(title) {
                copy(outcome.copyText)
            }
        }
    }

    // MARK: - Actions

    private func start() async {
        let outcome = await model.run(run)
        // A refused run recorded nothing: an earlier result stands.
        guard !outcome.refused else { return }
        let status: TestStatus = outcome.passed ? .pass : .fail
        onResult(TestResult(stepID: id, status: status, note: outcome.detail, timestamp: .now))
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
