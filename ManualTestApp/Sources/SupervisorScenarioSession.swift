import AppKit
import AudioCapture
import CoreAudio
import Foundation
import ManualTestKit

/// Runs one route-supervisor scenario end to end: plays the test tone,
/// records, walks the plan's phases (reporting the current cue), stops on
/// time or on Stop, puts back whatever it changed, then reads the tracks,
/// the log and the status history and returns the verdict.
///
/// Used from one task only (the step's run), so it is not shared.
final class SupervisorScenarioSession {
    private let scenario: SupervisorScenario
    private let context: ScenarioContext
    private let paths: CapturePaths
    private let tone = TestTonePlayer()
    private let clock = ContinuousClock()
    private let restore = ScenarioDeviceRestore.shared

    private var recorder: AudioRecorder?
    /// When `start()` was called, and when it returned (the recording's t = 0).
    private var requested = Date()
    private var start = Date()
    /// Both clocks at t = 0: the suspending one stops while the Mac sleeps.
    private var startContinuous = ContinuousClock().now
    private var startSuspending = SuspendingClock().now
    private var marks = ScenarioMarks()
    /// The current phase's extra line (what the app did, or what to do by hand).
    private var phaseNote: String?
    /// When the log was last polled for the coreaudiod restart.
    private var lastLogPoll: (instant: ContinuousClock.Instant, date: Date)?
    /// The output whose rate the scenario changes, and the two rates it uses.
    private var rateTarget: (device: AudioObjectID, original: Double, other: Double)?

    init(scenario: SupervisorScenario, context: ScenarioContext, directory: URL) {
        self.scenario = scenario
        self.context = context
        let folder = directory.appendingPathComponent(scenario.id, isDirectory: true)
        paths = CapturePaths(
            micAAC: folder.appendingPathComponent("mic.aac"),
            systemAAC: folder.appendingPathComponent("system.aac")
        )
    }

    func run() async -> ScenarioOutcome {
        context.report(.note("Starting…"))
        await MainActor.run { ScenarioDeviceRestore.installTerminationHook() }
        if let refusal = preflight() { return refusal }
        let recorder = AudioRecorder.live()
        guard WiredScripts.claimActiveRecorder(recorder) else {
            return .refusal("Not run: another recording is running. Stop it (Stop Recording above, or the other scenario's Stop) and run again.")
        }
        do {
            try prepareFolder()
            if scenario.id == SupervisorScenario.micMute.id {
                // `silentMicAudio` needs exact digital zeros from the mic. The
                // voice-processing echo canceller takes the speaker output as
                // its reference, so with the tone playing a muted mic may not
                // come out exactly zero.
                await tone.setSilenced(true)
            }
            try await tone.start()
        } catch {
            WiredScripts.releaseActiveRecorder(recorder)
            await tone.stop()
            return .refusal("Not run: could not start (\(error.localizedDescription)).")
        }
        if let rateTarget {
            let device = rateTarget.device
            let before = rateTarget.original
            restore.update { $0.rate = (device, before) }
        }
        requested = Date()
        do {
            try await recorder.start(paths: paths)
        } catch {
            WiredScripts.releaseActiveRecorder(recorder)
            await restore.putBackConfirmingRate()
            await tone.stop()
            return ScenarioOutcome(passed: false, detail: "FAIL: recording did not start: \(error.localizedDescription)")
        }
        self.recorder = recorder
        start = Date()
        startContinuous = clock.now
        startSuspending = SuspendingClock().now
        readRateAfterStart()
        let collector = StatusTimelineCollector(start: start)
        let following = await collector.follow(recorder.stateStream())
        let headerStates = await recorder.stateStream()
        await MainActor.run { AudioCaptureLiveStatus.shared.follow(headerStates) }

        let completed = await runPhases()
        let aborted = context.isStopRequested ? scenario.plan.outcomeWhenStopped(completedAllPhases: completed) : nil
        if context.isStopRequested {
            marks.notes.append("Stopped with Stop at \(ScenarioProgress.clock(elapsed))")
        }
        if aborted == nil {
            await letReconnectFinish(collector)
        }
        await recorder.stop()
        WiredScripts.releaseActiveRecorder(recorder)
        // After stop, which runs the mic engine's own output-rate restore;
        // the rate is then confirmed, as that restore applies asynchronously.
        await restore.putBackConfirmingRate()
        await tone.stop()
        await following.value
        if let aborted { return aborted }

        context.report(.note("Analysing…"))
        // Give the log store a moment to hold the last lines.
        try? await Task.sleep(for: .seconds(1.5))
        let outcome = analyse(timeline: collector.current)
        // After the verdict, for listening only: players mis-time the raw AAC.
        let copies = ListeningCopies.write(for: paths)
        if scenario.id == SupervisorScenario.airPods.id {
            let mic = [paths.micAAC] + copies.filter { $0 == ListeningCopies.copyURL(for: paths.micAAC) }
            await MainActor.run { NSWorkspace.shared.activateFileViewerSelecting(mic) }
        }
        return outcome
    }

