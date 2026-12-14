# Backlog: Audio Route Supervisor

- [x] **B1 — Recording duration may never be saved (pre-existing)**
  `RecordingController.finalizeStop` (RecordingController.swift ~202–232) reads `state.elapsed` to save the duration, but `AudioRecorder.stop()` emits a final snapshot (elapsed 0, not recording) before returning and the state pump is cancelled only after `await currentRecorder.stop()`, so the pump likely sets `elapsed = 0` first and `setRecordingDuration` is skipped. Tests miss it because `FakeRecorder` emits nothing on stop. Predates this project; found by the phase 5 code review; not confirmed on hardware.
  - **Decision (2026-12-13):** fix — option A: capture the elapsed time before stopping the engine (read `state.elapsed` / compute from `state.startDate`, or stop the pump before `await currentRecorder.stop()`), and make `FakeRecorder` emit a final elapsed-0 snapshot on stop with a regression test that the duration is saved. No backfill.
  - **Why:** pre-existing on main but made near-certain by phase 2 (supervisor stop emits state while any warning, e.g. silentSystemAudio, is active); silent permanent data loss; the fix is small.
  - **Route:** phase run (Phase 6)
  - **Status:** closed — fixed in the Phase 6 commit (finalizeStop reads elapsed and cancels the state pump before stopping the engine; FakeRecorder emits a final elapsed-0 snapshot on stop; regression test in RecordingControllerTests)
