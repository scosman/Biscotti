---
status: complete
---

# Phase 3: Test carry-over and the remaining risk tests

## Overview

Phase 2 already moved the tests that used the deleted device-change seam onto the supervisor seams (`TestRecorderFactory`, `RouteChangeTests`, the dropped `finish()` calls), because deleting the seam broke the test target. This phase checks that work against `main` (`f93e255f`), records where every old test lives now (`test_carryover.md`), and adds the `functional_spec.md` §12.1 risk tests that are still missing. Most of those need the real engines under the supervisor, writing real AAC files: an `AudioRecorder` with the real mic engine on a fake graph and the real system engine on a fake tap, under a supervisor on a manual clock.

Two fixes carried from the phase 2 review land here too: the misleading retry log for a hardware release while waiting for audio, and `components/engines.md` §3.1 and §3.3, which differ from the code.

## Steps

1. **`RouteSupervisor.fail`**: add `retryingNow: Bool = false`. When set, `nextAttemptNanos = now` and the `.error` log ends `; retrying now` instead of `; next in <s>s`. `continueRecovery`'s released-hardware branch passes `retryingNow: true` (its rebuild runs on the next line).
2. **`components/engines.md`**: §3.1 says the mic records the input ID read before the graph starts and re-reads its nominal rate after `engine.start()` (falling back to the earlier read). §3.3 says the no-engine shortcut is keyed on `buildInfo == nil`, and that both modes' voice-processing wait also ends when the engine's own recovery releases the hardware mid-wait, after which the reconnect builds at once.
3. **Old-seam tests**: compare every test in `AudioRecorderTests`, `StartAlignmentTests`, `PermissionInferenceTests`, `ProbeSystemAudioTests`, `RouteChangeTests` and the fakes with `f93e255f`. Where an old test ended its route listener with `finish()` and never stopped the recorder, it now calls `await ctx.recorder.stop()`, which ends the supervisor and its listeners the same way (`stateStreamEmitsUpdates`, and `StartAlignmentTests`' `bothStreamsShareStartTimestamp`, `micStartsFirst`, `micAnchorForwardedToSystem`, `systemStartGatedOnMicFirstBuffer`).
4. **`FakeMicGraph`** moves from `LiveMicEngineFailureTests.swift` to `Fakes/FakeMicGraph.swift` and gains `setInput(_:)` (the input the next build records), `hasTap`, and `deliver(_ buffer: AVAudioPCMBuffer, hostNanos: UInt64)`.
5. **`Fakes/SupervisedRecorderRig.swift`** (new): an `AudioRecorder` over `LiveMicCaptureEngine(buildGraph: FakeMicGraph, voiceProcessingSettleTimeout:)` and `LiveSystemCaptureEngine(tapHardware: FakeTapHardware)`, with `ManualSupervisorClock`, `FakeSnapshotReader` and `FakeEventSource`.
   - `start()`: starts the recorder in a task, delivers the mic's first buffer 100 ms before the clock's now (the anchor), and waits for `start` to return.
   - `advance(_:)`: in 100 ms steps, delivers one buffer per live track (mic 48 kHz through the real 48 → 24 kHz converter; system at the fake tap's rate through the ring), waits for each writer's health probe to record it, then moves the clock and settles the supervisor. Every buffer's host time is on the supervisor clock.
   - `cut(_ track:)`: the track delivers nothing until its engine builds new hardware (graph builds / tap creations).
   - `level`: signal amplitude by timeline second (quiet 400 Hz tone by default; 0 gives exact zeros).
   - `fire(_:)`, `settle()`, `currentState()`, `timelineSeconds`, `stop()` returning both decoded files, `dispose()`.
6. **`SupervisedRecordingTests.swift`** (new): the end-to-end tests below.
7. **`RouteSupervisorTests`**: add the supervisor-level same-device tap-format test.
8. **`specs/projects/audio_route_supervisor/test_carryover.md`** (new): every test in `Packages/AudioCapture/Tests` at `f93e255f`, by file, with where it lives now and what changed; the deleted fakes and their replacements; and each §12.1 row with the tests that cover it.

## Tests

- `SupervisedRecordingTests.reconnectsKeepTracksAligned`: an output switch whose first tap build fails, an input switch whose first mic rebuild fails, and a system track that stops without any notification (the watchdog rebuilds it) → decoded mic and system durations within 0.1 s of each other and of the timeline (0.15 s), a burst after all three onsets within 0.1 s in both files; tap creations 4, mic graph builds 3; the final status is `.recording` with no warnings.
- `SupervisedRecordingTests.exactZerosNeverFill`: 30 s of exact zeros on both tracks → no reconnects, both files last the timeline (no false gap fill) and decode to zeros; checked every second, the state is `.recording` and the only warnings are `silentMicAudio` (from 5 s) and `silentSystemAudio` (from 10 s).
- `SupervisedRecordingTests.micFailureKeepsFile`: the mic's own recovery fails and its next three builds fail → `noMicAudio` while it is down, recovered with the fifth build, the system untouched; one mic file with the tone before, silence across the outage, the tone after, aligned with the system file within 0.1 s.
- `SupervisedRecordingTests.tapFormatChangeKeepsSpeed`: the tap's format changes from 48 to 44.1 kHz on the same device with no notification → the tick rebuilds the system engine once, its build info records 44.1 kHz, the mic is untouched, and the system track keeps a clean 400 Hz tone (right speed) and its alignment.
- `SupervisedRecordingTests.stopDuringMicVoiceProcessingWait`: stop while the mic's reconnect waits for voice processing (5 s timeout) → `stop()` returns within 2 s and the graph is never rebuilt.
- `SupervisedRecordingTests.stopDuringSystemSettle`: stop while the system reconnect sits in its settle delay → no tap is created after stop, and the file keeps the audio before.
- `RouteSupervisorTests.tapFormatChangeRebuildsSystem`: a tap format change in the snapshot → one system `.rebuild` at the next tick, none after, the mic untouched.
- `RouteSupervisorFlapTests.hardwareReleasedWhileWaitingForAudio` (existing) keeps passing with the new log.
