---
status: complete
---

# Phase 4: Manual Test App — status line, Force Reconnect, seven new steps

## Overview

Gives the human hardware tester what they need to validate the supervisor: a live one-line status (state and warnings) and a Force Reconnect button on the Audio Capture tab, seven new recordable `ac_*` steps appended to the existing script, the results file reset for every step whose behaviour the supervisor changes, and the docs a tester or agent reads to judge the runs (`components/app_and_manual_tests.md` §6).

The `ac_airpods_flap` step uses the amended functional spec §6.1 wording: a flap causes no more reconnects per engine than main (one per default-device change), not exactly one per settled change.

## Steps

1. **`Packages/BiscottiKit/Sources/ManualTestKit/Scripts/AudioCaptureScript.swift`**: keep the 17 steps unchanged and in order; append seven `.humanQuestion` steps: `ac_plain_baseline`, `ac_output_format_change`, `ac_output_format_check`, `ac_airpods_flap`, `ac_coreaudiod_restart_capture`, `ac_sleep_wake`, `ac_status_warnings` (content per `components/app_and_manual_tests.md` §6.3, log lines as the code writes them, e.g. `Check system: reconnect (device rate changed)`). Each prompt ends with the shared `Supervisor` log command, a `private static let supervisorLogCommand` in the extension:
   ```
   /usr/bin/log show --style compact --start '<recording start>' --predicate 'subsystem == "net.scosman.biscotti.audiocapture" AND category == "Supervisor"'
   ```
2. **`ManualTestApp/Sources/AudioCaptureStatusHeader.swift`** (new):
   - `@MainActor @Observable final class AudioCaptureLiveStatus` with `static let shared`, `private(set) var isRecording`, `state: PipelineState`, `warnings: CaptureWarnings`, `summary: String` (`Not recording`, or `Recording · <recording|reconnecting> · <warning names | no warnings>`), and `func follow(_ stream: AsyncStream<CaptureState>)`: cancels any previous follow task, then applies each `CaptureState` until the stream ends (the recorder stopped), then applies `.idle` unless cancelled.
   - `struct AudioCaptureStatusHeader: View`: the summary in a monospaced line, a **Force Reconnect** button (disabled unless recording) that calls `WiredScripts.forceReconnect(reason: "ManualTestApp button")`, and a `Divider`.
3. **`ManualTestApp/Sources/WiredScripts.swift`**: after `recorder.start(paths:)` succeeds in `ac_start_recording`, read `recorder.stateStream()` and hand it to `AudioCaptureLiveStatus.shared.follow(_:)` on the main actor. Add `static func forceReconnect(reason:) async` that forwards to the active recorder (no-op when none).
4. **`ManualTestApp/Sources/ScriptTabView.swift`**: `runner(for:)` gives the `audio_capture` script `ScriptRunnerView(script:store:) { AudioCaptureStatusHeader() }`.
5. **`Packages/BiscottiKit/Tests/ManualTestKitTests/ScriptShapeTests.swift`**: 24 steps; the canonical id set gains the seven ids; the existing 17 stay first and in order; the seven new steps are recordable.
6. **`ManualTestApp/Results/manual_test_results.json`**: add the seven new ids as `not-run`; reset every existing recordable `ac_*` step (all 14 run through `AudioRecorder` start/stop and the supervisor) and `au_record_started` to `not-run` (status and stepID only, as `markScriptNotRun` writes them). `md_*`, `tx_*`, `llm_*`, `mcp_*` and other `au_*` untouched.
7. **`specs/research/audio/hardware_debugging_workflow.md`**: new §8 "Supervisor decisions": the log command; how to read `Poke` / `Check` / `Reconnect … start|returned|recovered|failed` / `Status` / `Listener` lines; what a normal device switch, a flap, a same-device format change, a coreaudiod restart, a stall and a failing track look like; the known behaviour that a mic whose voice-processing recovery fails right after each rebuild gets back-to-back rebuilds without backoff; pass rules for the seven new steps. Intro links to it.
8. **`specs/research/audio/README.md`**: §6d "Device switching mid-recording": replace the listen-and-rebuild recommendation with a pointer to the supervisor design (`specs/projects/audio_route_supervisor/`) and §8 of the debugging workflow; add a one-line follow-on findings pointer.

## Tests

- `ScriptShapeTests.audioCaptureStepCount`: 24 steps.
- `ScriptShapeTests.audioCaptureStepIDs`: the canonical set includes the seven new ids.
- `ScriptShapeTests.audioCaptureExistingStepsUnchanged` (new): the first 17 ids are the original steps, in their original order (extend, don't overhaul).
- `ScriptShapeTests.audioCaptureSupervisorStepsRecordable` (new): the last seven ids are the new steps, in order, all recordable, and each prompt carries the `Supervisor` log predicate.
- Existing `allStepIDsUnique` covers the new ids against every other script.
- `make manual-tests-check` lists exactly the 22 reset/new ids as not run (verified by reading the JSON against the script ids).
