---
status: draft
---

# Architecture: Audio Route Supervisor

Inputs: `functional_spec.md` (behaviour, thresholds, signals, status rules), `ui_design.md` (chips, sidebar note, menu bar text). This doc fixes the technical design. Detailed designs live in `components/`:

- `components/supervisor.md` — `RouteSupervisor`, events, snapshot, decision and status policies, listener sources, timing.
- `components/engines.md` — changes to `LiveSystemCaptureEngine`, `LiveMicCaptureEngine`, `MicCaptureSession`, the `CaptureEngine` protocol, health probes and build info.
- `components/app_and_manual_tests.md` — `CaptureState` plumbing to AppCore, the UI changes, and ManualTestApp.

## 1. Where things live

All capture code stays in `Packages/AudioCapture/Sources/AudioCapture`. New files go in a new folder `Supervisor/` inside it (same target, SwiftPM picks up subfolders):

| File | Contents |
|---|---|
| `Supervisor/RouteSupervisor.swift` | `actor RouteSupervisor` — the event loop, debounce, tick, reconnect scheduling, backoff, epochs, status |
| `Supervisor/SupervisorTypes.swift` | `Track`, `Tracks`, `Poke`, `ReconnectMode`, `SupervisorTiming`, `PipelineStatus` |
| `Supervisor/RouteSnapshot.swift` | `RouteSnapshot`, `DeviceFacts`, `StreamShape`, `RouteSnapshotReader` protocol, `LiveRouteSnapshotReader` |
| `Supervisor/EngineBuildInfo.swift` | `EngineBuildInfo` (what an engine was built against) |
| `Supervisor/TrackHealth.swift` | `TrackHealthProbe` (writer-thread counters), `TrackHealthReading` |
| `Supervisor/ReconnectPolicy.swift` | `ReconnectPolicy.decide(...)` — pure decision function |
| `Supervisor/StatusPolicy.swift` | `StatusPolicy.compute(...)` — pure warnings/state function |
| `Supervisor/AudioEventSource.swift` | `AudioEventSource` protocol, `WatchTargets` |
| `Supervisor/CoreAudioEventSource.swift` | Core Audio listener set (system object, default devices, streams, our tap and aggregate) |
| `Supervisor/WorkspaceEventSource.swift` | `NSWorkspace` sleep/wake and session notifications |
| `Supervisor/SupervisorClock.swift` | `SupervisorClock` protocol + `HostSupervisorClock` |
| `CaptureState.swift` | gains `PipelineState`, `CaptureWarnings`, two fields |
| `CaptureEngine.swift` | `CaptureEngine` becomes internal and gains `reconnect(_:)`, `buildInfo`, `healthProbe`, `setOnNeedsReconnect`; `DeviceChangeProvider` and `DeviceChangeEvent` are deleted |
| `CoreAudioHelpers+Supervisor.swift` | additive helpers: device listeners, alive/UID/format reads, stream IDs, tap format by ID |

Deleted: `LiveDeviceChangeProvider.swift`, and the route-change section of `AudioRecorder.swift` (`startRouteChangeListener`, `stopRouteChangeListener`, `handleDeviceChange`, `reconnectSystemEngineWithRetry`, `reconnectMicEngineWithRetry` and their retry constants).

Not touched: `AudioActivityMonitor.swift`, `LiveProcessActivitySource.swift`, `AudioProcess.swift`, existing functions in `CoreAudioHelpers.swift` and `CoreAudioHelpers+Listeners.swift` (meeting detection uses them). New helpers are added beside them, never by changing them.

## 2. Component diagram

```
             ┌───────────────────────── AudioRecorder (actor, public) ─────────────────────────┐
             │ start(): start mic → start system → create RouteSupervisor → supervisor.start() │
             │ stop():  supervisor.stop() → system.stop() → mic.stop()                         │
             │ audioMayHaveChanged(reason:) / forceReconnect(_:reason:) → supervisor.poke       │
             │ currentState = CaptureState(..., state, warnings) ← supervisor status callback   │
             └───────────────┬──────────────────────────────────────────────────┬──────────────┘
                             │ owns (per recording)                             │ owns
                             ▼                                                  ▼
  pokes ──► RouteSupervisor (actor) ──── reconnect(mode) ────►  CaptureEngine ×2 (mic, system)
   ▲          │  ▲   │                                           │ buildInfo (recorded at build)
   │          │  │   └── reads ──► RouteSnapshotReader           │ healthProbe (writer-thread counters)
   │          │  └──── reads ─────────────────────────────────────┘ onNeedsReconnect → poke
   │          └── follow(targets) ──► AudioEventSource ×2 (CoreAudio, Workspace)
   └──────────────────────────────────────────── listener callbacks
```