    // MARK: - Setup

    /// Refuses, before recording, a run that cannot work on this Mac.
    private func preflight() -> ScenarioOutcome? {
        guard scenario.id == SupervisorScenario.outputRate.id else { return nil }
        guard let device = ScenarioAudioDevices.defaultOutput(),
              let rate = ScenarioAudioDevices.nominalRate(of: device)
        else {
            return .refusal("Not run: the default output or its rate could not be read.")
        }
        let name = ScenarioAudioDevices.name(of: device)
        for needed in [44100.0, 48000.0] where !ScenarioAudioDevices.supports(needed, on: device) {
            return .refusal(
                "Not run: \(name) does not support \(Int(needed)) Hz. Switch the sound output to the built-in speakers and run again."
            )
        }
        rateTarget = (device, rate, rate == 44100 ? 48000 : 44100)
        return nil
    }

    /// The mic engine can move the output to the mic's rate when it starts,
    /// so the scenario changes from the rate the output has once recording
    /// runs. The rate from before the run is what is put back at the end.
    private func readRateAfterStart() {
        guard let target = rateTarget, let now = ScenarioAudioDevices.nominalRate(of: target.device) else { return }
        rateTarget = (target.device, now, now == 44100 ? 48000 : 44100)
        if now != target.original {
            marks.notes.append("The output rate moved from \(Int(target.original)) to \(Int(now)) Hz when recording started")
        }
    }

