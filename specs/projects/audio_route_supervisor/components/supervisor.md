---
status: draft
---

# Component: RouteSupervisor

Everything under `Packages/AudioCapture/Sources/AudioCapture/Supervisor/`. All types are `internal` unless marked `public`.

## 1. Types

```swift
// SupervisorTypes.swift
public enum Track: Sendable, Hashable, CaseIterable { case mic, system }

public struct Tracks: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int)
    public static let mic = Tracks(rawValue: 1 << 0)
    public static let system = Tracks(rawValue: 1 << 1)
    public static let all: Tracks = [.mic, .system]
    func contains(_ track: Track) -> Bool
}

/// How hard a reconnect should try. `followRoute` is today's reconnect
/// (the mic may keep a current engine); `rebuild` never keeps it.
enum ReconnectMode: Sendable, Comparable { case followRoute, rebuild }

struct Poke: Sendable {
    let reason: String              // logged, never parsed
    let structural: Tracks          // epochs to bump
    let mode: ReconnectMode         // strength requested for those tracks
    let resetsListeners: Bool       // coreaudiod restart, wake, session active
    static func hint(_ reason: String) -> Poke   // structural [], .followRoute, false
}

struct SupervisorTiming: Sendable {
    var tick: Duration = .seconds(1)
    var debounce: Duration = .milliseconds(300)
    var maxDebounce: Duration = .seconds(2)
    var stall: Duration = .seconds(3)               // no callbacks → stalled; also post-reconnect grace
    var noAudioWhileReconnecting: Duration = .seconds(5)
    var rateWindow: Duration = .seconds(5)
    var rateTolerance: Double = 0.05
    var rateLoopLimit: Int = 2
    var silentMic: Duration = .seconds(5)
    var silentSystem: Duration = .seconds(10)
    var backoffInitial: Duration = .milliseconds(300)
    var backoffMax: Duration = .seconds(30)
    static let `default` = SupervisorTiming()
}

struct PipelineStatus: Sendable, Equatable {
    var state: PipelineState = .recording
    var warnings: CaptureWarnings = []
}
```

## 2. Clock

```swift
// SupervisorClock.swift
protocol SupervisorClock: Sendable {
    /// Host-clock nanoseconds (same base as buffer host times).
    func nowNanos() -> UInt64
    func sleep(for duration: Duration) async throws   // throws CancellationError
}

struct HostSupervisorClock: SupervisorClock {
    func nowNanos() -> UInt64 { AudioConvertHostTimeToNanos(AudioGetCurrentHostTime()) }
    func sleep(for duration: Duration) async throws { try await Task.sleep(for: duration) }
}
```

Tests: `ManualSupervisorClock` (Tests/Fakes): `nowNanos` returns a stored value; `sleep` registers a continuation with a deadline; `advance(by:)` moves time and resumes every sleeper whose deadline passed, in deadline order, then `await Task.yield()` a few times so the actor runs. Cancellation resumes the sleeper with `CancellationError`.

## 3. Route snapshot

```swift
// RouteSnapshot.swift
struct StreamShape: Sendable, Equatable {
    var sampleRate: Double
    var channels: UInt32
    func matches(_ other: StreamShape) -> Bool   // |Δrate| < 1 Hz && channels equal
}

struct DeviceFacts: Sendable, Equatable {
    var id: AudioObjectID
    var uid: String?          // nil = unreadable
    var isAlive: Bool?        // nil = unreadable
    var nominalRate: Double?
    var stream: StreamShape?  // scope-specific: input for the mic, output for the system
}

struct SystemObjectFacts: Sendable, Equatable {
    var tapExists: Bool
    var tapFormat: StreamShape?
    var aggregateAlive: Bool?
}

struct RouteSnapshot: Sendable, Equatable {
    var input: DeviceFacts?            // nil = no default input readable
    var output: DeviceFacts?
    var systemObjects: SystemObjectFacts?   // nil when the system engine has no tap
}

protocol RouteSnapshotReader: Sendable {
    func read(tap: AudioObjectID?, aggregate: AudioObjectID?) -> RouteSnapshot
    /// Facts for one device, used by engines to record build info.
    func deviceFacts(_ id: AudioObjectID, scope: AudioObjectPropertyScope) -> DeviceFacts
}

struct LiveRouteSnapshotReader: RouteSnapshotReader { ... }   // CoreAudioHelpers+Supervisor
```

