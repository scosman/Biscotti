---
status: complete
---

# Component: RouteSupervisor

Everything under `Packages/AudioCapture/Sources/AudioCapture/Supervisor/`. All types are `internal` (tests use `@testable import`).

## 1. Types (`SupervisorTypes.swift`)

```swift
enum Track: Sendable, Hashable, CaseIterable { case mic, system }

/// How hard a reconnect tries. `followRoute` is today's reconnect (the mic may
/// keep a current engine); `rebuild` never keeps it. Same for the system engine.
enum ReconnectMode: Sendable, Comparable { case followRoute, rebuild }

struct Poke: Sendable {
    var reason: String                       // logged, never parsed
    var structural: Set<Track> = []          // epochs to bump
    var mode: ReconnectMode = .followRoute   // strength requested for those tracks
    var reregistersListeners = false         // coreaudiod restart
}

struct SupervisorTiming: Sendable {
    var tick: Duration = .seconds(1)
    var debounce: Duration = .milliseconds(300)
    var stall: Duration = .seconds(3)                 // no buffer → stalled; also the post-attempt grace
    var noAudioWhileReconnecting: Duration = .seconds(5)
    var silentMic: Duration = .seconds(5)
    var silentSystem: Duration = .seconds(10)
    var fastRetries: [Duration] = [.milliseconds(300), .milliseconds(300)]
    var slowRetry: Duration = .seconds(2)
}

struct PipelineStatus: Sendable, Equatable {
    var state: PipelineState = .recording
    var warnings: CaptureWarnings = []
}
```

## 2. Clock (`SupervisorClock.swift`)

```swift
protocol SupervisorClock: Sendable {
    func nowNanos() -> UInt64                          // host-clock ns, same base as buffer times
    func sleep(for duration: Duration) async throws    // throws CancellationError
}
struct HostSupervisorClock: SupervisorClock {
    func nowNanos() -> UInt64 { AudioConvertHostTimeToNanos(AudioGetCurrentHostTime()) }
    func sleep(for duration: Duration) async throws { try await Task.sleep(for: duration) }
}
```

Host time does not advance during system sleep, so a sleep never looks like a stall.

Tests: `ManualSupervisorClock` (Tests/Fakes) — `nowNanos` returns a stored value; `sleep` parks a continuation with a deadline; `advance(by:)` moves time, resumes due sleepers in deadline order, then yields a few times so the actor runs; cancellation resumes with `CancellationError`.

## 3. Snapshot and build info (`RouteSnapshot.swift`)

```swift
struct DeviceFacts: Sendable, Equatable {
    var id: AudioObjectID
    var nominalRate: Double?           // nil = unreadable
}
struct TapShape: Sendable, Equatable {
    var sampleRate: Double
    var channels: UInt32
}
struct RouteSnapshot: Sendable, Equatable {
    var input: DeviceFacts?            // nil = default input unreadable
    var output: DeviceFacts?
    var tapFormat: TapShape?           // nil = no tap, or unreadable
}
struct EngineBuildInfo: Sendable, Equatable {
    var device: DeviceFacts            // default input (mic) / output (system) at build time
    var tap: AudioObjectID?            // system only
    var tapFormat: TapShape?           // system only
}

protocol RouteSnapshotReader: Sendable {
    func read(tap: AudioObjectID?) -> RouteSnapshot
}
struct LiveRouteSnapshotReader: RouteSnapshotReader {
    func read(tap:) -> RouteSnapshot
    static func defaultDeviceFacts(input: Bool) -> DeviceFacts?   // also used by the engines at build time
}
```

Live reads use existing helpers (`defaultInputDeviceID`, `defaultOutputDeviceID`, `nominalSampleRate(for:)`) plus one new helper in `CoreAudioHelpers+Supervisor.swift`: `tapFormat(_ tapID:) -> AudioStreamBasicDescription?` (`kAudioTapPropertyFormat`). No lock is held around any read.

## 4. Health probe (`TrackHealth.swift`)

```swift
struct TrackHealthReading: Sendable, Equatable {
    var lastBufferHostNanos: UInt64?     // nil until the first buffer
    var zeroRunStartHostNanos: UInt64?   // first buffer of the current all-zero run; nil if the last buffer had sound
}
final class TrackHealthProbe: Sendable {
    func record(hostNanos: UInt64, samples: UnsafeBufferPointer<Float>)   // writer thread, per buffer; Mutex
    func reading() -> TrackHealthReading
    func reset()                                                          // new recording
}
```

