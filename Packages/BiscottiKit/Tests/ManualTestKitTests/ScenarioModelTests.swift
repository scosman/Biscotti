import Foundation
import ManualTestKit
import Synchronization
import Testing

@Suite("Scenario progress, context and outcome")
struct ScenarioModelTests {
    @Test("Progress shows the recording clock, the countdown and the note")
    func progressText() {
        let running = ScenarioProgress(cueIndex: 1, elapsed: 65.4, remaining: 7.2, note: "Output switched to AirPods")
        #expect(running.text == "Recording 1:05 · next step in 8 s\nOutput switched to AirPods")
        let waiting = ScenarioProgress(cueIndex: 0, elapsed: 3, note: "Waiting for the restart")
        #expect(waiting.text == "Recording 0:03\nWaiting for the restart")
        #expect(ScenarioProgress.note("Analysing…").text == "Analysing…")
        #expect(ScenarioProgress.clock(-3) == "0:00")
        #expect(ScenarioProgress.clock(600) == "10:00")
    }

    @Test("The context forwards progress and remembers Stop")
    func context() {
        let received = ProgressLog()
        let context = ScenarioContext { progress in
            received.entries.withLock { $0.append(progress) }
        }
        #expect(!context.isStopRequested)
        context.report(.note("Starting…"))
        context.requestStop()
        #expect(context.isStopRequested)
        let notes = received.entries.withLock { $0 }
        #expect(notes == [.note("Starting…")])
    }

    @Test("A refusal fails, is marked refused, and carries its reason")
    func refusal() {
        let refusal = ScenarioOutcome.refusal("Not run: another recording is running.")
        #expect(refusal.refused)
        #expect(!refusal.passed)
        #expect(refusal.detail == "Not run: another recording is running.")
        #expect(!ScenarioOutcome(passed: false, detail: "FAIL").refused)
    }

    @Test("Stop aborts an automatic scenario that had not finished; a human-assisted one is analysed")
    func stopOutcome() {
        let baseline = SupervisorScenario.baseline.plan
        #expect(!baseline.needsHuman)
        let aborted = baseline.outcomeWhenStopped(completedAllPhases: false)
        #expect(aborted?.refused == true)
        #expect(aborted?.detail == "Stopped early — not recorded")
        #expect(baseline.outcomeWhenStopped(completedAllPhases: true) == nil)

        let airPods = SupervisorScenario.airPods.plan
        #expect(airPods.needsHuman)
        #expect(airPods.outcomeWhenStopped(completedAllPhases: false) == nil)
    }

    @Test("Copy text is the detail, then the excerpt when there is one")
    func copyText() {
        #expect(ScenarioOutcome(passed: true, detail: "PASS").copyText == "PASS")
        #expect(ScenarioOutcome(passed: false, detail: "FAIL", logExcerpt: "lines").copyText == "FAIL\n\nlines")
    }

    @Test("A verdict passes only when it has checks and all pass, and lists them")
    func verdictOutcome() {
        let failing = ScenarioVerdict(checks: [.pass("A"), .fail("B")], notes: ["n"])
        let outcome = failing.outcome(evidence: nil)
        #expect(!outcome.passed)
        #expect(outcome.detail == "FAIL: 1 of 2 checks failed\n✓ A\n✗ B\nNotes:\n· n")
        #expect(outcome.logExcerpt == nil)
        #expect(!ScenarioVerdict(checks: []).passed)

        let evidence = ScenarioFixtures.evidence()
        let passing = ScenarioVerdict(checks: [.pass("A")]).outcome(evidence: evidence)
        #expect(passing.detail == "PASS\n✓ A")
        let excerpt = passing.logExcerpt ?? ""
        let hasTimeline = excerpt.hasPrefix("Status line over time:\n   +0.0s recording, no warnings")
        let hasLog = excerpt.contains("Audiocapture log:\n   -0.50s [Supervisor] Supervisor started")
        #expect(hasTimeline)
        #expect(hasLog)
    }

    @Test("Each scenario step carries its plan's cues and a placeholder run", arguments: SupervisorScenario.all)
    func placeholderStep(scenario: SupervisorScenario) async {
        guard case let .scenario(id, _, cues, run) = scenario.step else {
            Issue.record("\(scenario.id) is not a scenario step")
            return
        }
        #expect(id == scenario.id)
        #expect(cues == scenario.plan.cues)
        #expect(scenario.step.isRecordable)
        let outcome = await run(ScenarioContext { _ in })
        #expect(!outcome.passed)
    }
}

/// Collects the progress a context forwards.
private final class ProgressLog: Sendable {
    let entries = Mutex<[ScenarioProgress]>([])
}
