/// The Audio Capture manual test script.
///
/// Steps derived from `experiments/AudioLab/VALIDATION.md`. The action/autoCheck
/// closures are placeholder no-ops here — the app target replaces them with real
/// AudioCapture calls when it builds the runner.
public extension TestScript {
    /// Audio Capture test script — covers permissions, dual-stream recording,
    /// file validation, playback quality, route-change resilience, meeting
    /// open/close mid-capture, mega experiment, crash safety, and the route
    /// supervisor (baseline, format change, flaps, coreaudiod restart,
    /// sleep/wake, status warnings).
    static let audioCapture = TestScript(
        id: "audio_capture",
        title: "Audio Capture",
        steps: [
            .action(
                id: "ac_request_permissions",
                label: "Request audio permissions (mic + system)",
                run: { _ in /* wired by the app target */ }
            ),
            .humanQuestion(
                id: "ac_two_dialogs",
                prompt: "Did you see TWO permission dialogs (microphone and system audio)?"
            ),
            .instruction(
                id: "ac_timed_capture",
                text: "Press 'Run' on Start Recording, speak into the mic and play system audio "
                    + "(e.g. start a Google Meet instant meeting at meet.google.com → New meeting "
                    + "→ Start an instant meeting) for 15+ seconds, then press 'Run' on Stop Recording."
            ),
            .action(
                id: "ac_start_recording",
                label: "Start Recording (stop manually when done)",
                run: { _ in /* wired by the app target */ }
            ),
            .action(
                id: "ac_stop_recording",
                label: "Stop Recording",
                run: { _ in /* wired by the app target */ }
            ),
            .autoCheck(
                id: "ac_files_exist",
                label: "Two .aac files exist with sane sizes",
                check: { CheckOutcome(passed: false, detail: "Not wired — run from the test app") }
            ),
            .humanQuestion(
                id: "ac_playback_mic",
                prompt: "Play the mic recording — is your voice audible and clear?"
            ),
            .humanQuestion(
                id: "ac_playback_system",
                prompt: "Play the system recording — is the system audio audible and clear?"
            ),
            .humanQuestion(
                id: "ac_route_change",
                prompt: "Mid-recording, connect AirPods, speak, then disconnect and keep speaking. "
                    + "In playback you should hear the mic source change (built-in → AirPods → built-in); "
                    + "capture survives the transitions without crash or silence."
            ),
            .humanQuestion(
                id: "ac_device_sample_rate",
                prompt: "Mid-recording: (1) connect AirPods/Bluetooth headphones (triggers a sample-rate "
                    + "change); (2) switch output to a 44.1 kHz device (e.g. some USB DACs); (3) switch "
                    + "output back. On stop, verify the system audio file plays back correctly and "
                    + "continues through every transition (a short silence at each switch is fine). "
                    + "System audio that ends early while the mic continues is a failure."
            ),
            .humanQuestion(
                id: "ac_meet_close_midcapture",
                prompt: "Start capture with a Google Meet instant meeting already running; speak; "
                    + "after a few seconds close Meet and keep speaking. Verify (mic playback) your "
                    + "voice was captured both before and after Meet closed."
            ),
            .humanQuestion(
                id: "ac_meet_open_midcapture",
                prompt: "Start capture with no meeting running; speak; after a few seconds start "
                    + "a Google Meet instant meeting and keep speaking. Verify your voice was captured "
                    + "both before and after Meet started."
            ),
            .instruction(
                id: "ac_mega_setup",
                text: "Run the mega experiment sequence: (1) start capture; (2) start a Google Meet "
                    + "instant meeting; (3) open Music and play a track, saying \"starting music now\" "
                    + "exactly as it begins; (4) insert AirPods; (5) remove AirPods; (6) stop the Meet; "
                    + "(7) stop capture."
            ),
            .humanQuestion(
                id: "ac_mega_voice",
                prompt: "In the mic playback, is your voice clear and continuous across all mode "
                    + "changes (built-in → AirPods → built-in, Meet on/off)?"
            ),
            .humanQuestion(
                id: "ac_mega_timing",
                prompt: "In the system playback, does the music begin exactly when you said "
                    + "\"starting music now\" — i.e. system audio is time-aligned to the mic "
                    + "with no offset? Helpful to convert audio to better file formats for this "
                    + "test: ffmpeg -i mic.aac mic.mp4 && ffmpeg -i system.aac system.mp4"
            ),
            .instruction(
                id: "ac_crash_safety_setup",
                text: "Start a new recording, then force-kill the ManualTestApp process: "
                    + "in Activity Monitor, select ManualTestApp and Force Quit; or run "
                    + "`kill -9 $(pgrep -x ManualTestApp)`."
            ),
            .humanQuestion(
                id: "ac_crash_safety_check",
                prompt: "Relaunch and check: does the partial .aac from the killed session still decode and play?"
            ),
            // Route supervisor steps (audio_route_supervisor). Use Start / Stop
            // Recording above; the status line at the top of this tab shows the
            // supervisor's state and warnings live. How to read the log:
            // specs/research/audio/hardware_debugging_workflow.md §8.
            .humanQuestion(
                id: "ac_plain_baseline",
                prompt: "Record for 5 minutes with no device changes (speak now and then; play some audio). "
                    + "Pass if the Supervisor log has no `Reconnect` lines, the audiocapture log (the same command "
                    + "without the category clause) has no `gap fill` lines, "
                    + "`python3 Tools/aac_track_report.py ~/Documents/ManualTestApp/Captures` shows mic − system "
                    + "within ±0.1 s, and the status line never shows a warning other than silentSystemAudio while "
                    + "nothing plays. "
                    + supervisorLogCommand
            ),
            .humanQuestion(
                id: "ac_output_format_change",
                prompt: "Use the built-in or a wired output and play music. Start Recording. In Audio MIDI Setup, "
                    + "change that output's format from 48 kHz to 44.1 kHz, wait 8 s, change it back to 48 kHz, "
                    + "wait 8 s, then Stop Recording. Play the system recording: does the music play at the right "
                    + "speed and pitch throughout? (A short gap at each switch is fine.) "
                    + supervisorLogCommand
            ),
            .humanQuestion(
                id: "ac_output_format_check",
                prompt: "For the previous recording: `python3 Tools/aac_track_report.py "
                    + "~/Documents/ManualTestApp/Captures` shows mic − system within ±0.1 s, and the log has `Check system: reconnect (device rate changed)` or "
                    + "`Check system: reconnect (tap format changed)` for each of the two switches, each followed by "
                    + "`Reconnect system recovered`. "
                    + supervisorLogCommand
            ),
            .humanQuestion(
                id: "ac_airpods_flap",
                prompt: "With a video playing, Start Recording, then put AirPods in and take them out 3 times "
                    + "(about 10 s apart), then Stop Recording. Pass if no track reconnects for a device change more "
                    + "often than main (main reconnects once per default-device change): count each track's "
                    + "`Reconnect <track> start` lines with `reason=structural poke`, `reason=structural poke while "
                    + "waiting for audio` or `reason=default device switched`; the mic's count is no more than the "
                    + "`Poke: default input changed` lines, the system's no more than the `Poke: default output "
                    + "changed` lines. Reconnects for `device rate changed`, `tap format changed`, `stalled`, `no hardware built` or "
                    + "`retry` do not count; note them separately, with any `Mic output rate request` line "
                    + "(category LiveMicCapture). Mic gaps (`Mic gap fill` in the audiocapture log) no worse than "
                    + "#129's (about 2.5 s on connect, 1.2 s on disconnect); the status line shows reconnecting at "
                    + "each change, then clears. "
                    + supervisorLogCommand
            ),
            .humanQuestion(
                id: "ac_coreaudiod_restart_capture",
                prompt: "Start Recording with audio playing, speak, run `sudo killall coreaudiod`, keep speaking for "
                    + "10 s, switch the default output once (e.g. to AirPods), then Stop Recording. Pass if both "
                    + "tracks have audio after the restart, and the log shows `Poke: coreaudiod restarted`, then "
                    + "`Reconnect system recovered` and `Reconnect mic recovered`, no `Listener failed` line left "
                    + "without a later `Listener recovered`, and a `Poke: default output changed` for the output "
                    + "switch (the listeners are registered again). "
                    + supervisorLogCommand
            ),
            .humanQuestion(
                id: "ac_sleep_wake",
                prompt: "Start Recording with audio playing, speak, close the lid for 30 s, reopen and unlock, keep "
                    + "speaking for 10 s, then Stop Recording. Pass if both tracks have audio after wake (recovered "
                    + "by the check or by the watchdog: a `Reconnect` line, or none if capture simply resumed) and "
                    + "`python3 Tools/aac_track_report.py ~/Documents/ManualTestApp/Captures` shows mic − system "
                    + "within ±0.1 s (both tracks are shorter than wall time by the sleep; that is expected). "
                    + supervisorLogCommand
            ),
            .humanQuestion(
                id: "ac_status_warnings",
                prompt: "Watch the status line at the top of this tab while recording: "
                    + "(a) mute the input (a mic's hardware mute switch, or the input device's Mute checkbox in "
                    + "Audio MIDI Setup) → silentMicAudio within about 5 s, cleared on unmute; "
                    + "(b) with a USB mic as the only external input and the default, unplug it → reconnecting, "
                    + "then recording on the built-in mic; "
                    + "(c) stop all playback → silentSystemAudio after about 10 s, cleared when audio plays; "
                    + "(d) press Force Reconnect → one `Reconnect mic start` and one `Reconnect system start` "
                    + "(`reason=structural poke`), and the status returns to recording with no warnings (other than "
                    + "silentSystemAudio while nothing plays). "
                    + supervisorLogCommand
            )
        ]
    )

    /// The unified-log command for the route supervisor's decisions, appended
    /// to the supervisor steps' prompts.
    private static let supervisorLogCommand = "Supervisor log: /usr/bin/log show --style compact "
        + "--start '<recording start>' --predicate "
        + "'subsystem == \"net.scosman.biscotti.audiocapture\" AND category == \"Supervisor\"'"
}