`LiveRouteSnapshotReader.deviceFacts(id, scope)`:
- `uid` ← `CoreAudioHelpers.deviceUID(for:)` (existing).
- `isAlive` ← new `CoreAudioHelpers.deviceIsAlive(_:)` (`kAudioDevicePropertyDeviceIsAlive`, UInt32 ≠ 0).
- `nominalRate` ← existing `nominalSampleRate(for:)`.
- `stream` ← new `streamIDs(deviceID:scope:)` (`kAudioDevicePropertyStreams`); channels = sum of each stream's `kAudioStreamPropertyVirtualFormat.mChannelsPerFrame`; rate = first stream's virtual format rate; nil when there are no streams or a read fails.

`read(tap:aggregate:)`: default input via existing `defaultInputDeviceID()` with scope input; default output with scope output; `systemObjects` only when `tap != nil`: `tapExists` = `kAudioTapPropertyFormat` readable on `tap`; `tapFormat` from it; `aggregateAlive` = `deviceIsAlive(aggregate)`.

Every helper is new, added in `CoreAudioHelpers+Supervisor.swift`. No lock is held around any of these calls.

## 4. Build info

```swift
// EngineBuildInfo.swift
struct EngineBuildInfo: Sendable, Equatable {
    var device: DeviceFacts            // default input (mic) or output (system) at build time
    var tap: AudioObjectID?            // system only
    var aggregate: AudioObjectID?      // system only
    var tapFormat: StreamShape?        // system only
}
```

Engines publish `buildInfo` (nil when no hardware is built). See `engines.md` for when each engine sets and clears it.

## 5. Health

```swift
// TrackHealth.swift
struct TrackHealthReading: Sendable, Equatable {
    var lastBufferHostNanos: UInt64?   // nil until the first buffer
    var segmentID: Int                 // changes on a gap > 100 ms, time going backwards, or markReconnected
    var segmentStartHostNanos: UInt64
    var segmentEndHostNanos: UInt64    // last buffer host time + its duration at the assumed rate
    var segmentAudioNanos: UInt64      // Σ frames / assumedRate, this segment
    var assumedRate: Double            // rate of the last buffer
    var zeroRunStartHostNanos: UInt64? // host time of the first buffer of the current all-zero run
}

final class TrackHealthProbe: Sendable {
    init()
    /// Writer thread, once per buffer. Not real-time: takes a Mutex.
    func record(hostNanos: UInt64, frameCount: Int, assumedRate: Double, samples: UnsafeBufferPointer<Float>)
    func reading() -> TrackHealthReading
    func markReconnected()     // new segment, clears the zero run
    func reset()               // new recording
}
```

`record` algorithm (state in `Mutex<State>`):

```
dur = UInt64(Double(frameCount) / assumedRate * 1e9)          // guard assumedRate > 0, frameCount > 0
if state.expectedNext != 0 && (hostNanos > state.expectedNext + 100_000_000 || hostNanos < state.lastHost):
    state.segmentID += 1; state.segmentStart = hostNanos; state.segmentAudio = 0
if state.segmentStart == 0: state.segmentStart = hostNanos
state.segmentAudio += dur
state.segmentEnd = hostNanos + dur
state.expectedNext = state.segmentEnd
state.lastHost = hostNanos
state.assumedRate = assumedRate
peak = vDSP_maxmgv(samples)                                   // Accelerate
state.zeroRunStart = (peak == 0) ? (state.zeroRunStart ?? hostNanos) : nil
```

The 100 ms gap threshold matches the gap fill's, so a real outage starts a new segment and a misread rate (buffers consistently a few ms early or late) does not.