    private func prepareFolder() throws {
        let folder = paths.micAAC.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for url in [paths.micAAC, paths.systemAAC] where FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Phases

    private var elapsed: TimeInterval {
        Date().timeIntervalSince(start)
    }

    /// Runs the phases; true when they all ran out (no Stop before the end).
    private func runPhases() async -> Bool {
        for phase in scenario.plan.phases {
            guard !context.isStopRequested else { return false }
            phaseNote = nil
            if let action = phase.action {
                phaseNote = await perform(action)
            }
            let phaseStart = clock.now
            while !context.isStopRequested {
                // The event first: a wake after a sleep longer than the
                // phase must still be seen.
                if let event = phase.endsOn, happened(event) {
                    // An engine can report running yet be silent after a
                    // wake or a restart: start the tone afresh.
                    await tone.restart()
                    break
                }
                let inPhase = Self.seconds(clock.now - phaseStart)
                if inPhase >= phase.seconds { break }
                report(phase, remaining: phase.seconds - inPhase)
                try? await Task.sleep(for: .milliseconds(250))
            }
            if context.isStopRequested { return false }
        }
        return true
    }

    private func report(_ phase: ScenarioPlan.Phase, remaining: TimeInterval) {
        var progress = ScenarioProgress(cueIndex: phase.cue, elapsed: elapsed, remaining: remaining, note: phaseNote)
        let left = Int(remaining)
        switch phase.endsOn {
        case .coreaudiodRestart:
            progress.remaining = nil
            progress.note = "Waiting for the restart (gives up in \(left) s)"
        case .wake:
            progress.remaining = nil
            progress.note = "Waiting for the Mac to sleep and wake (gives up in \(left) s)"
        case .stopPressed:
            progress.remaining = nil
            progress.note = "Press Stop when you are done (stops by itself in \(left) s)"
        case nil:
            break
        }
        context.report(progress)
    }

    /// Whether `event` has happened. A sleep counts from recording start, so
    /// closing the lid early is still seen.
    private func happened(_ event: ScenarioPlan.Event) -> Bool {
        switch event {
        case .wake:
            let awake = Self.seconds(SuspendingClock().now - startSuspending)
            let slept = Self.seconds(clock.now - startContinuous) - awake
            guard slept >= 5 else { return false }
            marks.sleptSeconds = slept
            marks.awakeSecondsAtWake = awake
            return true
        case .coreaudiodRestart:
            // Every 2 s, only the lines since the last poll (the reader
            // starts a second early, so a line at the boundary is not missed).
            if let lastLogPoll, clock.now - lastLogPoll.instant < .seconds(2) { return false }
            let from = lastLogPoll?.date ?? requested
            lastLogPoll = (clock.now, Date())
            let lines = (try? ScenarioEvidenceReader.logLines(from: from, timedFrom: start)) ?? []
            return !SupervisorLog(lines: lines).pokeTimes("coreaudiod restarted").isEmpty
        case .stopPressed:
            // Stop ends every phase; this one only waits for it.
            return false
        }
    }

    /// Does `action`; returns the line to show under the cue, if any.
    private func perform(_ action: ScenarioPlan.Action) async -> String? {
        let now = elapsed
        do {
            switch action {
            case .forceReconnect:
                await recorder?.forceReconnect(reason: "ManualTestApp scenario")
                marks.reconnectAt = now
            case .silenceTone:
                await tone.setSilenced(true)
                marks.toneOffAt = now
            case .resumeTone:
                await tone.setSilenced(false)
                marks.toneOnAt = now
            case .changeOutputRate, .restoreOutputRate:
                return try await changeRate(back: action == .restoreOutputRate, time: now)
            case .switchOutputAway, .switchOutputBack:
                return try switchOutput(back: action == .switchOutputBack)
            case .muteMic, .unmuteMic:
                return try setMicMuted(action == .muteMic)
            }
        } catch {
            marks.notes.append(error.localizedDescription)
            return error.localizedDescription
        }
        return nil
    }

    /// Sets the planned rate, recording the rate the device really had: a
    /// mic rebuild can move the output rate in between.
    private func changeRate(back: Bool, time: TimeInterval) async throws -> String? {
        guard let target = rateTarget else { return nil }
        let rate = back ? target.original : target.other
        let from = ScenarioAudioDevices.nominalRate(of: target.device) ?? (back ? target.other : target.original)
        marks.rateChanges.append(.init(time: time, from: from, target: rate))
        guard from != rate else {
            let note = "The output was already at \(Int(rate)) Hz: no change"
            marks.notes.append(note)
            return note
        }
        try await ScenarioAudioDevices.setNominalRate(rate, on: target.device)
        return "Output rate set to \(Int(rate)) Hz"
    }

    private func switchOutput(back: Bool) throws -> String {
        if back {
            guard let original = restore.current.output else { return "Switch the sound output back now" }
            try ScenarioAudioDevices.setDefaultOutput(original)
            restore.update { $0.output = nil }
            return "Output switched back to \(ScenarioAudioDevices.name(of: original))"
        }
        guard let current = ScenarioAudioDevices.defaultOutput(),
              let other = ScenarioAudioDevices.otherOutput(than: current)
        else {
            return "No other output found: connect headphones or AirPods and switch the sound output to them now (Control Center → Sound)"
        }
        restore.update { $0.output = current }
        try ScenarioAudioDevices.setDefaultOutput(other)
        let note = "Output switched to \(ScenarioAudioDevices.name(of: other))"
        marks.notes.append(note)
        return note
    }

    private func setMicMuted(_ muted: Bool) throws -> String {
        if !muted {
            // The saved setting is put back at the end; unmute now so the
            // warning can clear.
            guard let input = restore.current.mute?.device else { return "Unmute the mic now" }
            try ScenarioAudioDevices.setMuted(false, input)
            return "The app unmuted the input"
        }
        guard let input = ScenarioAudioDevices.defaultInput(),
              ScenarioAudioDevices.canMute(input),
              let wasMuted = ScenarioAudioDevices.isMuted(input)
        else {
            return "This input cannot be muted by the app: mute the mic yourself now, or by setting input volume to zero in settings"
        }
        restore.update { $0.mute = (input, wasMuted) }
        try ScenarioAudioDevices.setMuted(true, input)
        let note = "The app muted \(ScenarioAudioDevices.name(of: input))"
        marks.notes.append(note)
        return note
    }

    // MARK: - Ending

    /// After Stop or the last phase, a reconnect in progress gets up to 8 s
    /// to finish, so a Stop pressed mid-switch does not fail the run.
    private func letReconnectFinish(_ collector: StatusTimelineCollector) async {
        let deadline = clock.now + .seconds(8)
        while collector.current.last?.reconnecting == true, clock.now < deadline {
            context.report(.note("Letting the reconnect finish…"))
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    private func analyse(timeline: StatusTimeline) -> ScenarioOutcome {
        let lines: [LogLine]
        do {
            lines = try ScenarioEvidenceReader.logLines(from: requested, timedFrom: start)
        } catch {
            lines = []
            marks.notes.append("The log could not be read: \(error.localizedDescription)")
        }
        let evidence = ScenarioEvidence(
            mic: ScenarioEvidenceReader.track(at: paths.micAAC),
            system: ScenarioEvidenceReader.track(at: paths.systemAAC),
            log: SupervisorLog(lines: lines),
            timeline: timeline
        )
        let folder = paths.micAAC.deletingLastPathComponent().path as NSString
        marks.notes.append("Recording: \(folder.abbreviatingWithTildeInPath)")
        return SupervisorScenarioVerdicts.verdict(for: scenario.id, evidence: evidence, marks: marks)
            .outcome(evidence: evidence)
    }

    private static func seconds(_ duration: Duration) -> TimeInterval {
        let (whole, fraction) = duration.components
        return Double(whole) + Double(fraction) / 1e18
    }
}
