---
status: complete
---

# Component: RouteSupervisor

Everything under `Packages/AudioCapture/Sources/AudioCapture/Supervisor/`. All types are `internal` (tests use `@testable import`). Value types declare `Sendable` explicitly, as `extension X: Sendable {}` at the end of the defining file, so the test target does not depend on cross-module inference (SwiftFormat's `redundantSendable` strips the inline form).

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
struct SupervisorTimer: Sendable { func cancel() }      // idempotent
protocol SupervisorClock: Sendable {
    func nowNanos() -> UInt64                           // host-clock ns, same base as buffer times
    func schedule(after delay: Duration, _ action: @escaping @Sendable () -> Void) -> SupervisorTimer
}
struct HostSupervisorClock: SupervisorClock { … }       // AudioConvertHostTimeToNanos(AudioGetCurrentHostTime()); timers are Task.sleep tasks
```

Host time does not advance during system sleep, so a sleep never looks like a stall. Timers are scheduled synchronously (not awaited with a `sleep`), so a test clock knows every deadline the moment the supervisor sets it.

Tests: `ManualSupervisorClock` (Tests/Fakes) — `nowNanos` returns a stored value; `advance(by:settle:)` fires due timers synchronously in deadline order, with time set to each deadline, and runs `settle` after each so its effects land before time moves on.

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
/// `Sendable` so `SupervisorDependencies` is, and an owner (or test) can keep a reference.
protocol AudioEventSource: AnyObject, Sendable {
    func start(poke: @escaping @Sendable (Poke) -> Void)   // registers
    func reregister()                                      // remove all (ignore failures), add again; retries failed adds
    func stop()                                            // remove all
    var hasMissingListeners: Bool { get }                  // any add failed; the supervisor then calls reregister() at each check
}
```

`CoreAudioEventSource`: three listeners on `kAudioObjectSystemObject`, scope global, on one serial queue `net.scosman.biscotti.supervisor.listeners`. Uses the existing `CoreAudioHelpers.addSystemPropertyListener` / `removeSystemPropertyListener` (#151's block-identity helpers), unchanged.

| Selector | Poke |
|---|---|
| `kAudioHardwarePropertyDefaultOutputDevice` | `Poke(reason: "default output changed", structural: [.system], mode: .followRoute)` |
| `kAudioHardwarePropertyDefaultInputDevice` | `Poke(reason: "default input changed", structural: [.mic], mode: .followRoute)` |
| `kAudioHardwarePropertyServiceRestarted` | `Poke(reason: "coreaudiod restarted", structural: [.mic, .system], mode: .rebuild, reregistersListeners: true)` |

A failed add is logged at `.error` and remembered; `reregister()` (called after a restart poke, and at every check while any add is missing) tries again. Only changes are logged (first registration, first failure, recovery), and the supervisor logs its retrying once per outage, so a listener that keeps failing does not log every second.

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
- `noAudio = recovery != nil ? (recovery.startedWithoutAudio || recovery.hadFailedAttempt || now − recovery.sinceNanos > noAudioWhileReconnecting)
                             : now − max(lastBuffer ?? 0, stallBase) > stall`
  - `startedWithoutAudio`: set when the recovery is created if the track had already gone more than `stall` without a buffer, so a stall shows `no…Audio` at once and both-track stalls never blink.
  - `hadFailedAttempt`: set by any failed attempt and kept until the track recovers, so the warning does not clear while a later attempt waits for audio.
  - `sinceNanos` is the first attempt's start, so the 5 s counts whether or not that attempt has returned.
- `silent = recovery == nil && !noAudio && zeroRunStart != nil && lastBuffer − zeroRunStart ≥ (mic ? silentMic : silentSystem)`

`state = any recovery != nil ? .reconnecting : .recording`.

## 7. `RouteSupervisor` (`RouteSupervisor.swift`)

```swift
/// What the supervisor needs from an engine. Phase 2 makes `CaptureEngine`
/// internal and refines this protocol, so `any CaptureEngine` passes straight in.
protocol SupervisedEngine: Sendable {
    func reconnect(_ mode: ReconnectMode) async throws
    var buildInfo: EngineBuildInfo? { get }
    var healthProbe: TrackHealthProbe { get }
}
struct SupervisorDependencies: Sendable {                  // SupervisorTypes.swift
    var reader: any RouteSnapshotReader
    var source: any AudioEventSource
    var clock: any SupervisorClock
    var timing = SupervisorTiming()
}
actor RouteSupervisor {
    init(mic: any SupervisedEngine, system: any SupervisedEngine,
         dependencies: SupervisorDependencies,
         onStatus: @escaping @Sendable (PipelineStatus) -> Void)
    func start()
    nonisolated func poke(_ poke: Poke)                    // dropped before start() and after stop()
    func stop() async
    nonisolated var pendingEventCount: Int                  // test hook: accepted events not yet handled
}
```

### 7.1 State

```swift
struct Recovery: Sendable, Equatable {
    var sinceNanos: UInt64
    var attempts = 0
    var hadFailedAttempt = false              // kept until recovered
    var nextAttemptNanos: UInt64 = 0          // 0 = now
    var awaitingAudioSinceNanos: UInt64?      // set when an attempt returns
    var lastReturnedNanos: UInt64?            // when the latest attempt returned; nil once one threw; kept through a no-audio failure
    var startedWithoutAudio = false           // recovery began after > stall without buffers
}
var epoch: [Track: Int] = [.mic: 0, .system: 0], builtEpoch = epoch
var requestedMode: [Track: ReconnectMode]      // .followRoute after each successful attempt
var recovery: [Track: Recovery] = [:]
var stallBase: [Track: UInt64]                 // recording start, then each attempt's completion
var lastAttemptReturned: [Track: UInt64]       // when the last successful attempt returned
var debounceGeneration = 0, debouncePending = false, stopping = false, status = PipelineStatus()
var loopTask: Task<Void, Never>?; var tickTimer, debounceTimer, retryTimer: SupervisorTimer?
enum Event { case poke(Poke, arrivedNanos: UInt64), tick, debounceElapsed(Int), retryDue }
let intake: Mutex<(open: Bool, unhandled: Int)>  // drops events before start/after stop; counts pendingEventCount
let (events, continuation) = AsyncStream<Event>.makeStream()
```

### 7.2 Loop

- `start()`: `stallBase[*] = now`; open the intake; `source.start(poke: { [weak self] in self?.poke($0) })`; `loopTask = Task { for await e in events { await handle(e) } }`; arm the tick (`clock.schedule(after: tick) { emit(.tick) }`, re-armed each time `.tick` is handled).
- `poke` (nonisolated): `emit(.poke(p, arrivedNanos: clock.nowNanos()))`.
- `.poke(p, arrived)`: log; for each track in `p.structural`, bump `epoch` and raise `requestedMode`, **except** when `p.mode == .followRoute` and `arrived ≤ lastAttemptReturned[track]`: the poke arrived while that track's reconnect was in progress (it waited behind it in the queue), so that reconnect serves it, and the next check's device comparison (§6.1 rule 3) follows any change it missed. This keeps a flap spaced wider than the debounce to no more reconnects than main (functional spec §6.1). Rebuild pokes always bump; `if p.reregistersListeners { source.reregister() }`; set `nextAttemptNanos = 0` on every recovering track; `debouncePending = true`; restart the debounce timer (sleep `debounce`, then yield `.debounceElapsed(++debounceGeneration)`).
- `.debounceElapsed(g)`: if `g == debounceGeneration` → `debouncePending = false`; `await check()`.
- `.tick`, `.retryDue`: if `!debouncePending` → `await check()`.

### 7.3 `check()`

```
guard !stopping
let snapshot = reader.read(tap: system.buildInfo?.tap)       // once per check
for track in [.system, .mic]:                                   // system first: fast
    guard !stopping
    let health = engine(for: track).healthProbe.reading()
    if let r = recovery[track]:
        if let since = r.awaitingAudioSinceNanos ?? r.lastReturnedNanos, (health.lastBufferHostNanos ?? 0) > since:
            recovered(track)                                    // then decide below: a poke may have arrived meanwhile
        else:
            continueRecovery(track, r); continue
    let decision = ReconnectPolicy.decide(input(track, snapshot, health))
    log the decision if it differs from the last logged one for this track
    if case .reconnect(let mode, let reason) = decision { await attempt(track, mode: mode, reason: "\(reason)") }
if source.hasMissingListeners { source.reregister() }
publishStatus()
scheduleRetryWake()        // retryTimer fires .retryDue at the earliest nextAttemptNanos; one already due fires at once
```

`continueRecovery(track, r)` (a recovering track with no new audio):
```
if let since = r.awaitingAudioSinceNanos:                       // an attempt returned; waiting for audio
    if engine.buildInfo == nil:        fail(track, "hardware released while waiting for audio", retryingNow: true)   // the attempt delivered no audio (§4.4); retried at once
                                       await attempt(track, mode: .rebuild, reason: "retry \(r.attempts + 1)")  // rebuild now
    else if epoch != builtEpoch:       await attempt(track, mode: requestedMode[track], …)  // structural poke: a default-device change stays .followRoute (#129)
    else if now − since > stall:       fail(track, "no audio after reconnect")              // else: grace
else if now >= r.nextAttemptNanos:     await attempt(track, mode: .rebuild, reason: "retry \(r.attempts + 1)")
```

`attempt(track, mode, reason)`:
```
if recovery[track] == nil { recovery[track] = Recovery(sinceNanos: now, startedWithoutAudio: now − max(lastBuffer ?? 0, stallBase) > stall) }
publishStatus()
log "Reconnect <track> start: mode=… reason=… attempt=…"
do {
    try await engine(for: track).reconnect(mode)
    guard !stopping else { return }
    builtEpoch[track] = epoch[track]   // pokes are handled after this check, so the epoch cannot move during the attempt
    requestedMode[track] = .followRoute; stallBase[track] = now; lastAttemptReturned[track] = now
    recovery[track]!.awaitingAudioSinceNanos = now     // hadFailedAttempt is kept
    recovery[track]!.lastReturnedNanos = now
    log "Reconnect <track> returned in …s; waiting for audio"
} catch {
    guard !stopping else { return }
    recovery[track]!.lastReturnedNanos = nil            // a graph from an attempt that threw is not trusted
    fail(track, error.localizedDescription)
}
publishStatus()
```

`fail(track, why)`: `attempts += 1`; `hadFailedAttempt = true`; `awaitingAudioSinceNanos = nil`; `nextAttemptNanos = now + (attempts ≤ fastRetries.count ? fastRetries[attempts − 1] : slowRetry)`; log `.error`.

`recovered(track)`: `recovery[track] = nil`; log `Reconnect <track> recovered after …s, … attempt(s)`.

Audio is looked for after the latest attempt that returned, also while waiting to retry after that attempt failed for lack of audio (`fail` clears `awaitingAudioSinceNanos`, not `lastReturnedNanos`). Audio that resumes late, during the retry wait, recovers the track at the next check instead of the retry tearing down a graph that now works; the decision below it still reconnects for a route change. A thrown attempt clears `lastReturnedNanos`, so only a returned graph's audio counts.

### 7.4 Status

`publishStatus()`: compute with `StatusPolicy`; if changed, store, log raised/cleared warnings, call `onStatus`. Runs at every check and before and after each attempt, so time-based warnings appear within a second **except while an attempt is in flight**: the loop is busy (a mic reconnect that waits out voice processing and then rebuilds can take about 5–9 s), so such a change appears when the attempt returns.

### 7.5 Stop

```
stopping = true
close the intake; continuation.finish()
tickTimer/debounceTimer/retryTimer?.cancel()
loopTask?.cancel()        // cancels an in-flight engine.reconnect: system settle sleep throws; mic wait ends without rebuilding (7b48e143)
await loopTask?.value
if started { source.stop() }
if status != PipelineStatus() { status = PipelineStatus(); onStatus(status) }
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
| failure (.error) | `Reconnect <track> failed (attempt <n>): <error>; next in <s>s` (`; retrying now` when the rebuild follows at once: hardware released while waiting for audio) |
| status | `Status: <state> warnings=[…]` |
| listeners | `Listener registered|failed|recovered: <selector>`, on change only (failed at .error) |

## 10. Tests (phase 1, `Tests/AudioCaptureTests/Supervisor/`)

Fakes: `ManualSupervisorClock`, `FakeSnapshotReader` (settable snapshot), `FakeEventSource`, `FakeCaptureEngine` extended (`engines.md` §4).

- `TrackHealthProbeTests`: last buffer time; zero run starts on the first zero buffer and clears on sound; empty buffers ignored; `reset`.
- `ReconnectPolicyTests`: each rule for each track; precedence; unreadable values never reconnect; mic ignores output changes, system ignores input changes; our own output-rate change → one system `deviceRateChanged`.
- `StatusPolicyTests`: every row of functional spec §7: ordinary switch shows no `no*Audio`; > 5 s reconnecting or a failed attempt sets it; `.reconnecting` through retries; non-zero quiet audio never `silent*`; 5 s / 10 s thresholds; both tracks at once.
- `RouteSupervisorTests`:
  - burst: pokes closer than the debounce → one reconnect per affected track after it;
  - AirPods-removal replay (+0, +0.88, +1.95 s): one mic reconnect when its reconnect spans the flap, one per settled change otherwise; input and output together → no more reconnects per engine than main; a covered poke's missed change is still followed;
  - tick doesn't check while a debounce is pending;
  - structural poke during an attempt → another attempt after it;
  - plain poke with nothing changed → no reconnect;
  - modes: default-device poke → `.followRoute`; coreaudiod restart and `forceReconnect` → `.rebuild`; retries → `.rebuild`;
  - coreaudiod restart → `reregister()` once;
  - failure ×10 then success → retry delays 0.3, 0.3, 2, 2, …; the other track keeps being checked;
  - a poke while waiting to retry → immediate attempt;
  - attempt returns but no audio in 3 s → counted as failed; audio arrives → recovered; audio that resumes during the retry wait → recovered with no retry;
  - stall → rebuild; silence with buffers flowing → never a reconnect;
  - stop during the debounce, a retry wait, a hanging attempt, the grace period → no attempt after stop, `source.stop()` once, status reset;
  - poke after stop ignored; status callback only on change.