Rate check (pure, in `ReconnectPolicy`): the supervisor keeps, per track, a ring of the last 8 readings taken at checks. For the newest reading `r` and the oldest kept reading `o` with `o.segmentID == r.segmentID` and `r.segmentEndHostNanos − o.segmentEndHostNanos ≥ rateWindow`:

```
ratio = Double(r.segmentAudioNanos − o.segmentAudioNanos) / Double(r.segmentEndHostNanos − o.segmentEndHostNanos)
mismatch = abs(ratio − 1) > rateTolerance
```

No qualifying pair → no verdict. The ring is cleared for a track when it reconnects.

## 6. Event sources

```swift
// AudioEventSource.swift
struct WatchTargets: Sendable, Equatable {
    var input: AudioObjectID?
    var output: AudioObjectID?
    var tap: AudioObjectID?
    var aggregate: AudioObjectID?
}

/// Owned and called only by the supervisor actor. Listener callbacks call
/// `poke` and nothing else.
protocol AudioEventSource: AnyObject {
    func start(poke: @escaping @Sendable (Poke) -> Void)
    func follow(_ targets: WatchTargets)     // diff and (re)register; retries failed registrations
    func resetRegistrations()                // remove all (ignore failures), re-add on next follow
    func stop()                              // remove all
}
```

### 6.1 `CoreAudioEventSource`

