---
status: complete
---

# Phase 1: Supervisor core

## Overview

Build the route supervisor's core inside `Packages/AudioCapture/Sources/AudioCapture/Supervisor/`: its types, the clock seam, the snapshot and build-info types, the health probe, the two pure policies, the listener-source protocol and the `RouteSupervisor` actor. `CaptureState` gains `state` and `warnings`. Everything is tested against fakes. Nothing is wired into `AudioRecorder` and no engine changes yet (phase 2), so live recording behaves exactly as on `main`.

Because the engines only gain `buildInfo`, `healthProbe` and `reconnect(_:)` in phase 2, the supervisor talks to engines through a small internal protocol, `SupervisedEngine` (those three members). Phase 2 makes `CaptureEngine` internal and refines `SupervisedEngine`, so `any CaptureEngine` passes straight in. `FakeCaptureEngine` conforms now.

Two seam choices made here for deterministic tests (component design said `sleep(for:)` and a seven-argument init):
- `SupervisorClock` exposes `nowNanos()` and `schedule(after:_:) -> SupervisorTimer` instead of `sleep(for:)`. The manual clock fires due timers synchronously inside `advance(by:)`, so a test never races a timer task that has not parked yet.
- `RouteSupervisor.init(mic:system:dependencies:onStatus:)` takes `SupervisorDependencies` (reader, source, clock, timing), the struct the architecture already names for `AudioRecorder`; seven parameters would break SwiftLint's `function_parameter_count`.
- `AudioEventSource` is `AnyObject, Sendable` so the dependencies struct is `Sendable` and tests can keep a reference to the fake after handing it to the actor.

## Steps

1. `CaptureState.swift`: add `public enum PipelineState { recording, reconnecting }` and `public struct CaptureWarnings: OptionSet` (`noMicAudio`, `noSystemAudio`, `silentMicAudio`, `silentSystemAudio` at bits 0–3). `CaptureState` gains `public let state: PipelineState` and `public let warnings: CaptureWarnings` with defaulted init parameters (`.recording`, `[]`). `idle` unchanged.
2. `Supervisor/SupervisorTypes.swift`: `Track`, `ReconnectMode` (Comparable, followRoute < rebuild), `Poke`, `SupervisorTiming` (defaults from the spec), `PipelineStatus`, `Recovery`, `SupervisorDependencies`, `Duration.nanoseconds` helper, `CaptureWarnings.names` for logs.
3. `Supervisor/SupervisorClock.swift`: `protocol SupervisorClock: Sendable { func nowNanos() -> UInt64; func schedule(after:_:) -> SupervisorTimer }`, `struct SupervisorTimer { cancel }`, `HostSupervisorClock` (host time via `AudioConvertHostTimeToNanos(AudioGetCurrentHostTime())`, timers as `Task.sleep` tasks).
4. `Supervisor/RouteSnapshot.swift`: `DeviceFacts`, `TapShape`, `RouteSnapshot`, `EngineBuildInfo`, `protocol RouteSnapshotReader: Sendable { func read(tap:) -> RouteSnapshot }`. (`LiveRouteSnapshotReader` is phase 2.)
5. `Supervisor/TrackHealth.swift`: `TrackHealthReading`, `final class TrackHealthProbe: Sendable` with a `Mutex`; `record(hostNanos:samples:)` uses `vDSP_maxmgv`, ignores empty buffers; `reading()`, `reset()`.
6. `Supervisor/ReconnectPolicy.swift`: `ReconnectReason`, `ReconnectDecision`, `DecisionInput`, `ReconnectPolicy.decide` with rules 1–7 of `components/supervisor.md` §6.1.
7. `Supervisor/StatusPolicy.swift`: `TrackStatusInput`, `StatusPolicy.compute(mic:system:nowNanos:timing:)` per §6.2.
8. `Supervisor/AudioEventSource.swift`: `protocol AudioEventSource: AnyObject, Sendable { start(poke:), reregister(), stop(), var hasMissingListeners }`. (`CoreAudioEventSource` is phase 2.)
9. `Supervisor/RouteSupervisor.swift`: `protocol SupervisedEngine: Sendable { reconnect(_:), buildInfo, healthProbe }` and `actor RouteSupervisor` per §7: one loop task over an `AsyncStream<Event>`; `poke` is nonisolated; a `Mutex` gate drops events before `start()` and after `stop()` and counts unhandled events (`pendingEventCount`, test hook); 300 ms debounce with generations; 1 s tick re-armed when handled; per-track epochs, requested mode, recovery and stall base; `check()` system first; `attempt`/`fail`/`recovered`; retry wake timer; status via `StatusPolicy`, published on change; `stop()` closes the gate, finishes the stream, cancels timers and the loop task, awaits it, stops the source once, resets the status. Logging in category `Supervisor` with the §9 prefixes.
10. Test fakes (`Tests/AudioCaptureTests/Fakes/`): `ManualSupervisorClock` (`advance(by:settle:)` fires due timers in deadline order), `FakeSnapshotReader`, `FakeEventSource`, `StatusRecorder`; `FakeCaptureEngine` gains `SupervisedEngine` conformance (`reconnect(_:)` records modes, `setReconnectHangs`/`releaseHangingReconnect`, settable `buildInfo` and `reconnectBuildInfo`, real `healthProbe`, `feed(hostNanos:zeros:)`); its `reconnect()` forwards to `reconnect(.followRoute)`.
11. `AudioRecorderTests.captureStateIdle`: assert the two new fields.