`record`: `lastBufferHostNanos = hostNanos`; `peak = vDSP_maxmgv(samples)`; `zeroRunStart = peak == 0 ? (zeroRunStart ?? hostNanos) : nil`. Empty buffers are ignored.

## 5. Listener source (`AudioEventSource.swift`, `CoreAudioEventSource.swift`)

```swift
/// Owned and called only by the supervisor actor. Listener blocks call `poke` and nothing else.
protocol AudioEventSource: AnyObject {
    func start(poke: @escaping @Sendable (Poke) -> Void)   // registers
    func reregister()                                      // remove all (ignore failures), add again; retries failed adds
    func stop()                                            // remove all
}
```

`CoreAudioEventSource`: three listeners on `kAudioObjectSystemObject`, scope global, on one serial queue `net.scosman.biscotti.supervisor.listeners`. Uses the existing `CoreAudioHelpers.addSystemPropertyListener` / `removeSystemPropertyListener` (#151's block-identity helpers), unchanged.

| Selector | Poke |
|---|---|
| `kAudioHardwarePropertyDefaultOutputDevice` | `Poke(reason: "default output changed", structural: [.system], mode: .followRoute)` |
| `kAudioHardwarePropertyDefaultInputDevice` | `Poke(reason: "default input changed", structural: [.mic], mode: .followRoute)` |
| `kAudioHardwarePropertyServiceRestarted` | `Poke(reason: "coreaudiod restarted", structural: [.mic, .system], mode: .rebuild, reregistersListeners: true)` |

A failed add is logged at `.error` and remembered; `reregister()` (called after a restart poke, and at every check while any add is missing) tries again.

Tests use `FakeEventSource`: records `start`/`reregister`/`stop` calls and exposes `fire(_ poke:)`.

## 6. Pure policies

### 6.1 `ReconnectPolicy`

```swift
enum ReconnectReason: Sendable, Equatable, CustomStringConvertible {
    case noHardware, structural, deviceSwitched, deviceRateChanged, tapFormatChanged, stalled(seconds: Double)
}
enum ReconnectDecision: Sendable, Equatable { case keep, reconnect(ReconnectMode, ReconnectReason) }

struct DecisionInput: Sendable {
    var track: Track
    var snapshot: RouteSnapshot
    var built: EngineBuildInfo?
    var epochStale: Bool
    var requestedMode: ReconnectMode
    var health: TrackHealthReading
    var stallBaseNanos: UInt64           // max(recording start, last attempt completion)
    var nowNanos: UInt64
    var timing: SupervisorTiming
}

enum ReconnectPolicy { static func decide(_ input: DecisionInput) -> ReconnectDecision }
```

Rules, first match wins (`current` = `snapshot.input` for the mic, `snapshot.output` for the system):

1. `built == nil` → `.reconnect(.rebuild, .noHardware)`
2. `epochStale` → `.reconnect(requestedMode, .structural)`
3. `current != nil && current.id != built.device.id` → `.reconnect(.followRoute, .deviceSwitched)`
4. both nominal rates readable and differ by ≥ 1 Hz → `.reconnect(.rebuild, .deviceRateChanged)`
5. system only: `snapshot.tapFormat` and `built.tapFormat` both non-nil and differ (|Δrate| ≥ 1 Hz or channels) → `.reconnect(.rebuild, .tapFormatChanged)`
6. `now − max(health.lastBufferHostNanos ?? 0, stallBaseNanos) > stall` → `.reconnect(.rebuild, .stalled)`
7. `.keep`

Unreadable values never trigger a reconnect.

### 6.2 `StatusPolicy`

```swift
struct TrackStatusInput: Sendable {
    var recovery: Recovery?
    var health: TrackHealthReading
    var stallBaseNanos: UInt64
}
enum StatusPolicy {
    static func compute(mic: TrackStatusInput, system: TrackStatusInput,
                        nowNanos: UInt64, timing: SupervisorTiming) -> PipelineStatus
}
```

Per track:
- `noAudio = recovery != nil ? (recovery.lastAttemptFailed || now − recovery.sinceNanos > noAudioWhileReconnecting)
                             : now − max(lastBuffer ?? 0, stallBase) > stall`
- `silent = recovery == nil && !noAudio && zeroRunStart != nil && lastBuffer − zeroRunStart ≥ (mic ? silentMic : silentSystem)`

`state = any recovery != nil ? .reconnecting : .recording`.

## 7. `RouteSupervisor` (`RouteSupervisor.swift`)

```swift
actor RouteSupervisor {
    init(mic: any CaptureEngine, system: any CaptureEngine,
         reader: any RouteSnapshotReader, source: any AudioEventSource,
         clock: any SupervisorClock, timing: SupervisorTiming,
         onStatus: @escaping @Sendable (PipelineStatus) -> Void)
    func start()
    nonisolated func poke(_ poke: Poke)
    func stop() async
    func waitUntilIdle() async      // test hook: no pending debounce, no attempt running
}
```

### 7.1 State

```swift
struct Recovery: Sendable, Equatable {
    var sinceNanos: UInt64
    var attempts = 0
    var lastAttemptFailed = false
    var nextAttemptNanos: UInt64 = 0          // 0 = now
    var awaitingAudioSinceNanos: UInt64?      // set when an attempt returns
}
var epoch: [Track: Int] = [.mic: 0, .system: 0], builtEpoch = epoch
var requestedMode: [Track: ReconnectMode]      // .followRoute after each successful attempt
var recovery: [Track: Recovery] = [:]
var stallBase: [Track: UInt64]                 // recording start, then each attempt's completion
var debounceGeneration = 0, debouncePending = false, stopping = false, status = PipelineStatus()
var loopTask, tickTask, timerTask: Task<Void, Never>?
enum Event { case poke(Poke), tick, debounceElapsed(Int), retryDue }
let (events, continuation) = AsyncStream<Event>.makeStream()
```

### 7.2 Loop

- `start()`: `stallBase[*] = now`; `source.start(poke: { [weak self] in self?.poke($0) })`; `loopTask = Task { for await e in events { await handle(e) } }`; `tickTask` loops `try await clock.sleep(for: tick); continuation.yield(.tick)`.
- `poke` (nonisolated): `continuation.yield(.poke(p))`.
- `.poke(p)`: log; bump `epoch` and raise `requestedMode` for `p.structural`; `if p.reregistersListeners { source.reregister() }`; set `nextAttemptNanos = 0` on every recovering track; `debouncePending = true`; restart the debounce timer (sleep `debounce`, then yield `.debounceElapsed(++debounceGeneration)`).
- `.debounceElapsed(g)`: if `g == debounceGeneration` → `debouncePending = false`; `await check()`.
- `.tick`, `.retryDue`: if `!debouncePending` → `await check()`.

### 7.3 `check()`

```
guard !stopping
for track in [.system, .mic]:                                   // system first: fast
    guard !stopping
    let engine = engine(for: track)
    let health = engine.healthProbe.reading()
    if let r = recovery[track]:
        if let since = r.awaitingAudioSinceNanos:
            if (health.lastBufferHostNanos ?? 0) > since { recovered(track); continue }
            if epoch[track] == builtEpoch[track] {
                if now − since <= stall { continue }                 // grace
                fail(track, "no audio after reconnect"); continue
            }                                                        // a structural poke arrived: attempt now
        else if now < r.nextAttemptNanos { continue }                // waiting to retry
        await attempt(track, mode: .rebuild, reason: "retry \(r.attempts + 1)")
        continue
    let snapshot = reader.read(tap: system.buildInfo?.tap)
    let decision = ReconnectPolicy.decide(input(track, snapshot, health))
    log the decision if it differs from the last logged one for this track
    if case .reconnect(let mode, let reason) = decision { await attempt(track, mode: mode, reason: "\(reason)") }
if source has missing listeners { source.reregister() }
publishStatus()
scheduleRetryWake()        // timerTask sleeps until the earliest future nextAttemptNanos, then yields .retryDue
```

`attempt(track, mode, reason)`:
```
let epochAtStart = epoch[track]
if recovery[track] == nil { recovery[track] = Recovery(sinceNanos: now) }
publishStatus()
log "Reconnect <track> start: mode=… reason=… attempt=…"
do {
    try await engine(for: track).reconnect(mode)
    guard !stopping else { return }
    builtEpoch[track] = epochAtStart; requestedMode[track] = .followRoute; stallBase[track] = now
    recovery[track]!.awaitingAudioSinceNanos = now; recovery[track]!.lastAttemptFailed = false
    log "Reconnect <track> returned in …s; waiting for audio"
} catch {
    guard !stopping else { return }
    fail(track, error.localizedDescription)
}
publishStatus()
```

`fail(track, why)`: `attempts += 1`; `lastAttemptFailed = true`; `awaitingAudioSinceNanos = nil`; `nextAttemptNanos = now + (attempts ≤ fastRetries.count ? fastRetries[attempts − 1] : slowRetry)`; log `.error`.

`recovered(track)`: `recovery[track] = nil`; log `Reconnect <track> recovered after …s, … attempt(s)`.

### 7.4 Status

`publishStatus()`: compute with `StatusPolicy`; if changed, store, log raised/cleared warnings, call `onStatus`. Runs every check (≤ 1 s), so time-based warnings appear within a second.

### 7.5 Stop

```
stopping = true
continuation.finish()
tickTask?.cancel(); timerTask?.cancel()
loopTask?.cancel()        // cancels an in-flight engine.reconnect: system settle sleep throws; mic wait ends without rebuilding (7b48e143)
await loopTask?.value
source.stop()
status = PipelineStatus(); onStatus(status)
```

## 8. AudioRecorder integration

- `init(systemEngine:micEngine:permissionChecker:micPermissionChecker:supervisor: SupervisorDependencies, encoder:)` (internal). `SupervisorDependencies` holds plain instances: `reader`, `source`, `clock`, `timing`. `static let live` (Swift `let` of a struct holding a class instance is fine since a recorder is single-use; `live()` builds a fresh value each call: `SupervisorDependencies(reader: LiveRouteSnapshotReader(), source: CoreAudioEventSource(), clock: HostSupervisorClock(), timing: .init())`).
- `start()`, after `lifecycle = .recording` and `startStateTimer()`: create the supervisor with `onStatus: { [statusBox, weak self] s in statusBox.set(s); Task { await self?.emitState() } }` (`StatusBox` = `final class` wrapping `Mutex<PipelineStatus>`); set each engine's `setOnNeedsReconnect { [weak supervisor] reason in supervisor?.poke(Poke(reason: reason)) }`; `await supervisor.start()`.
- `currentState`: adds `state` and `warnings` from `statusBox` (warnings `[]` when not recording).
- `stop()`: `await supervisor?.stop(); supervisor = nil` replaces `await stopRouteChangeListener()`; the rest is unchanged.
- `public func forceReconnect(reason: String)`: `guard isRecording`; `supervisor?.poke(Poke(reason: reason, structural: [.mic, .system], mode: .rebuild))`.
- `live(encoder:)` passes `.live()` dependencies.

## 9. Logging (category `Supervisor`)

| Event | Message prefix |
|---|---|
| poke | `Poke: <reason> structural=<tracks> mode=<mode>` |
| decision (on change) | `Check <track>: <keep|reconnect> (<reason>)` with the differing fields |
| attempt | `Reconnect <track> start: mode=<m> reason=<r> attempt=<n>` |
| returned | `Reconnect <track> returned in <s>s; waiting for audio` |
| recovered | `Reconnect <track> recovered after <s>s, <n> attempt(s)` |
| failure (.error) | `Reconnect <track> failed (attempt <n>): <error>; next in <s>s` |
| status | `Status: <state> warnings=[…]` |
| listeners | `Listener registered|failed: <selector>` (failed at .error) |

## 10. Tests (phase 1, `Tests/AudioCaptureTests/Supervisor/`)

Fakes: `ManualSupervisorClock`, `FakeSnapshotReader` (settable snapshot), `FakeEventSource`, `FakeCaptureEngine` extended (`engines.md` §4).

- `TrackHealthProbeTests`: last buffer time; zero run starts on the first zero buffer and clears on sound; empty buffers ignored; `reset`.
- `ReconnectPolicyTests`: each rule for each track; precedence; unreadable values never reconnect; mic ignores output changes, system ignores input changes; our own output-rate change → one system `deviceRateChanged`.
- `StatusPolicyTests`: every row of functional spec §7: ordinary switch shows no `no*Audio`; > 5 s reconnecting or a failed attempt sets it; `.reconnecting` through retries; non-zero quiet audio never `silent*`; 5 s / 10 s thresholds; both tracks at once.
- `RouteSupervisorTests`:
  - flap: 4 structural pokes within 2 s → one reconnect per affected track after the debounce;
  - tick doesn't check while a debounce is pending;
  - structural poke during an attempt → another attempt after it;
  - plain poke with nothing changed → no reconnect;
  - modes: default-device poke → `.followRoute`; coreaudiod restart and `forceReconnect` → `.rebuild`; retries → `.rebuild`;
  - coreaudiod restart → `reregister()` once;
  - failure ×10 then success → retry delays 0.3, 0.3, 2, 2, …; the other track keeps being checked;
  - a poke while waiting to retry → immediate attempt;
  - attempt returns but no audio in 3 s → counted as failed; audio arrives → recovered;
  - stall → rebuild; silence with buffers flowing → never a reconnect;
  - stop during the debounce, a retry wait, a hanging attempt, the grace period → no attempt after stop, `source.stop()` once, status reset;
  - poke after stop ignored; status callback only on change.
