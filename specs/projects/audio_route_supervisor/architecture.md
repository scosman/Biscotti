---
status: complete
---

# Architecture: Audio Route Supervisor

Inputs: `functional_spec.md`, `ui_design.md`. Details: `components/supervisor.md` (supervisor, snapshot, probe, policies, listeners), `components/engines.md` (engine changes), `components/app_and_manual_tests.md` (status plumbing, UI, ManualTestApp).

Size target: one reconnect path, three listeners, a 1 s check, a buffer-flow watchdog, never give up, basic UI.

## 1. Where things live

Capture code stays in `Packages/AudioCapture/Sources/AudioCapture`; new files in a `Supervisor/` subfolder of the same target.

| File | Contents |
|---|---|
| `Supervisor/RouteSupervisor.swift` | `SupervisedEngine` (the engine seam), the actor: event loop, debounce, tick, attempts, retries, epochs, status |
| `Supervisor/SupervisorTypes.swift` | `Track`, `ReconnectMode`, `Poke`, `SupervisorTiming`, `PipelineStatus` |
| `Supervisor/RouteSnapshot.swift` | `DeviceFacts`, `TapShape`, `RouteSnapshot`, `EngineBuildInfo`, `RouteSnapshotReader`, `LiveRouteSnapshotReader` |
| `Supervisor/TrackHealth.swift` | `TrackHealthProbe`, `TrackHealthReading` |
| `Supervisor/ReconnectPolicy.swift`, `Supervisor/StatusPolicy.swift` | pure decision and status functions |
| `Supervisor/AudioEventSource.swift`, `Supervisor/CoreAudioEventSource.swift` | the three system-object listeners |
| `Supervisor/SupervisorClock.swift` | `SupervisorClock`, `SupervisorTimer`, `HostSupervisorClock` |
| `CaptureState.swift` | `PipelineState`, `CaptureWarnings`, two new fields |
| `CaptureEngine.swift` | `CaptureEngine` becomes internal; gains `reconnect(_:)`, `buildInfo`, `healthProbe`, `setOnNeedsReconnect`. `DeviceChangeProvider`/`DeviceChangeEvent` deleted |
| `CoreAudioHelpers+Supervisor.swift` | one new read helper: `tapFormat(_:)` |

Deleted: `LiveDeviceChangeProvider.swift`; the route-change section of `AudioRecorder.swift` (`startRouteChangeListener`, `stopRouteChangeListener`, `handleDeviceChange`, both `reconnect…WithRetry` and their constants).

Not touched: meeting detection (`AudioActivityMonitor`, `LiveProcessActivitySource`, `AudioProcess`) and every existing `CoreAudioHelpers` function.

## 2. Shape

```
AudioRecorder (public actor)
  start(): mic → system → RouteSupervisor.start()      stop(): supervisor.stop() → system.stop() → mic.stop()
  forceReconnect(reason:) → poke                        currentState ← supervisor status

RouteSupervisor (actor, one per recording)
  inputs:  3 listeners (CoreAudioEventSource) · 1 s tick · engine failure callbacks · forceReconnect
  each check: snapshot (default device IDs + rates, tap format) vs engine.buildInfo, engine.healthProbe
  output:  engine.reconnect(.followRoute | .rebuild), one at a time; PipelineStatus → AudioRecorder
```

## 3. Public API (AudioCapture)

```swift
public enum PipelineState: Sendable, Equatable { case recording, reconnecting }
public struct CaptureWarnings: OptionSet, Sendable, Equatable {
    public static let noMicAudio        = CaptureWarnings(rawValue: 1 << 0)
    public static let noSystemAudio     = CaptureWarnings(rawValue: 1 << 1)
    public static let silentMicAudio    = CaptureWarnings(rawValue: 1 << 2)
    public static let silentSystemAudio = CaptureWarnings(rawValue: 1 << 3)
}
// CaptureState: + public let state: PipelineState, + public let warnings: CaptureWarnings
//   (defaulted init parameters; existing call sites and CaptureState.idle unchanged)

public actor AudioRecorder {
    public func forceReconnect(reason: String)   // new; no-op unless recording
    // start, stop, stateStream, permissions, probe, live(encoder:): unchanged
}
```

The engine-injecting `AudioRecorder.init` becomes internal and takes `supervisor: SupervisorDependencies` (reader, source, clock, timing — plain instances) instead of `deviceChangeProvider:`. Only `live()` and AudioCapture's tests use it (App, BiscottiKit, ManualTestApp and XPCServices call only `live()`).

## 4. Flows

**Start.** Unchanged mic and system start → `lifecycle = .recording` → state timer → create the supervisor, wire engine failure callbacks → `supervisor.start()` (registers the three listeners, starts the loop and the 1 s tick).

