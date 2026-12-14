---
status: complete
---

# Phase 6: Backlog — save the recording duration on stop (B1)

## Overview

Closes backlog item B1. `RecordingController.finalizeStop` awaits `currentRecorder.stop()` while the state pump is still running, then reads `state.elapsed` to save the duration. `AudioRecorder.stop()` emits an elapsed-0, not-recording snapshot as it stops (and the supervisor's stop can trigger an earlier one through `onStatus` → `emitState()`), so the pump overwrites `state.elapsed` with 0 and `setRecordingDuration` is skipped. The fix (decided: option A) reads the elapsed time and stops the pump before the engine is stopped. `FakeRecorder` gains the real recorder's final snapshot on stop, so tests exercise the race. No `AudioCapture` protocol change, no backfill, no spec artifact change.

## Steps

1. **`Packages/BiscottiKit/Sources/Recording/RecordingController.swift`** `finalizeStop`: before `await currentRecorder.stop()`, read `let elapsed = state.elapsed` and cancel `stateStreamTask` and `denialCheckTask` (moved up from after the engine stop). The pump runs on the main actor and checks `Task.isCancelled` after each snapshot, so once it is cancelled synchronously no snapshot emitted during the engine stop can reach `state`. The duration block then uses the captured `elapsed` (still skipped when 0, as today). Short comment at the capture point on why the order matters (the engine's stop-time elapsed-0 snapshots). Keeps the engine-measured elapsed rather than switching to `startDate`, so the saved value is unchanged in kind. Net line count stays the same, keeping the type under SwiftLint's `type_body_length`.
2. **`Packages/BiscottiKit/Tests/BiscottiTestSupport/FakeRecorder.swift`**: the state stream behaves like the real one — it yields `stateValues`, then stays open; `stop()` yields a final `CaptureState.idle` snapshot (elapsed 0, not recording) to every open stream and finishes them. Open continuations live in `Backing` behind an `NSLock` (`stateStream()` runs in the pump task, `stop()` off the main actor). Only streams open at the time of a stop are finished, so a `FakeRecorder` reused across sessions (`makeRecorder: { fakeRecorder }`) still serves the next session's stream; a second `stop()` with no open streams emits nothing (the real stop is idempotent).

## Tests

- `RecordingControllerTests` — "Stop saves the recording duration despite the engine's final elapsed-0 snapshot": `stateValues` carries one recording snapshot with `elapsed: 42.5`; start, poll until `state.elapsed == 42.5`, stop; `meetingDetail(id:)?.recordingDuration == 42.5`. Fails on the old order, where the fake's final snapshot reaches `state` first.
- Existing tests re-checked against the new `FakeRecorder` stream (open until stop, final snapshot on stop): the pump tests (elapsed, pipeline state/warnings reset on stop), `addNote` elapsed stamping, the concurrent and repeated stop tests (shared fake across sessions), and the AppShell/MenuBar/RecordingUI tests that pass `stateValues` through `makeCoreFixture`.
