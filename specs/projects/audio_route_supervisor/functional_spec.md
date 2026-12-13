---
status: complete
---

# Functional Spec: Audio Route Supervisor

## 1. Goal

Recording must survive anything macOS does to audio during a meeting, without us adding a new listener each time we discover a new event. Today every recovery path is triggered by a specific event (`DefaultOutputDevice`, `DefaultInputDevice`, `AVAudioEngineConfigurationChange`), and each new missed event became its own PR (#94, #129, #109/#157), each with its own listener lifecycle, retry loop and race with `stop()` (#123, #130).

This project replaces event-driven reconnects with one **supervisor** that, while recording, repeatedly reads the current audio state, compares it with what each capture engine was built for and how each engine is doing, and reconnects only what needs it. Events become hints that make it look sooner.

### Principles

1. **Read state; don't interpret events.** A notification never decides what to rebuild. It only wakes the supervisor.
2. **Anyone in the package can poke.** Listeners, the timer, the engines and the Force Reconnect button all use one internal `poke`. Pokes are cheap, idempotent and carry only a reason for logging.
3. **No fewer reconnects than today.** The events that reconnect an engine today (default input or output changed) still always reconnect it (a *structural* poke). The only reductions: pokes closer together than the debounce collapse into one reconnect, and a default-device poke that arrives while that engine's reconnect is in progress is served by that reconnect (§6.1).
4. **Never give up while recording.** A track that can't be recovered keeps retrying until `stop()`, and is reported.
5. **Engines own the how; the supervisor owns whether and when.** Mic restart-in-place vs. rebuild, tap rebuild, format conversion and gap fill stay in the engines, unchanged.
6. **Failures are visible.** The recorder publishes a pipeline state and a set of warnings that the UI can show.
7. **Small.** Three listeners, a 1 s check and a buffer-flow watchdog. Anything else that could break capture is caught by the check or the watchdog, not by a dedicated listener.

## 2. Scope

### In scope

- `Packages/AudioCapture`: the supervisor, the route snapshot, engine health, the status API, and moving all existing capture-recovery triggers onto the supervisor.
- `CaptureState` gains `state` and `warnings` (additive).
- Unit tests: new tests, plus every existing capture test carried over (adapted where the API changes).
- ManualTestApp: extend the Audio Capture script and tab.
- A final UI phase that shows the status in the app.

### Out of scope

- **Meeting detection.** `AudioActivityMonitor`, `LiveProcessActivitySource`, `MeetingDetector`, auto-stop and their coreaudiod-restart recovery (#145/#151, #147) are not changed. Capture never reads the process list. `CoreAudioHelpers` changes are **additive only**, so the detection code paths and the `md_*` manual tests are unaffected.
- Changing how engines recover (VPIO behaviour, restart-in-place, the tap recipe, the file format, gap-fill math). Ported as-is.
- Removing voice processing (#118, #66), mic device selection (#116), echo or ducking quality.
- Pausing recording during sleep (see §6.4).
- Dedicated handling for sleep/wake, user switching, per-device or per-stream property changes: covered by the 1 s check and the watchdog.
- A delivered-rate check (frames vs. host time): not built. If hardware ever shows a stream delivering at a rate other than its reported format, add it then.

## 3. Concepts

| Term | Meaning |
|---|---|
| **Poke** | A request to re-check. Has a `reason` (string, for logs). Never carries device data. |
| **Structural poke** | A poke that marks one or both engines out of date regardless of the snapshot (bumps that engine's epoch). Only: default input/output changed, coreaudiod restarted, Force Reconnect. |
| **Route snapshot** | The audio state relevant to capture, read fresh by the supervisor (§4.2). |
| **builtFor** | The snapshot fields an engine was (re)built against, recorded by the engine at build time. |
| **Epoch** | A per-engine counter. Structural pokes bump it, except a follow-route poke that arrived while that engine's reconnect was in progress (§6.1). An engine built at an older epoch is out of date. |
| **Health** | Per-engine buffer-flow facts: time of the last buffer, and whether recent audio was exact zeros (§4.3). |

## 4. Behaviour

### 4.1 Supervisor lifecycle

- Created by `AudioRecorder.start()` after both engines are running and the alignment anchor is set. Ends in `stop()`.
- Exists only while recording. Nothing runs between recordings.
- All decisions and reconnects run on one serial context (an actor). One reconnect at a time across both engines.

### 4.2 The check

Triggered by any poke (after a **300 ms** debounce; further pokes restart the wait) and by a **1 s tick** (skipped while a debounce is pending).

1. **Read the snapshot:**
   - default input device: object ID, nominal rate;
   - default output device: object ID, nominal rate;
   - the system tap's format (rate, channels).
   A read that fails is ignored for that check (no reconnect on unreadable data; real breakage shows up as a stall).
2. **Decide per engine** (§4.4). Reconnect the engines that need it, one at a time, system first (the system reconnect is fast; the mic reconnect may wait up to 3 s for voice processing).
3. **Update status** (§7).
4. **Log** the decision (§9).

### 4.3 Health (the watchdog)

Each engine's writer thread records, per buffer: the buffer's host time, and whether every sample in it was exactly 0.0. Real-time threads are unchanged.

| Condition | Rule | Effect |
|---|---|---|
| **Stalled** | No buffer for **3 s** while the engine should be capturing (counted from the later of the last buffer and the last reconnect) | Reconnect (rebuild); `no_*_audio` warning |
| **Silent** | Exact zeros for **5 s** (mic) or **10 s** (system) | `silent_*_audio` warning only; never reconnects |

### 4.4 Reconnect decision

First match wins, per engine:

1. The engine has no hardware built (a previous attempt failed) → reconnect (rebuild).
2. Its epoch is stale (structural poke) → reconnect, with the mode the poke asked for (§5).
3. Default device object ID differs from `builtFor` (input for the mic, output for the system) → reconnect (follow route).
4. Default device nominal rate differs from `builtFor` by ≥ 1 Hz → reconnect (rebuild).
5. System only: tap format (rate or channels) differs from `builtFor` → reconnect (rebuild).
6. Stalled → reconnect (rebuild).
7. Otherwise keep.

An output-device change alone does **not** reconnect the mic (as today; voice processing follows the default device itself).

Reconnect modes:
- **Follow route** is today's `reconnect()` exactly: the mic may keep a current engine (`MicReconnectPolicy`) and waits up to 3 s for voice processing to restart the graph in place (#129).
- **Rebuild** never keeps the mic engine, but still waits up to 3 s for a voice-processing restart before rebuilding (so voice processing is never disabled mid-reconfiguration, #124). For the system engine both modes are the same.

A track counts as recovering from its first attempt until **audio actually flows again**. An attempt that returns but delivers no buffer within 3 s counts as failed. If audio from that attempt's graph then arrives late, during the wait before the retry, the track is recovered and the retry does not run.

### 4.5 Retries

- A failed attempt is retried after **0.3 s**, again after **0.3 s** (today's two fast retries), then every **2 s**, forever, until it succeeds or `stop()`.
- A new poke during the wait triggers an immediate attempt.
- While a track is failing, the other track keeps recording; its own checks continue.
- Gap fill is unchanged: when audio resumes, the engine writes silence for the gap so the tracks stay aligned.

### 4.6 Engine-internal recovery stays

The mic engine's `AVAudioEngineConfigurationChange` handling (startup restart #94, restart-in-place #129) stays inside the engine. If that recovery fails, the engine releases its hardware **but keeps the recording file open** and pokes the supervisor, which retries. (Today a failed mic recovery ends the mic track.)

### 4.7 Stop

`stop()` is the only place that ends the supervisor:

1. Stop accepting pokes; cancel the tick, the debounce and any retry wait.
2. Cancel and wait for a reconnect in progress (as today: a cancelled mic reconnect does not rebuild).
3. Remove the listeners.
4. Stop the engines and close the files (unchanged).

A debounce or retry wait never delays `stop()`.

## 5. Signals

| Signal | Source | Poke |
|---|---|---|
| Default output device changed | `kAudioHardwarePropertyDefaultOutputDevice` listener | structural, system, follow route |
| Default input device changed | `kAudioHardwarePropertyDefaultInputDevice` listener | structural, mic, follow route |
| coreaudiod restarted | `kAudioHardwarePropertyServiceRestarted` listener | structural, both, rebuild; the three listeners are registered again |
| Mic recovery failed | engine callback (§4.6) | plain |
| Force Reconnect | `AudioRecorder.forceReconnect(reason:)` (ManualTestApp button) | structural, both, rebuild |
| Tick | 1 s timer | check |

Everything else (rate or format changes on the same device, a device dying, our tap or aggregate disappearing, sleep/wake, user switching) is caught by the tick's snapshot comparison or the stall watchdog. A listener that fails to register is logged and retried at the next check.

## 6. Edge cases

### 6.1 Flaps
AirPods removal can move the default input AirPods → built-in → AirPods → built-in within about 2 s (recorded: input changes at +0, +0.88 and +1.95 s). The changes are further apart than the 300 ms debounce, so the debounce alone does not collapse them. Two rules keep a flap to **no more reconnects per engine than main** (which reconnects once per default-device change):

- A follow-route structural poke (default input or output changed) that arrives while that engine's reconnect is in progress does not bump the epoch: that reconnect serves it. The next check still compares the default device with what the engine was built for (§4.4 rule 3), so a change the reconnect missed is followed then. Rebuild pokes (coreaudiod restart, Force Reconnect) always bump the epoch.
- Pokes closer together than the debounce collapse into one check.

Result for the recorded flap: the mic gets **one** reconnect when its reconnect spans the flap (voice processing configures for 0.7–2.4 s, waited for up to 3 s), and otherwise one per settled change, as on main. The system engine reconnects fast and first, so for an output flap on the same timings it typically gets **two** (main: three).

### 6.2 Our own changes
`ensureOutputRateMatchesInput` changes the output device's rate during a mic build. The system engine sees a nominal-rate difference at the next check and reconnects once.

### 6.3 coreaudiod restart
All objects and listeners are gone. The structural poke reconnects both engines and the listeners are registered again. If the notification itself is missed, the watchdog catches the stopped buffers within 3 s.

### 6.4 Sleep and wake
Recording continues across sleep (no pause). After wake, the check sees any changed device, and the watchdog catches stopped buffers. The host clock does not advance during sleep, so a sleep never looks like a stall, and the tracks stay aligned with each other but are shorter than wall-clock time by the sleep. Accepted.

### 6.5 Fast user switching
While the session is inactive, buffers stop: `no_*_audio` is raised and retries continue every 2 s until the hardware is back.

### 6.6 Stop during anything
Stop during the debounce, a retry wait, a reconnect, or a listener callback: stop wins, nothing is rebuilt afterwards, no listener is left registered, and stop returns promptly (§4.7).

### 6.7 Pokes before start or after stop
Ignored, no error.

## 7. Status API

`CaptureState` (already emitted by `AudioRecorder.stateStream()`) gains two fields:

```swift
public enum PipelineState: Sendable, Equatable {
    case recording      // both tracks capturing normally
    case reconnecting   // at least one track is being recovered (including backoff between attempts)
}

public struct CaptureWarnings: OptionSet, Sendable, Equatable {
    public static let noMicAudio        // mic: no buffers arriving; recovering
    public static let noSystemAudio     // system: no buffers arriving; recovering
    public static let silentMicAudio    // mic: buffers are exact zeros
    public static let silentSystemAudio // system: buffers are exact zeros (informational)
}

public let state: PipelineState
public let warnings: CaptureWarnings
```

Each track reports on its own bits; both tracks can warn at once.

| Warning | Raised | Cleared |
|---|---|---|
| `noMicAudio` / `noSystemAudio` | That track has had no callbacks for 3 s (stalled, §4.3); or its recovery started from a stall or with no audio for 3 s (raised at once, at the check that finds it); or recovery has run for more than **5 s** since its first attempt started, whether or not that attempt has returned; or any attempt in the recovery failed (it then stays raised until audio returns, even while a later attempt waits for audio). **Not** raised during an ordinary switch (recovery that gets audio back within 5 s of its first attempt, with no failed attempt) | The first callback after recovery |
| `silentMicAudio` | Mic exact zeros for 5 s | The first non-zero sample |
| `silentSystemAudio` | System exact zeros for 10 s. Informational: also true whenever nothing is playing (before the call starts, everyone on the far end muted) | The first non-zero sample |

"Silent" means **exact digital zeros (0.0)**, not quiet. A quiet room or a quiet meeting still has a noise floor and never trips it: a real mic always delivers some noise, and an app playing a quiet call delivers small non-zero samples. Exact zeros mean nothing is being delivered at all: for the system track, no app is playing audio (or the tap is broken); for the mic, it is muted, revoked or broken.

`state` is `.reconnecting` from the first reconnect attempt until the track is recovered, **including backoff between failed attempts**, so it doesn't flicker between attempts. There is no separate error or disconnected state: recording never gives up (§4.5), so there is no terminal failure. A long outage is `.reconnecting` plus a `no_*_audio` warning, which tells the UI which track is affected. The UI derives "short, expected switch" (reconnecting, no warning) from "a track is down" (a `no_*_audio` warning). When not recording (`CaptureState.idle`), `warnings` is empty and `state` carries no meaning.

Status is recomputed at every check (at least once a second) and around each attempt. It is not republished while an attempt is in flight (a mic reconnect that waits out voice processing and then rebuilds can take about 5–9 s), so a time-based change during an attempt appears when the attempt returns.

The exact field names and the idle representation are architecture decisions; the semantics above are fixed.

## 8. Public API additions

```swift
// AudioRecorder
public func forceReconnect(reason: String)   // structural poke for both tracks; no-op unless recording
```

Existing public API (`start`, `stop`, `stateStream`, permissions, probe, `live()`) is unchanged.

## 9. Logging

Subsystem `net.scosman.biscotti.audiocapture`, new category `Supervisor`, at `.notice` so they persist (failures at `.error`):

- each poke (reason, structural or not);
- each check where something changed: the snapshot fields that differ from `builtFor`, health conditions, and the decision per engine;
- reconnect start, result, duration; retry schedule;
- warning raised or cleared;
- listener registration, including failures.

## 10. What is replaced, kept and removed

| Today | After |
|---|---|
| `LiveDeviceChangeProvider` (two default-device listeners) | Replaced by the supervisor's three listeners (§5) |
| `DeviceChangeProvider` / `DeviceChangeEvent` test seam | Replaced by injectable seams for the snapshot reader, the listener source and the clock |
| `AudioRecorder.handleDeviceChange`, `reconnectSystemEngineWithRetry`, `reconnectMicEngineWithRetry` (3 attempts, then give up) | Replaced by the supervisor's decision and retry loop (never gives up) |
| `CaptureEngine.reconnect()` on both engines, `MicReconnectPolicy`, restart-in-place, `SystemFormatConverter`, gap fill, `teardownLock` | **Kept unchanged** |
| Engines | Gain: `builtFor` (recorded at build) and a small health probe; the mic keeps its file after a failed rebuild |
| #157, #109 | Closed as superseded once this lands |

## 11. Constraints

- macOS 15+, Swift 6 strict concurrency, the existing package boundaries.
- Real-time threads (IOProc, mic tap) are unchanged; health is recorded on the writer threads.
- No Core Audio calls while holding a lock.
- Listener removal uses the stored listener block (the #151 fix); new helpers are added next to the existing ones.
- No runtime switch back to the old event-driven path. Before/after hardware comparisons use a build of `main`.
- Known cost vs. main: the 300 ms debounce adds up to 0.3 s to the system-track gap on a single device switch. A flap never causes more reconnects per engine than main (§6.1).

## 12. Testing plan

### 12.1 What could break, and how it's covered

| Risk | Unit test | Manual test |
|---|---|---|
| Track alignment after reconnects (gap fill) | Real AAC files through the real 48 → 24 kHz path: supervisor-driven reconnects, decoded mic − system within 0.1 s | Route-change scenarios, measured with `aac_track_report.py` |
| Gap fill on silence: no false fills during normal or silent capture | Exact-zero input for 30 s: no gap fill, no warnings except `silent_*` | Plain 5-minute recording: no gap fills, tracks within 0.1 s |
| Flaps cause extra reconnects | AirPods-removal replay (+0, +0.88, +1.95 s): no more reconnects per engine than main; one mic reconnect when its reconnect spans the flap; a change missed by a served reconnect is still followed | AirPods in and out ×3 |
| A reconnect is lost compared with today | Every default-device change still reconnects the affected engine | — |
| Stop hangs or rebuilds after stop | Stop during debounce, retry wait, system reconnect, mic voice-processing wait | Bluetooth off then Stop within 1–2 s ×3 |
| Give-up regressions | Reconnect failing 10 times, then succeeding; retry schedule 0.3, 0.3, 2, 2…; the other track unaffected | — |
| Mic failure ends the track (main's behaviour) | Failed mic rebuild keeps the file; a later attempt records into it | — |
| False stall during silence or a reconnect | Silence (exact zeros, buffers flowing) never stalls; no `no_*_audio` inside an ordinary switch | — |
| Same-device rate or format change (#88) | Nominal-rate and tap-format differences reconnect the system engine | Change the output's format in Audio MIDI Setup mid-recording |
| coreaudiod restart | Structural poke reconnects both and re-registers listeners; without the poke, the watchdog does | `sudo killall coreaudiod` mid-recording |
| Sleep/wake | (watchdog and snapshot cases above) | Close the lid for 30 s mid-recording |
| Our own rate change (`ensureOutputRateMatchesInput`) | One system reconnect | — |
| Listener leaks | Every listener added is removed at stop and re-added once after a restart (fake counts) | — |
| Status correctness | Each warning's raise and clear rules (§7); `.reconnecting` through retries; quiet (non-zero) audio never `silent_*` | Status shown live in ManualTestApp |

### 12.2 Carrying over existing tests

Every existing `AudioCapture` test keeps passing. Tests that use the device-change seam (`RouteChangeTests`, parts of `AudioRecorderTests`) are adapted to the new seams with the same scenarios and assertions; none is deleted without a replacement covering the same case. Phase 3 includes an audit table mapping every old test to where it lives now.

### 12.3 Manual tests

Extend the existing Audio Capture script (no new script, no rewrite). All existing `ac_*` steps stay. Seven new recordable steps:

- `ac_plain_baseline`: 5-minute recording, no device changes: no reconnects, no gap fills, tracks within 0.1 s (about two 24 kHz AAC frames plus rounding).
- `ac_output_format_change`: change the default output's format in Audio MIDI Setup (48 ↔ 44.1 kHz) mid-recording; the system track continues at the right speed.
- `ac_output_format_check`: the measurements and log lines for the previous step.
- `ac_airpods_flap`: AirPods in and out ×3; per track, reconnects for a device change (reasons `structural poke`, `structural poke while waiting for audio`, `default device switched`) are no more than that track's default-device pokes (`Poke: default input|output changed`), as on main; reconnects for `device rate changed`, `tap format changed`, a stall, `no hardware built` or a retry are specified behaviour, do not count, and are noted separately; mic gaps no worse than #129's numbers.
- `ac_coreaudiod_restart_capture`: `sudo killall coreaudiod` mid-recording; both tracks recover.
- `ac_sleep_wake`: close the lid for 30 s mid-recording; both tracks recover.
- `ac_status_warnings`: mute the input, unplug the only USB mic, stop all playback; the expected state and warnings appear and clear.

ManualTestApp: a one-line live status (state and warnings) on the Audio Capture tab and a Force Reconnect button. If the script later needs an overhaul, it is done in two steps: first old and new steps together, then removing the old ones.

The staleness rule applies: every `ac_*` step whose behaviour can change is reset to `not-run`. `md_*` steps are not reset (meeting detection is untouched).

## 13. Phasing (detailed in the implementation plan)

1. **Core:** the supervisor, snapshot, health probe, epochs and status, with unit tests against fakes. Not yet wired to live recording.
2. **Port:** engine changes, live listeners and snapshot reader, wire into `AudioRecorder`, remove the old route-change path.
3. **Tests:** carry over and adapt every existing test, with the audit table; the remaining risk tests from §12.1.
4. **Manual Test App:** the new steps, live status, Force Reconnect; reset affected `ac_*` steps.
5. **UI:** chips, sidebar note and menu bar text (`ui_design.md`).
