# Backlog: Audio Route Supervisor

- [ ] **B1 — Recording duration may never be saved (pre-existing)**
  `RecordingController.finalizeStop` (RecordingController.swift ~202–232) reads `state.elapsed` to save the duration, but `AudioRecorder.stop()` emits a final snapshot (elapsed 0, not recording) before returning and the state pump is cancelled only after `await currentRecorder.stop()`, so the pump likely sets `elapsed = 0` first and `setRecordingDuration` is skipped. Tests miss it because `FakeRecorder` emits nothing on stop. Predates this project; found by the phase 5 code review; not confirmed on hardware.