## 3. Core types (summary; full definitions in `components/supervisor.md`)

```swift
public enum Track: Sendable, Hashable { case mic, system }

public struct Tracks: OptionSet, Sendable {          // public: forceReconnect
    public static let mic, system; public static let all: Tracks
}

struct Poke: Sendable {
    let reason: String          // for logs only
    let structural: Tracks      // epochs to bump; [] = plain poke
}

enum ReconnectMode: Sendable { case followRoute, rebuild }

public enum PipelineState: Sendable, Equatable { case recording, reconnecting }

public struct CaptureWarnings: OptionSet, Sendable, Equatable {
    public static let noMicAudio        = CaptureWarnings(rawValue: 1 << 0)
    public static let noSystemAudio     = CaptureWarnings(rawValue: 1 << 1)
    public static let silentMicAudio    = CaptureWarnings(rawValue: 1 << 2)
    public static let silentSystemAudio = CaptureWarnings(rawValue: 1 << 3)
}
```

`CaptureState` gains `public let state: PipelineState` and `public let warnings: CaptureWarnings`. Its init gets two trailing parameters with defaults (`state: PipelineState = .recording`, `warnings: CaptureWarnings = []`), so every existing call site compiles unchanged. `CaptureState.idle` keeps its definition.

## 4. Public API changes (AudioCapture)

```swift
public actor AudioRecorder {
    init(                                                           // now internal (only tests and live() use it)
        systemEngine: some CaptureEngine,
        micEngine: some CaptureEngine,
        permissionChecker: some SystemPermissionChecker,
        micPermissionChecker: some MicPermissionChecker,
        supervisorEnvironment: SupervisorEnvironment,
        encoder: EncoderSettings = .voice
    )
    public func audioMayHaveChanged(reason: String)                 // no-op unless recording
    public func forceReconnect(_ tracks: Tracks, reason: String)    // no-op unless recording
    // start, stop, stateStream, permissions, probe: unchanged signatures
}

struct SupervisorEnvironment: Sendable {
    // Factories so each recording gets fresh sources (single-use recorder, but keeps tests simple)
    var makeSnapshotReader: @Sendable () -> any RouteSnapshotReader
    var makeEventSources: @Sendable () -> [any AudioEventSource]
    var clock: any SupervisorClock
    var timing: SupervisorTiming
    static let live: SupervisorEnvironment
}
```

Tests (via `@testable import`) build their own environment from fakes. `AudioRecorder.live(encoder:)` passes `.live`.

The `deviceChangeProvider:` init parameter is removed and the init becomes internal: only AudioCapture's own tests and `AudioRecorder.live` construct `AudioRecorder` with engines (App, BiscottiKit, ManualTestApp and XPCServices call only `live()`). `SupervisorEnvironment` can therefore be internal too; `AudioRecorder.live(encoder:)` stays public.

## 5. Flows

### 5.1 Start
1. Unchanged: mic start (anchor), system start with retry.
2. `lifecycle = .recording`, state timer starts (250 ms, unchanged).
3. Create `RouteSupervisor(mic:, system:, environment:, onStatus:)`; `await supervisor.start()`:
   - registers the event sources and calls `follow(targets)` with the current default devices and the system engine's tap and aggregate IDs;
   - records `builtEpoch = epoch = 0` for both tracks, `recordingStart = clock.now()`;
   - starts the loop task and the tick task.
4. Each engine's `onNeedsReconnect` is set to `{ [weak supervisor] reason in supervisor?.poke(Poke(reason: reason, structural: []))}`.

### 5.2 A device change (example: AirPods removed)
1. Listener fires `DefaultInputDevice` → `poke(structural: .mic)`; `DefaultOutputDevice` → `poke(structural: .system)`; several more within ~2 s.
2. The loop bumps `epoch[.mic]`, `epoch[.system]` for each and (re)arms the 300 ms debounce, capped at 2 s after the first pending poke.
3. Debounce fires → `check()`: read snapshot, read health, call `ReconnectPolicy.decide` per track → both `reconnect(.followRoute)` (epoch stale).
4. System reconnects first (`reconnect(.rebuild)` semantics; the system engine ignores the mode), then mic `reconnect(.followRoute)` (keeps or restarts per `MicReconnectPolicy`).
5. On success: `builtEpoch[track] = epochAtAttemptStart`, `recoveringSince[track] = nil`, `probe.markReconnected(now)`, `follow(newTargets)`.
6. Status recomputed after every step and pushed to `AudioRecorder` → next `CaptureState` emission (also emitted immediately on change).