**Device change.** Default-device listener → structural poke (epoch bump) → 300 ms debounce (restarted by more pokes, so a burst collapses; a poke arriving during that engine's reconnect is served by it, functional spec §6.1) → check → `reconnect(.followRoute)` on the stale engine(s), system first → the track is "recovering" until its first new buffer → status pushed to `AudioRecorder` and emitted.

**Silent breakage** (same-device rate change, dead device, sleep/wake, coreaudiod restart without a notification). The 1 s check sees a different device ID or rate, or a different tap format, or the watchdog sees no buffers for 3 s → `reconnect(.rebuild)`.

**Failure.** Attempt throws, or returns without audio within 3 s → retry after 0.3 s, 0.3 s, then every 2 s until it works or `stop()`; a poke retries at once. The mic keeps its file open throughout.

**Stop.** `supervisor.stop()` (finish the event stream, cancel timers, cancel and await an in-flight attempt, remove listeners) → the existing engine stops.

## 5. Design decisions

| Decision | Choice | Why |
|---|---|---|
| Concurrency | One actor, one loop task over an `AsyncStream` of events | One owner for epochs, retries, attempts and stop removes the reconnect/stop races (#123, #130) |
| Triggers | Three listeners + 1 s state check + stall watchdog | A missed notification costs ≤ 1 s or 3 s, never a lost track; no per-device listener lifecycles |
| Structural pokes | Only today's triggers (default input/output) plus coreaudiod restart and Force Reconnect | Keeps main's reconnects; adds nothing speculative |
| "Built for" | Engines record `EngineBuildInfo` at build time | The mic restarts itself without the supervisor; only it knows what it built against |
| Health | Writer threads record last-buffer time and zero runs behind a `Mutex` | Real-time threads unchanged |
| Decisions/status | Pure functions | Table tests without actors or hardware |
| Time | Injected clock on the host-time base | Matches buffer timestamps; sleep never looks like a stall; tests drive a manual clock |
| Mic failure | Release hardware, keep the file | Required by "never give up" |

## 6. Behaviour from main that must keep working

The baseline is **main**, not #157 or #109 (both unmerged; nothing is taken from either). Recent fixes in this area, and what protects each after the port:

| Fix on main | Behaviour | Kept by |
|---|---|---|
| #94 / #101 (`801c6084`, `ca188c6d`, `1d7acffe`) | Mic engine stopped by a configuration change before its first buffer is restarted in place; startup waits for a written buffer and retries once | Mic engine internals unchanged; `StartAlignmentTests`, `LiveMicCaptureEngineTests` |
| #101 (`1e7f124b`, `bb9e3641`, `9646abe6`) | Gap fill on both tracks from host-clock buffer times (100 ms threshold, measured on the 48 kHz input) | Writers unchanged; `SystemGapFillTests`, `MicCaptureSessionTests`; new supervisor-driven alignment tests |
| `37badcfe` | Fresh converter input buffer per call (no garbled mic) | Writer unchanged |
| #123 (`e3c2375a`, `8e44fe31`) | One fixed system client format with per-buffer conversion; a failed system reconnect keeps the file open and stays retryable; unusable tap formats fail the attempt; `stop()` waits for a reconnect in progress | System engine unchanged except build info and probe; supervisor `stop()` cancels and awaits the in-flight reconnect; `SystemFormatChangeTests`, `SystemReconnectTests` |
| #129 (`2110cfcb`, `63d97c37`, `f087cd8c`) | Mic restart in place after a device change; a reconnect waits up to 3 s for voice processing before rebuilding; stale requests keep the engine (`MicReconnectPolicy`); a refused output-rate request returns at once | `reconnect(.followRoute)` is today's `reconnect()` unchanged; default-input changes use `.followRoute`; `MicReconnectPolicyTests`, `LiveMicCaptureEngineTests` |
| `7b48e143` | A mic reconnect cancelled by Stop does not rebuild | Supervisor `stop()` cancels the reconnect task (same cancellation path as today's `stopRouteChangeListener`) |
| #130 (`02ad5a18`) | System teardown serialized by `teardownLock` | Unchanged; `SystemTeardownTests` |
| #151 (`0b78794b`) | Listeners removed by the stored block; no HAL calls under a lock | The supervisor reuses those helpers unchanged; meeting-detection code untouched |
| #145 / #151 / #147 | Meeting detection re-registration, active mic confirmation | Out of scope; files untouched; `md_*` not reset |

Two behaviours deliberately change: retries never give up (today: 3 attempts), and a failed mic rebuild keeps the mic file open (today: the mic track ends). One small cost: the 300 ms debounce can add up to 0.3 s to a single device switch's system-track gap; a flap never costs more reconnects per engine than main (functional spec §6.1).

## 7. Error handling

- Reconnect failures: caught by the supervisor, logged at `.error`, retried (§4). Never surfaced to `AudioRecorder` callers; visible through `warnings`.
- Unreadable snapshot values: ignored; real breakage shows up as a stall.
- Listener registration failures: logged, retried at each check.
- Mic engine-internal recovery failure: release hardware, keep the file, `onNeedsReconnect` → poke. `onUnrecoverableError` (never set) is deleted.
- Write errors: unchanged.
- Pokes before start or after stop: ignored.

## 8. Logging

New category `Supervisor` (`.notice`; failures `.error`). Message prefixes in `components/supervisor.md` §9.

## 9. Testing strategy

Swift Testing, as today.
- Pure: `TrackHealthProbeTests`, `ReconnectPolicyTests`, `StatusPolicyTests`.
- `RouteSupervisorTests` with `ManualSupervisorClock`, `FakeSnapshotReader`, `FakeEventSource`, extended `FakeCaptureEngine`.
- `AudioRecorder` end-to-end with fakes (start, pokes, attempts, stop, `CaptureState` fields).
- Engine tests: existing real-AAC tests unchanged; new probe, build-info and mic failure-keeps-file tests.
- Phase 3 carry-over audit table (`test_carryover.md`) mapping every old test to its new place.
- Hardware: seven new `ac_*` steps (`components/app_and_manual_tests.md` §6.3).

## 10. Phases

| Phase | Scope |
|---|---|
| 1 Core | `Supervisor/` types, policies, probe, clock, `RouteSupervisor` against fakes; `CaptureState` fields |
| 2 Port | Engine changes, live reader and listeners, `AudioRecorder` wiring, delete the old route-change path |
| 3 Tests | Adapt every existing test that used the old seam; carry-over audit; remaining risk tests |
| 4 Manual tests | Seven steps, status line, Force Reconnect; staleness resets |
| 5 UI | Status → AppCore → chips, sidebar note, menu bar text |