## Tests

Under `Tests/AudioCaptureTests/Supervisor/`.

- `TrackHealthProbeTests`: last buffer time recorded; zero run starts at the first zero buffer and survives more zeros; a buffer with sound clears it; empty buffers ignored; `reset` clears everything.
- `ReconnectPolicyTests`: each rule for each track (no hardware, structural with requested mode, device switched, rate changed ≥ 1 Hz and < 1 Hz, tap format rate and channels, stalled, keep); precedence (no hardware over structural over switch over rate over tap over stall); unreadable values (nil snapshot sides, nil rates, nil tap format) never reconnect; mic ignores output changes and tap changes, system ignores input changes; own output-rate change gives one system `deviceRateChanged` and keeps the mic; stall counted from the later of last buffer and stall base.
- `StatusPolicyTests`: healthy → `.recording`, no warnings; no buffer for > 3 s → `no*Audio`; ordinary switch (reconnecting < 5 s, no failure) → `.reconnecting` without `no*Audio`; > 5 s reconnecting → `no*Audio`; failed attempt → `no*Audio` at once; `.reconnecting` holds between failed attempts; mic zeros 5 s → `silentMicAudio`, 4.9 s → none; system zeros 10 s → `silentSystemAudio`; quiet non-zero audio never silent; silent suppressed while recovering or no audio; both tracks warn at once.
- `CaptureStateTests` (in `AudioRecorderTests`): idle has `.recording` and no warnings; init defaults.
- `RouteSupervisorTests`:
  - flap: four structural input/output pokes within 2 s → exactly one reconnect per affected engine, after the last poke's debounce;
  - a tick while a debounce is pending does not check;
  - a structural poke during a hanging attempt → another attempt after it;
  - a plain poke with nothing changed → no reconnect;
  - modes: default-input poke → mic `.followRoute` only; default-output poke → system `.followRoute` only; coreaudiod restart → both `.rebuild` and one `reregister()`; force-reconnect style poke → both `.rebuild`;
  - snapshot: device switched → `.followRoute`; output rate change → system `.rebuild` once;
  - system is reconnected before the mic;
  - failure ×10 then success → retry gaps 0.3, 0.3, 2, 2, … s, all `.rebuild`; the mic keeps being checked (a mic device switch during the outage is reconnected);
  - a poke while waiting to retry → immediate attempt after the debounce;
  - attempt returns but no audio within 3 s → counted as failed and retried; audio arrives → recovered, `.recording`;
  - stall → `.rebuild`; exact zeros with buffers flowing → never a reconnect, `silentMicAudio` after 5 s;
  - status: ordinary switch → `.reconnecting` then `.recording` with no `no*Audio`; status callback only on change;
  - listeners: `start` once at start; `reregister()` at a check while listeners are missing;
  - stop during the debounce, a retry wait, a hanging attempt and the grace period → no attempt after stop, `source.stop()` once, final status `.recording` with no warnings, the hanging attempt is cancelled;
  - poke before start and after stop ignored.
