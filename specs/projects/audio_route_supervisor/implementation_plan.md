---
status: complete
---

# Implementation Plan: Audio Route Supervisor

Baseline: `main`. Every phase keeps the existing AudioCapture tests passing (CI is the build/test check on the Linux VM). Details live in `architecture.md` and `components/`.

## Phases

- [x] Phase 1: Core — `Supervisor/` types, `SupervisorClock` + `ManualSupervisorClock`, `RouteSnapshot`/`EngineBuildInfo`, `TrackHealthProbe`, `ReconnectPolicy`, `StatusPolicy`, `AudioEventSource` protocol, `RouteSupervisor` actor; `CaptureState` gains `state`/`warnings` (defaulted). Unit tests against fakes (`components/supervisor.md` §10). Not wired to `AudioRecorder`.
- [x] Phase 2: Port — engine changes (`CaptureEngine` internal + `reconnect(_:)`, `buildInfo`, `healthProbe`, `setOnNeedsReconnect`; system build info/probe; mic build info/probe, `.rebuild` mode, failure keeps the file, `buildGraph` seam), `LiveRouteSnapshotReader`, `CoreAudioEventSource` (three listeners), `AudioRecorder` wiring + `forceReconnect(reason:)`, delete `LiveDeviceChangeProvider` and the old route-change path (`components/engines.md`, `components/supervisor.md` §8).
- [x] Phase 3: Tests — adapt every test that used the old seam (`RouteChangeTests`, `AudioRecorderTests`, `StartAlignmentTests`, `PermissionInferenceTests`, `ProbeSystemAudioTests`, `TestRecorderFactory`), write `test_carryover.md` mapping each old test to its new place, add the remaining risk tests from `functional_spec.md` §12.1 (supervisor-driven real-AAC alignment, gap fill on silence, mic failure-keeps-file end to end).
- [x] Phase 4: Manual Test App — status line + Force Reconnect on the Audio Capture tab, seven new `ac_*` steps, `ScriptShapeTests`, results file (new ids and affected `ac_*` + `au_record_started` → `not-run`), `hardware_debugging_workflow.md` "Supervisor decisions" section, `specs/research/audio/README.md` pointer (`components/app_and_manual_tests.md` §6).
- [x] Phase 5: UI — `RecordingState` fields + pump, `RecordingStatusText`, track chips and reconnecting chip (`RecordingPulseDot` extracted from the badge), sidebar note, menu bar text; tests (`components/app_and_manual_tests.md` §1–5, §7). Match the shipped SwiftUI look.
- [ ] **Phase 6: Backlog.** Decide each open backlog item with the user, then close or dismiss them all.