One serial `DispatchQueue(label: "net.scosman.biscotti.supervisor.listeners", qos: .userInitiated)` for all blocks. Registrations are keyed by `ListenerKey(object, selector, scope)` in a dictionary on the source (actor-confined, no lock). Each value stores the `AudioObjectPropertyListenerBlock` it registered (new helpers `CoreAudioHelpers.addObjectPropertyListener(object:selector:scope:queue:handler:) -> ObjectPropertyListener?` and `removeObjectPropertyListener(_:)`, same block-identity pattern as #151).

| Object | Selector | Scope | Poke |
|---|---|---|---|
| system | `DefaultOutputDevice` | global | structural `.system`, `.followRoute` |
| system | `DefaultInputDevice` | global | structural `.mic`, `.followRoute` |
| system | `Devices` | global | hint |
| system | `ServiceRestarted` | global | structural `.all`, `.rebuild`, `resetsListeners` |
| input device | `NominalSampleRate`, `DeviceHasChanged`, `HogMode` | global | hint |
| input device | `Streams`, `StreamConfiguration` | input | hint |
| input device | `DeviceIsAlive` | global | structural `.mic`, `.rebuild` |
| each input stream | `kAudioStreamPropertyVirtualFormat` | global | hint |
| output device | same set with output scope; `DeviceIsAlive` → structural `.system`, `.rebuild` | | |
| tap | `kAudioTapPropertyFormat` | global | hint (logged at registration whether it was accepted) |
| aggregate | `DeviceIsAlive` | global | structural `.system`, `.rebuild` |

`follow(targets)` computes the wanted key set (stream IDs read fresh via `streamIDs`), removes keys no longer wanted, adds missing ones. A failed add is logged at `.error` and not stored, so the next `follow` retries it. Input and output may be the same device: the scoped keys differ, the global keys are shared (registered once, and the poke for a shared `DeviceIsAlive` is structural `.all`).

### 6.2 `WorkspaceEventSource`

Observers on `NSWorkspace.shared.notificationCenter`, removed in `stop()`; `follow` and `resetRegistrations` do nothing.

| Notification | Poke |
|---|---|
| `didWakeNotification` | structural `.all`, `.rebuild`, `resetsListeners` |
| `sessionDidBecomeActiveNotification` | structural `.all`, `.rebuild`, `resetsListeners` |
| `willSleepNotification`, `sessionDidResignActiveNotification` | hint |

## 7. Pure policies

### 7.1 `ReconnectPolicy`

```swift
enum ReconnectReason: Sendable, Equatable, CustomStringConvertible {
    case structural(ReconnectMode), noHardware, deviceSwitched, deviceNotAlive,
         deviceFormatChanged, unknownState, tapChanged, ourObjectsGone,
         stalled(seconds: Double), rateMismatch(measured: Double, expected: Double)
}
enum ReconnectDecision: Sendable, Equatable {
    case keep
    case reconnect(ReconnectMode, ReconnectReason)
}

struct DecisionInput: Sendable {
    var track: Track
    var snapshot: RouteSnapshot
    var built: EngineBuildInfo?
    var epochStale: Bool
    var requestedMode: ReconnectMode          // strongest mode of structural pokes since the last build
    var health: TrackHealthReading
    var rateHistory: [TrackHealthReading]     // oldest first
    var rateGuardTripped: Bool
    var stallBaseNanos: UInt64                // max(recording start, last reconnect completion)
    var nowNanos: UInt64
    var timing: SupervisorTiming
}

enum ReconnectPolicy {
    static func decide(_ input: DecisionInput) -> ReconnectDecision
    static func rateVerdict(history: [TrackHealthReading], timing: SupervisorTiming) -> (ratio: Double, mismatch: Bool)?
}
```

Rules, first match wins (`current` = `snapshot.input` for the mic, `snapshot.output` for the system):

1. `built == nil` → `.reconnect(.rebuild, .noHardware)`
2. `epochStale` → `.reconnect(requestedMode, .structural(requestedMode))`
3. `current == nil` → `.reconnect(.rebuild, .unknownState)`
4. `current.id != built.device.id` or both UIDs readable and different → `.reconnect(.followRoute, .deviceSwitched)`
5. `current.isAlive == false` → `.reconnect(.rebuild, .deviceNotAlive)`
6. nominal rate differs by ≥ 1 Hz (both readable), or `stream` shapes both readable and don't match → `.reconnect(.rebuild, .deviceFormatChanged)`
7. System only: `snapshot.systemObjects == nil || !tapExists || aggregateAlive == false` → `.reconnect(.rebuild, .ourObjectsGone)`; `tapFormat` readable and not matching `built.tapFormat` → `.reconnect(.rebuild, .tapChanged)`
8. `nowNanos − max(health.lastBufferHostNanos ?? 0, stallBaseNanos) > stall` → `.reconnect(.rebuild, .stalled)`
9. `!rateGuardTripped`, `rateVerdict` mismatch → `.reconnect(.rebuild, .rateMismatch)`
10. otherwise `.keep`

An unreadable field (`nil`) is ignored in 4–7 except where stated; rule 3 covers a missing device.

### 7.2 `StatusPolicy`

```swift
struct TrackStatusInput: Sendable {
    var recovery: Recovery?           // see §8
    var health: TrackHealthReading
    var stallBaseNanos: UInt64
}
enum StatusPolicy {
    static func compute(mic: TrackStatusInput, system: TrackStatusInput,
                        nowNanos: UInt64, timing: SupervisorTiming) -> PipelineStatus
}
```

Per track:
- `recovering = recovery != nil`
- `noAudio = recovering ? (recovery.lastAttemptFailed || now − recovery.sinceNanos > noAudioWhileReconnecting)
                         : now − max(lastBuffer ?? 0, stallBase) > stall`
- `silent = !noAudio && !recovering && zeroRunStart != nil && lastBuffer − zeroRunStart ≥ (mic ? silentMic : silentSystem)`

`state = (mic.recovering || system.recovering) ? .reconnecting : .recording`; warnings set from the per-track flags.

## 8. `RouteSupervisor`

```swift
actor RouteSupervisor {
    init(mic: any CaptureEngine, system: any CaptureEngine,
         reader: any RouteSnapshotReader, sources: [any AudioEventSource],
         clock: any SupervisorClock, timing: SupervisorTiming,
         recordingStartNanos: UInt64,
         onStatus: @escaping @Sendable (PipelineStatus) -> Void)
    func start()
    nonisolated func poke(_ poke: Poke)
    func stop() async
    /// Test hook: resolves once the loop is idle (no pending debounce work, no reconnect running).
    func waitUntilIdle() async
}
```

### 8.1 State (actor-isolated)

```swift
struct Recovery: Sendable, Equatable {
    var sinceNanos: UInt64
    var attempts: Int = 0
    var lastAttemptFailed = false
    var nextAttemptNanos: UInt64 = 0          // 0 = now
    var awaitingAudioSinceNanos: UInt64?      // set when an attempt returned; cleared by audio or the grace
}

var epoch: [Track: Int], builtEpoch: [Track: Int]
var requestedMode: [Track: ReconnectMode]     // reset to .followRoute after a successful build
var recovery: [Track: Recovery]
var lastCompletedNanos: [Track: UInt64]       // stall base
var rateHistory: [Track: [TrackHealthReading]]
var rateRebuildsInARow: [Track: Int]; var rateGuardTripped: [Track: Bool]
var pendingSince: UInt64?; var debounceGeneration = 0
var status = PipelineStatus(); var stopping = false
var loopTask, tickTask, debounceTask, backoffTask: Task<Void, Never>?
let events: AsyncStream<Event>; let continuation: AsyncStream<Event>.Continuation
enum Event { case poke(Poke), tick, debounceElapsed(Int), backoffElapsed }
```

### 8.2 Loop

- `start()`: `sources.forEach { $0.start(poke: { [weak self] in self?.poke($0) }) }`; `follow(currentTargets())`; `loopTask = Task { for await e in events { await handle(e) } }`; `tickTask` = `while true { try await clock.sleep(for: timing.tick); continuation.yield(.tick) }`.
- `poke(_:)` (nonisolated): `continuation.yield(.poke(p))` (no-op after `finish()`).
- `handle(.poke(p))`: log; for each track in `p.structural`: `epoch += 1`, `requestedMode = max(requestedMode, p.mode)`; if `p.resetsListeners` → `sources.forEach { $0.resetRegistrations() }`; every recovering track gets `nextAttemptNanos = 0` (a change ends the backoff wait); arm the debounce: `pendingSince = pendingSince ?? now`; `deadline = min(now + debounce, pendingSince + maxDebounce)`; replace `debounceTask` with a sleep to the deadline that yields `.debounceElapsed(++debounceGeneration)`.
- `handle(.debounceElapsed(g))`: if `g == debounceGeneration` → `pendingSince = nil`; `await check()`.
- `handle(.tick)`: if `pendingSince == nil` → `await check()` (a pending debounce will check soon; ticks never act mid-flap).
- `handle(.backoffElapsed)`: `await check()`.

### 8.3 `check()`

```
guard !stopping
for track in [.system, .mic]:                      // system first: fast; mic may wait up to 3 s
    guard !stopping
    let engine = engine(for: track)
    let snapshot = reader.read(tap: system.buildInfo?.tap, aggregate: system.buildInfo?.aggregate)
    let reading = engine.healthProbe.reading()
    appendRateHistory(track, reading)
    if var r = recovery[track]:
        if let since = r.awaitingAudioSinceNanos:
            if (reading.lastBufferHostNanos ?? 0) > since { recovered(track); continue }          // audio is back
            if epoch[track] == builtEpoch[track] && now − since ≤ stall { continue }               // still in grace
            if epoch[track] == builtEpoch[track] { fail(track, "no audio after reconnect"); continue }
        else if now < r.nextAttemptNanos { continue }                                              // backing off
        await attempt(track, mode: max(requestedMode[track], .rebuild), reason: "retry \(r.attempts + 1)")
        continue
    let decision = ReconnectPolicy.decide(input(track, snapshot, reading))
    log the decision (keep only when something changed since the last log for that track, to avoid 1 Hz noise)
    if case .reconnect(let mode, let reason) = decision:
        if case .rateMismatch = reason { rateRebuildsInARow[track] += 1; if it exceeds rateLoopLimit { rateGuardTripped[track] = true; log .error; continue } }
        else if reason is not .stalled { rateRebuildsInARow[track] = 0; rateGuardTripped[track] = false }
        await attempt(track, mode: mode, reason: reason.description)
sources.forEach { $0.follow(currentTargets()) }
publishStatus()
scheduleBackoffWake()                             // earliest nextAttemptNanos in the future, if any
```

`attempt(track, mode, reason)`:
```
let epochAtStart = epoch[track]
recovery[track] = recovery[track] ?? Recovery(sinceNanos: now)
publishStatus()                                   // .reconnecting shows at once
log "Reconnect <track> start: mode=…, reason=…, attempt=…"
let started = now
do {
    try await engine.reconnect(mode)
    guard !stopping else { return }
    builtEpoch[track] = epochAtStart; requestedMode[track] = .followRoute
    lastCompletedNanos[track] = now; rateHistory[track] = []
    engine.healthProbe.markReconnected()
    recovery[track]!.awaitingAudioSinceNanos = now; recovery[track]!.lastAttemptFailed = false
    log "Reconnect <track> returned in …s; waiting for audio"
} catch {
    guard !stopping else { return }
    fail(track, error.localizedDescription)
}
publishStatus()
```

`fail(track, why)`: `attempts += 1`, `lastAttemptFailed = true`, `awaitingAudioSinceNanos = nil`, `nextAttemptNanos = now + backoff(attempts)` where `backoff(n) = min(backoffInitial × 2^(n−1), backoffMax)`; log `.error`.

`recovered(track)`: `recovery[track] = nil`; log "Reconnect <track> recovered after …s, … attempt(s)".

A rate-triggered reconnect that recovers clears `rateRebuildsInARow` only after a later full rate window shows no mismatch (checked in the decision step: a qualifying window with no mismatch resets the count).

### 8.4 Status publication

`publishStatus()` computes `StatusPolicy.compute(...)`; if it differs from `status`, stores it, logs warnings raised/cleared, and calls `onStatus(status)`. Also runs at every check (1 s), so time-based warnings (`silent*`, `no*Audio` after 5 s) appear within a second.

### 8.5 Stop

```
func stop() async {
    stopping = true
    continuation.finish()
    tickTask?.cancel(); debounceTask?.cancel(); backoffTask?.cancel()
    loopTask?.cancel()           // cancels an in-flight engine.reconnect (system: settle sleep throws; mic: wait ends, no rebuild — #7b48e143)
    await loopTask?.value        // waits for it to return (as #123's stopRouteChangeListener did)
    sources.forEach { $0.stop() }
    status = PipelineStatus(); onStatus(status)
}
```

`stop()` must not await anything else. A poke after `stop()` is dropped by the finished continuation.

### 8.6 Targets

`currentTargets()` = `WatchTargets(input: snapshot.input?.id, output: snapshot.output?.id, tap: system.buildInfo?.tap, aggregate: system.buildInfo?.aggregate)` from the last snapshot read.

## 9. AudioRecorder integration

- New stored properties: `supervisorEnvironment`, `supervisor: RouteSupervisor?`, `statusBox: StatusBox` (`final class StatusBox: Sendable { Mutex<PipelineStatus> }`).
- `start()`, after `lifecycle = .recording` and `startStateTimer()`: wire each engine's `setOnNeedsReconnect { [weak self] reason in Task { await self?.supervisor?.poke(.hint(reason)) } }` (the closure must not capture the supervisor before it exists); create the supervisor with `onStatus: { [statusBox, weak self] s in statusBox.set(s); Task { await self?.emitState() } }`; `await supervisor.start()`.
- `currentState` adds `state: statusBox.get().state, warnings: isRecording ? statusBox.get().warnings : []`.
- `stop()`: replace `await stopRouteChangeListener()` with `await supervisor?.stop(); supervisor = nil`. Everything after is unchanged.
- `audioMayHaveChanged(reason:)`: `guard isRecording; supervisor?.poke(.hint(reason))`.
- `forceReconnect(_ tracks:, reason:)`: `guard isRecording; supervisor?.poke(Poke(reason: reason, structural: tracks, mode: .rebuild, resetsListeners: false))`.
- `static func live(encoder:)`: `supervisorEnvironment: .live`, where `.live` = `LiveRouteSnapshotReader()`, `[CoreAudioEventSource(), WorkspaceEventSource()]`, `HostSupervisorClock()`, `.default`.

## 10. Logging (category `Supervisor`)

Exact message prefixes, so `hardware_debugging_workflow.md` can grep them:

| Event | Message |
|---|---|
| poke | `Poke: <reason> structural=<tracks> mode=<mode>` |
| check decision | `Check <track>: <keep|reconnect> (<reason>) — <changed fields>` |
| attempt | `Reconnect <track> start: mode=<m> reason=<r> attempt=<n>` |
| returned | `Reconnect <track> returned in <s>s; waiting for audio` |
| recovered | `Reconnect <track> recovered after <s>s, <n> attempt(s)` |
| failure (.error) | `Reconnect <track> failed (attempt <n>): <error>; next in <s>s` |
| rate | `Rate <track>: measured <ratio> of <rate> Hz over <s>s` (after every reconnect's first full window, and on mismatch) |
| rate guard (.error) | `Rate <track>: mismatch persists after <n> rebuilds; no more rate-triggered reconnects` |
| status | `Status: <state> warnings=[…] (raised …, cleared …)` |
| listeners | `Listener registered|removed|failed: <object>/<selector>/<scope>` (failed at .error) |

## 11. Tests (Phase 1, `Tests/AudioCaptureTests/Supervisor/`)

Fakes (`Tests/AudioCaptureTests/Fakes/`): `ManualSupervisorClock`, `FakeSnapshotReader` (settable `RouteSnapshot`, counts reads), `FakeEventSource` (records `follow` targets, `resetRegistrations`/`stop` counts, `fire(_ poke)`), `FakeCaptureEngine` extended (settable `buildInfo`, `reconnect(_:)` records the mode, a real `TrackHealthProbe` the test feeds through a `feed(hostNanos:frames:rate:zeros:)` helper, scripted outcomes: succeed / throw N times / hang until released).

- `TrackHealthProbeTests`: segment continues across a 5 ms late buffer; new segment on a 150 ms gap and on time going backwards; `segmentAudioNanos` at 48 kHz; zero run starts/clears; `markReconnected`; zero `assumedRate` ignored.
- `RateCheckTests`: no verdict under 5 s; ratio 1.0 → no mismatch; 0.1% drift → none; 48 vs 44.1 / 24 / 16 kHz → mismatch; window crossing a segment change → no verdict; bursty delivery (buffers in pairs) → none.
- `ReconnectPolicyTests`: one case per rule in §7.1 for each track, plus precedence (epoch stale beats stalled; device switch beats format), unreadable fields ignored, mic ignores output changes, system ignores input changes.
- `StatusPolicyTests`: every row of functional spec §7's table, including: reconnecting ≤ 5 s → no `no*Audio`; > 5 s → set; failed attempt → set at once; non-zero quiet audio never `silent*`; silent thresholds 5 s / 10 s; both tracks at once; `state` stays `.reconnecting` through backoff.
- `RouteSupervisorTests`:
  - flap: 4 structural pokes in 2 s → exactly one reconnect per affected track, after the debounce;
  - debounce cap: pokes every 200 ms for 5 s → a check by 2 s;
  - tick does not check while a debounce is pending;
  - structural poke during a reconnect → a second reconnect after it;
  - plain hint with nothing changed → no reconnect;
  - mode: default-input poke → `.followRoute`; coreaudiod/wake/force → `.rebuild`;
  - `resetsListeners` → `resetRegistrations` on every source, then `follow`;
  - follow targets update after the default output changes;
  - failure ×10 then success → 11 attempts, backoff sequence 0.3, 0.6, 1.2 … capped at 30 s; other track keeps checking;
  - a poke during backoff → immediate attempt;
  - reconnect returns but no audio within 3 s → counted as failed;
  - rate mismatch persisting → 2 rebuilds then guard, `.error` logged once; a reconnect for another reason re-arms it;
  - stop during: debounce wait, backoff wait, a hanging reconnect (stop returns after the fake is released, which it is because cancellation is observed), the grace period → no reconnect after stop, every source stopped once, status reset;
  - poke after stop → ignored;
  - status callback fires on change only.