### 5.3 Stop
`AudioRecorder.stop()`: `lifecycle = .finished` → `await supervisor.stop()` (stops accepting pokes, cancels tick, debounce, backoff and the loop task, awaits the in-flight reconnect, stops event sources, which remove every listener) → state timer cancel → `systemEngine.stop()` → `micEngine.stop()` (unchanged from here).

## 6. Design decisions

| Decision | Choice | Why |
|---|---|---|
| Concurrency model | One actor (`RouteSupervisor`) with a single loop task consuming an `AsyncStream<SupervisorEvent>` | One serial owner for epochs, backoff, reconnects and listener state removes the reconnect-vs-stop and reconnect-vs-reconnect races (#123, #130). |
| Poke entry point | `nonisolated func poke(_:)` that yields into the stream's continuation | Callable from any thread (HAL listener queues, NotificationCenter, engines) without awaiting. |
| Engine "built for" | Engines record `EngineBuildInfo` themselves at build time | The mic restarts itself on configuration changes without the supervisor; only the engine knows exactly what it built against. Avoids #157's "baseline read later" race. |
| Epochs | Supervisor-owned counters; structural pokes bump them | Gives "no fewer reconnects than today" without special-case code paths. |
| Health | Writer-thread counters behind a `Mutex` in a `TrackHealthProbe` per engine | Writer threads are not real-time; the real-time IOProc and tap callbacks are unchanged. One lock per buffer on a non-RT thread is negligible. |
| Decisions and status | Pure static functions (`ReconnectPolicy`, `StatusPolicy`) | Table-driven unit tests without actors, clocks or hardware. |
| Time | Injected `SupervisorClock` (host nanoseconds + sleep) | Health timestamps are host-clock buffer times; the supervisor compares like with like. Tests drive a manual clock. Host time doesn't advance during sleep, so a sleep never looks like a stall. |
| Listeners | `CoreAudioEventSource` owned and driven only by the supervisor actor; listener blocks capture nothing but the `poke` closure | No locks around HAL calls and no HAL calls on the listener queue (avoids the remove-while-callback deadlock). |
| AppKit | `WorkspaceEventSource` imports AppKit inside AudioCapture | AudioCapture is macOS-only; the source is injected, so tests never touch it. |
| Mic failure semantics | A failed mic rebuild releases hardware but keeps the session file open and capture flag set (like #123 did for the system engine) | Required by "never give up"; today a failed mic rebuild closes the file for good. |

## 7. Behaviour from main that must keep working

The baseline is **main**, not #157 or #109 (both unmerged; #157 contributes only its output-rate-flip manual-test helper). Recent fixes in this area, and what protects each after the port:

| Fix on main | Behaviour | Kept by |
|---|---|---|
| #94 / #101 (`801c6084`, `ca188c6d`, `1d7acffe`) | Mic engine stopped by a configuration change before its first buffer is restarted in place; startup waits for a written buffer and retries once | Mic engine internals unchanged; `StartAlignmentTests`, `LiveMicCaptureEngineTests` |
| #101 (`1e7f124b`, `bb9e3641`, `9646abe6`) | Gap fill on both tracks from host-clock buffer times (100 ms threshold, measured on the 48 kHz input) | Writers unchanged; `SystemGapFillTests`, `MicCaptureSessionTests`; new supervisor-driven alignment tests |
| `37badcfe` | Fresh converter input buffer per call (no garbled mic) | Writer unchanged |
| #123 (`e3c2375a`, `8e44fe31`) | One fixed system client format with per-buffer conversion; a failed system reconnect keeps the file open and stays retryable; unusable tap formats fail the attempt; `stop()` waits for a reconnect in progress | System engine unchanged except build info and probe; supervisor `stop()` cancels and awaits the in-flight reconnect; `SystemFormatChangeTests`, `SystemReconnectTests` |
| #129 (`2110cfcb`, `63d97c37`, `f087cd8c`) | Mic restart in place after a device change; a reconnect waits up to 3 s for voice processing before rebuilding; stale requests keep the engine (`MicReconnectPolicy`); a refused output-rate request returns at once | `reconnect(.followRoute)` is today's `reconnect()` unchanged; default-input changes use `.followRoute`; `MicReconnectPolicyTests`, `LiveMicCaptureEngineTests` |
| `7b48e143` | A mic reconnect cancelled by Stop does not rebuild | Supervisor `stop()` cancels the reconnect task (same cancellation path as today's `stopRouteChangeListener`) |
| #130 (`02ad5a18`) | System teardown serialized by `teardownLock` | Unchanged; `SystemTeardownTests` |
| #151 (`0b78794b`) | Listeners removed by the stored block; no HAL calls under a lock | New listener helpers follow the same pattern; meeting-detection listener code untouched |
| #145 / #151 / #147 | Meeting detection re-registration, active mic confirmation | Out of scope; files untouched; `md_*` not reset |

Two behaviours deliberately change, both required by the functional spec: retries never give up (today: 3 attempts), and a failed mic rebuild keeps the mic file open (today: the mic track ends).

## 8. Error handling

- **Reconnect failures** are caught by the supervisor, logged at `.error` with the attempt number, and scheduled with backoff (0.3 s doubling, 30 s cap, forever). They never propagate to `AudioRecorder` callers.
- **Snapshot read failures** produce `nil` fields; `ReconnectPolicy` treats an unknown field that the engine depends on as a mismatch for that engine only.
- **Listener registration failures** are logged at `.error` and retried on every `follow()` (each check).
- **Engine-internal recovery failures** (mic configuration-change restart and its fallback rebuild): the engine releases hardware, keeps the file, and calls `onNeedsReconnect("mic recovery failed")`. `onUnrecoverableError` is removed (it was never set).
- **Write errors**: unchanged (`writeError`, surfaced after stop).
- **Programmer errors** (poke before start, after stop): ignored silently, no log.

## 9. Logging

New `Logger(subsystem: "net.scosman.biscotti.audiocapture", category: "Supervisor")`, everything at `.notice` except failures (`.error`). Exact messages are listed in `components/supervisor.md` §9 so the hardware workflow doc can grep them.

## 10. Testing strategy

- **Framework:** Swift Testing (`@Test`), as the existing AudioCapture tests.
- **Pure policy tests:** `ReconnectPolicyTests`, `StatusPolicyTests`, `RateCheckTests`, `TrackHealthProbeTests` — table-driven.
- **Supervisor tests** with `FakeEventSource`, `FakeSnapshotReader`, `ManualSupervisorClock`, and the existing `FakeCaptureEngine` extended with build info, a scripted health probe and scripted reconnect outcomes: debounce and flap collapse, structural epochs, backoff forever, stop at every await point, listener follow/unfollow counts, status transitions.
- **Recorder integration tests:** `AudioRecorder` with fakes end-to-end (start, pokes, reconnects, stop, `CaptureState` fields).
- **Engine tests:** the existing real-AAC tests (`SystemFormatChangeTests`, `SystemReconnectTests`, `SystemGapFillTests`, `MicReconnectPolicyTests`, `LiveMicCaptureEngineTests`, …) keep passing; new tests for the probes fed through the real writer paths, mic failure-keeps-session, and `reconnect(.rebuild)`.
- **Carry-over audit:** phase 3 produces `test_carryover.md` mapping every old test to its new location.
- **Hardware:** extended Audio Capture manual script (`components/app_and_manual_tests.md` §6).

Full test lists are in each component doc.

## 11. Phase mapping

| Phase | Scope |
|---|---|
| 1 Core | `Supervisor/` types, policies, probe type, clock, `RouteSupervisor` against fakes, `CaptureState` fields. Not wired to `AudioRecorder`. |
| 2 Port | Engine changes (build info, probes, `reconnect(_:)`, mic failure semantics), live snapshot reader, live event sources, `AudioRecorder` wiring, deletion of the old route-change path. |
| 3 Tests | Adapt every existing test that used the old seam; carry-over audit; the §12.1 risk tests not already written. |
| 4 Manual tests | Script steps, ManualTestApp status display, Force Reconnect, output-rate flip; staleness resets. |
| 5 UI | `CaptureState` → AppCore → chips, sidebar note, menu bar text. |
