/// The Meeting Detection hardware playbook.
///
/// The tab runs a live `MeetingDetector` only (no recording, no AppCore,
/// no auto-stop) and writes every detector diagnostic to a per-session
/// log file under `ManualTestApp/Results/logs/`. The human performs each
/// real-world audio blip while that step is marked active; Claude reads
/// the log and decides pass/fail (rules in
/// `specs/research/audio/hardware_debugging_workflow.md` §7). The human
/// records that verdict, pasting Claude's failure details into the note.
public extension TestScript {
    static let meetingDetection = TestScript(
        id: "meeting_detection",
        title: "Meeting Detection",
        steps: [
            .instruction(
                id: "md_setup",
                text: "Press Start Detector above (this opens a new session log "
                    + "file). With the Setup step marked active, join a Google "
                    + "Meet meeting in Chrome with your mic on and wait until an "
                    + "“EVENT started” line appears in the timeline. Before each "
                    + "step below, select it in the Current step picker so every "
                    + "log line is attributed to it, then wait ~15 s after the "
                    + "action before moving on. When done, press Stop Detector "
                    + "and give Claude the log file path."
            ),
            .humanQuestion(
                id: "md_meet_account_switch",
                prompt: "Switch the Google account in Meet: open the account "
                    + "selector, choose another user (the tab reloads), and rejoin "
                    + "the meeting with the mic on. Claude analyses the log: PASS "
                    + "if the dropout was absorbed (no “EVENT allMicUsersStopped” "
                    + "in this step), or if it fired, an “EVENT micUsersResumed” "
                    + "followed; Claude reports the gap length. Record Claude’s "
                    + "verdict; on fail paste Claude’s details in the note."
            ),
            .humanQuestion(
                id: "md_meet_mic_switch",
                prompt: "Switch the microphone from Meet’s settings (Settings → "
                    + "Audio → Microphone) to a different input, keep talking for "
                    + "a few seconds. Claude analyses the log with the same rule "
                    + "(absorbed, or allMicUsersStopped followed by micUsersResumed) "
                    + "and reports the gap. Record Claude’s verdict; on fail paste "
                    + "Claude’s details in the note."
            ),
            .humanQuestion(
                id: "md_dac_route_change",
                prompt: "Plug in a USB DAC (or another audio device) to trigger an "
                    + "OS audio-route change while in the meeting; keep talking. "
                    + "Claude analyses the log with the same rule (absorbed, or "
                    + "allMicUsersStopped followed by micUsersResumed) and reports "
                    + "the gap. Record Claude’s verdict; on fail paste Claude’s "
                    + "details in the note."
            ),
            .humanQuestion(
                id: "md_coreaudiod_restart",
                prompt: "Restart Core Audio while in the meeting: in Terminal run "
                    + "“sudo killall coreaudiod” (audio cuts out for a few "
                    + "seconds). Wait 30 s: the detector registers for Core Audio "
                    + "notifications again about 15 s after the restart. Check that "
                    + "Meet’s mic level moves when you speak; if it doesn’t, or Meet "
                    + "shows a mic error, turn the mic off and on in Meet. Then leave "
                    + "the meeting, wait 30 s, and rejoin with the mic on. Claude "
                    + "analyses this log and the unified log: PASS if leaving shows "
                    + "“mic users dropped” and rejoining shows “mic users appeared”, "
                    + "and the unified log shows the restart and the registration "
                    + "working again. FAIL if leaving or rejoining adds no lines "
                    + "(detection stopped). Inconclusive if Meet had no mic before "
                    + "you left. Record Claude’s verdict; on fail paste Claude’s "
                    + "details in the note."
            )
        ]
    )

    /// The playbook's steps as short-titled phases for the tab's
    /// "Current step" picker. IDs match `meetingDetection`'s steps, in order;
    /// the active phase is written as a marker into the session log.
    static let meetingDetectionPhases: [PlaybookPhase] = [
        PlaybookPhase(id: "md_setup", title: "Setup"),
        PlaybookPhase(id: "md_meet_account_switch", title: "Account switch"),
        PlaybookPhase(id: "md_meet_mic_switch", title: "Mic switch"),
        PlaybookPhase(id: "md_dac_route_change", title: "DAC plug-in"),
        PlaybookPhase(id: "md_coreaudiod_restart", title: "coreaudiod restart")
    ]
}

/// A playbook step as shown in a step picker: the step's ID plus a short title.
public struct PlaybookPhase: Sendable, Identifiable, Equatable, Hashable {
    public let id: String
    public let title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}
