---
status: complete
---

# Functional Spec: Audio Route Supervisor

## 1. Goal

Recording must survive anything macOS does to audio during a meeting, without us adding a new listener each time we discover a new event. Today every recovery path is triggered by a specific event (`DefaultOutputDevice`, `DefaultInputDevice`, `AVAudioEngineConfigurationChange`), and each new missed event became its own PR (#94, #129, #109/#157), each with its own listener lifecycle, retry loop and race with `stop()` (#123, #130).

This project replaces event-driven reconnects with one **supervisor** that, while recording, repeatedly reads the current audio state, compares it with what each capture engine was built for and how each engine is doing, and reconnects only what needs it. Events become hints that make it look sooner.

### Principles

1. **Read state; don't interpret events.** A notification never decides what to rebuild. It only wakes the supervisor.
2. **Anyone can poke.** Any code may say "audio may have changed". Pokes are cheap, idempotent and carry only a reason for logging.
3. **No fewer reconnects than today.** Every event that reconnects an engine today still reconnects it (a *structural* event). The only reduction is collapsing flaps into one reconnect after the state settles. Removing a structural reconnect later needs hardware evidence.
4. **Never give up while recording.** A track that can't be recovered keeps retrying with backoff until `stop()`, and is reported.
5. **Engines own the how; the supervisor owns whether and when.** Mic restart-in-place vs. rebuild, tap rebuild, format conversion and gap fill stay in the engines, unchanged.
6. **Failures are visible.** The recorder publishes a pipeline state and a set of warnings that the UI can show.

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

## 3. Concepts

| Term | Meaning |
|---|---|
| **Poke** | A request to re-check. Has a `reason` (string, for logs). Never carries device data. |
| **Structural poke** | A poke that marks one or both engines out of date regardless of the snapshot (bumps that engine's epoch). Used for events whose meaning is "what you built on may be gone" (§5). |
| **Route snapshot** | The audio state relevant to capture, read fresh by the supervisor (§4.2). |
| **builtFor** | The snapshot fields and epoch an engine was (re)built against, recorded at build time. |
| **Epoch** | A per-engine counter. Structural pokes bump it. An engine whose `builtFor.epoch` is older than the current epoch is out of date. |
| **Health** | Per-engine buffer-flow facts: time of last callback, measured delivery rate, whether recent audio was exact zeros (§4.3). |

## 4. Behaviour

### 4.1 Supervisor lifecycle

- Created by `AudioRecorder.start()` after both engines are running and the alignment anchor is set. Ends in `stop()`.
- Exists only while recording. Nothing runs between recordings.
- All decisions and reconnects run on one serial context (an actor). One reconnect at a time across both engines.

### 4.2 The check

Triggered by any poke, and by a **1 s tick**.

1. **Debounce:** wait **300 ms** after the latest poke (further pokes restart the wait, up to a **2 s** maximum delay, so a stream of pokes can't starve the check). The tick does not debounce.
2. **Read the snapshot:**
   - default input device: object ID, UID, alive, nominal rate, input stream format (rate, channels);
   - default output device: object ID, UID, alive, nominal rate, output stream format;
   - system tap: format (rate, channels), whether the tap and the aggregate device objects still exist;
   - epochs for mic and system.
   Any read that fails is recorded as "unknown". Unknown counts as a mismatch only for the engine it belongs to.
3. **Decide per engine** (§4.4). Reconnect the engines that need it, one at a time, system first (the system reconnect is fast and the mic reconnect may wait up to 3 s for voice processing).
4. **Update status** (§7).
5. **Log** the decision (§9).

### 4.3 Health

Each engine reports, cheaply and without locks on the real-time thread:

- **Last callback time** (host clock).
- **Delivery rate:** frames received ÷ host seconds elapsed over a **5 s** sliding window, measured from buffer timestamps. Windows that span a reconnect are discarded.
- **Silence:** whether every sample since a given time was exactly 0.0.

Derived conditions:

| Condition | Rule | Effect |
|---|---|---|
| **Stalled** | No callback for **3 s** while the engine should be capturing (not mid-reconnect) | Reconnect; `no_*_audio` warning |
| **Rate mismatch** | Measured rate differs from the rate the engine is using by more than **±5%** over a full window | Reconnect (re-reads the format); logged with the measured and expected rates. **Loop guard:** after 2 consecutive rate-triggered reconnects that leave the mismatch in place, rate mismatches stop triggering reconnects for that engine until its next reconnect for another reason; logged at `.error`, and recording continues |
| **Silent** | Exact zeros for **10 s** (system) or **5 s** (mic) | `silent_*_audio` warning only; never reconnects |

Rationale for the rate check: real mismatches are ≥8% (48 vs 44.1 kHz) and up to 67% (48 vs 16 kHz); clock drift between hardware is far below 0.1%. It catches the "buffers flow but at the wrong rate" case (#88, #157's open question) that no notification reports, and the log line answers that open hardware question directly.

### 4.4 Reconnect decision

**System engine** is reconnected if any of:

- its epoch is stale (structural poke);
- default output device object ID or UID differs from `builtFor`;
- default output device is not alive;
- default output nominal rate or stream format differs from `builtFor`;
- tap format differs from `builtFor` (rate or channel count);
- the tap or aggregate device object no longer exists;
- stalled, or rate mismatch.

**Mic engine** is reconnected if any of:

- its epoch is stale (structural poke);
- default input device object ID or UID differs from `builtFor`;
- default input device is not alive;
- default input nominal rate or stream format differs from `builtFor`;
- stalled, or rate mismatch.

An output-device change alone does **not** reconnect the mic (as today; voice processing follows the default device itself). The mic's `reconnect()` keeps its current behaviour: `MicReconnectPolicy` may keep, await, or rebuild, and it waits for the voice-processing configuration-change path to restart the graph in place (#129).

Object IDs are compared, not just UIDs: a device can be destroyed and recreated under the same UID during a route change (`phase9_validation_findings.md` §2).

### 4.5 Retries

- A failed reconnect is retried with backoff: 0.3 s, 0.6 s, 1.2 s, … capped at **30 s**, forever, until it succeeds or `stop()`.
- A new poke or a changed snapshot during backoff triggers an immediate attempt (and resets the backoff).
- While a track is failing, the other track keeps recording; its own checks continue.
- Gap fill is unchanged: when audio resumes, the engine writes silence for the gap so the tracks stay aligned.

### 4.6 Engine-internal recovery stays

The mic engine's `AVAudioEngineConfigurationChange` handling (startup restart #94, restart-in-place #129) stays inside the engine. It also pokes the supervisor (non-structural) so the supervisor re-checks after the engine has recovered.

### 4.7 Stop

`stop()` is the only place that ends the supervisor:

1. Stop accepting pokes; cancel the tick, debounce and any backoff wait.
2. Wait for a reconnect in progress to finish (as #123 does today).
3. Remove every listener.
4. Stop the engines and close the files (unchanged).

`stop()` must return within about 1 s of a reconnect finishing; a debounce or backoff wait must never delay it.

## 5. Signals

Every signal is a poke. **S** = structural (bumps an epoch). Listeners are registered by the supervisor while recording only.

| Signal | Source | Kind | Epoch bumped |
|---|---|---|---|
| Default output device changed | `kAudioHardwarePropertyDefaultOutputDevice` | **S** | system |
| Default input device changed | `kAudioHardwarePropertyDefaultInputDevice` | **S** | mic |
| Device list changed | `kAudioHardwarePropertyDevices` | poke | — |
| coreaudiod restarted | `kAudioHardwarePropertyServiceRestarted` | **S** | both |
| Nominal rate changed (current default input and output) | `kAudioDevicePropertyNominalSampleRate` | poke | — |
| Stream layout or format changed (current defaults) | `kAudioDevicePropertyStreams`, `kAudioDevicePropertyStreamConfiguration`, the stream objects' `kAudioStreamPropertyVirtualFormat` | poke | — |
| Device died (current defaults) | `kAudioDevicePropertyDeviceIsAlive` | **S** | the engine on it |
| Catch-all device change (current defaults) | `kAudioDevicePropertyDeviceHasChanged` | poke | — |
| Hog mode changed (current defaults) | `kAudioDevicePropertyHogMode` | poke | — |
| Tap format changed | `kAudioTapPropertyFormat` on our tap (if it notifies; logged either way) | poke | — |
| Our aggregate device died | `kAudioDevicePropertyDeviceIsAlive` on our aggregate | **S** | system |
| Mic engine configuration change | `AVAudioEngineConfigurationChange` (engine handles it first, §4.6) | poke | — |
| Woke from sleep | `NSWorkspace.didWakeNotification` | **S** | both |
| User session became active | `NSWorkspace.sessionDidBecomeActiveNotification` | **S** | both |
| Tick | 1 s timer | check | — |
| Engine health | stalled / rate mismatch (§4.3) | check | — |
| Public poke | `AudioRecorder.audioMayHaveChanged(reason:)` | poke | — |
| Public force | `AudioRecorder.forceReconnect(_:reason:)` | **S** | the given tracks |

Per-device listeners follow the current default devices: when a check sees a new default device, it removes the listeners on the old one and registers them on the new one. After coreaudiod restarts, every listener is registered again. A listener that fails to register is logged and retried at the next check; the tick covers the gap.

`NSWorkspace` notifications are delivered to the supervisor by an injected source, so `AudioCapture` tests stay free of AppKit.

## 6. Edge cases

### 6.1 Flaps
AirPods removal can move the default input AirPods → built-in → AirPods → built-in within about 2 s. Each structural poke bumps the epoch; the debounce collapses them into one check and one reconnect against the settled route. Expected: one reconnect per settled change, not one per event.

### 6.2 Our own changes
`ensureOutputRateMatchesInput` changes the output device's rate during a mic build. This is a rate change, which is a plain poke, not structural. The system engine reconnects only if the tap format or output format now differs from its `builtFor`. A mic rebuild that changes the output rate mid-recording therefore causes at most one system reconnect.

### 6.3 coreaudiod restart
Every object ID becomes invalid and all listeners are lost. The structural poke reconnects both engines. If the restart notification itself is missed, the tick catches it: object IDs change, devices read as not alive, or callbacks stop (stall).

### 6.4 Sleep and wake
Recording continues across sleep (no pause). On wake, both engines reconnect. Gap fill uses the host clock, which does not advance during sleep, so the tracks stay aligned with each other but are shorter than wall-clock time by the sleep duration. Accepted.

### 6.5 Fast user switching
While the session is inactive, the hardware belongs to the other session: callbacks stop. `no_*_audio` warnings may be raised. On becoming active, both engines reconnect.

### 6.6 Snapshot read failures
A failing read is "unknown" and counts as a mismatch for that engine only, so the engine reconnects (with backoff if it keeps failing). Reads never block on a lock (no HAL calls under a lock, as in #151).

### 6.7 Stop during anything
Stop during debounce, backoff, a reconnect, or a listener callback: stop wins, nothing is rebuilt afterwards, no listener is left registered, and stop returns promptly (§4.7).

### 6.8 Pokes before start or after stop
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
| `noMicAudio` / `noSystemAudio` | That track has had no callbacks for 3 s (stalled, §4.3), or it has been reconnecting for more than **5 s**, or a reconnect attempt failed. **Not** raised during an ordinary switch (a reconnect that succeeds within 5 s, plus 3 s for audio to resume) | The first callback after recovery |
| `silentMicAudio` | Mic exact zeros for 5 s | The first non-zero sample |
| `silentSystemAudio` | System exact zeros for 10 s. Informational: also true whenever nothing is playing (before the call starts, everyone on the far end muted) | The first non-zero sample |

"Silent" means **exact digital zeros (0.0)**, not quiet. A quiet room or a quiet meeting still has a noise floor and never trips it: a real mic always delivers some noise, and an app playing a quiet call delivers small non-zero samples. Exact zeros mean nothing is being delivered at all: for the system track, no app is playing audio (or the tap is broken); for the mic, it is muted, revoked or broken.

`state` is `.reconnecting` from the first reconnect attempt until the track is recovered, **including backoff between failed attempts**, so it doesn't flicker between attempts. There is no separate error or disconnected state: recording never gives up (§4.5), so there is no terminal failure. A long outage is `.reconnecting` plus a `no_*_audio` warning, which tells the UI which track is affected. The UI derives "short, expected switch" (reconnecting, no warning) from "a track is down" (a `no_*_audio` warning). When not recording (`CaptureState.idle`), `warnings` is empty and `state` carries no meaning.

The exact field names and the idle representation are architecture decisions; the semantics above are fixed.

## 8. Public API additions

```swift
// AudioRecorder
public func audioMayHaveChanged(reason: String)   // poke; safe from any thread/actor
public func forceReconnect(_ tracks: Tracks, reason: String)  // structural; .mic, .system, or both
```

Both are no-ops when not recording. Existing public API (`start`, `stop`, `stateStream`, permissions, probe) is unchanged.

## 9. Logging

Subsystem `net.scosman.biscotti.audiocapture`, new category `Supervisor`, all at `.notice` so they persist (per `hardware_debugging_workflow.md`):

- each poke (reason, structural or not);
- each check: the snapshot fields that differ from each engine's `builtFor`, health conditions, and the decision per engine (`keep` with reason, or `reconnect` with reason);
- reconnect start, result, duration; backoff schedule;
- warning raised or cleared;
- listener registration and re-registration, including failures;
- the measured delivery rate whenever a rate check runs after a reconnect or a rate poke.

## 10. What is replaced, kept and removed

| Today | After |
|---|---|
| `LiveDeviceChangeProvider` (two default-device listeners) | Replaced by the supervisor's listener set (§5) |
| `DeviceChangeProvider` / `DeviceChangeEvent` test seam | Replaced by injectable seams for the snapshot reader, the poke sources and the clock |
| `AudioRecorder.handleDeviceChange`, `reconnectSystemEngineWithRetry`, `reconnectMicEngineWithRetry` (fixed 3 attempts, then give up) | Replaced by the supervisor's decision and retry loop (never gives up) |
| `CaptureEngine.reconnect()` on both engines, `MicReconnectPolicy`, restart-in-place, `SystemFormatConverter`, gap fill, `teardownLock` | **Kept unchanged** |
| Engines | Gain: `builtFor` (recorded at build) and health reporting |
| #157, #109 | Closed as superseded once this lands; #157's `ac_output_rate_flip` manual test is carried over |

## 11. Constraints

- macOS 15+, Swift 6 strict concurrency, the existing package boundaries.
- Real-time threads (IOProc, mic tap) do no locking, allocation or logging for health; they store a few atomics.
- No Core Audio calls while holding a lock.
- Listener removal uses the stored listener block (the #151 fix); listener helpers are added next to the existing ones, not by changing them.
- Cost: the 1 s tick reads about 15 properties. Negligible.

- No runtime switch back to the old event-driven path. Before/after hardware comparisons use a build of `main`.

## 12. Testing plan

### 12.1 What could break, and how it's covered

| Risk | Unit test | Manual test |
|---|---|---|
| Track alignment after reconnects (gap fill) | Real AAC files through the real 48 → 24 kHz path: N supervisor-driven reconnects, decoded mic − system within 0.1 s | Route-change scenarios, measured with `aac_track_report.py` |
| Gap fill on silence: no false fills during normal or silent capture | Exact-zero input for 30 s, no gap fill written, no warnings except `silent_*` | Plain 5-minute recording: no gap fills, tracks within 0.05 s |
| Flaps cause extra reconnects | AirPods-removal replay (4 events in 2 s) gives exactly one reconnect per engine | AirPods in and out ×3 |
| A structural reconnect is lost compared with today | For every event that reconnects today, the same event still reconnects | — |
| Stop hangs or rebuilds after stop | Stop during debounce, backoff, system reconnect, mic voice-processing wait, listener callback | Bluetooth off then Stop within 1–2 s ×3 |
| Give-up regressions | Reconnect failing 10 times, then succeeding; never stops trying; the other track unaffected | — |
| False stall during silence or a reconnect | Silence (exact zeros, buffers flowing) never stalls; no `no_*_audio` inside the reconnect window | — |
| Rate check false positives and loops | Bursty delivery, drift of 0.1%, window across a reconnect: no mismatch. 48 vs 44.1/24/16 kHz: mismatch. A persistent mismatch stops after 2 reconnects | Output rate flip 48 ↔ 44.1 kHz mid-recording |
| Format change mid-recording | Existing `SystemFormatChangeTests`, driven through a supervisor reconnect | AirPods call mode / 44.1 kHz device |
| Listener leaks | Every listener added is removed at stop and on device switch (fake HAL counts) | Listener-removal log check |
| coreaudiod restart | Structural poke and the missed-notification path (IDs change on the tick) both reconnect both engines | `sudo killall coreaudiod` mid-recording |
| Sleep/wake | Wake poke reconnects both; alignment holds | Close the lid for 30 s mid-recording |
| Our own rate change (`ensureOutputRateMatchesInput`) | At most one system reconnect | — |
| Status correctness | Each warning's raise and clear rules (§7); state stays `.reconnecting` through backoff; no `no_*_audio` on a switch that recovers within 5 s; quiet (non-zero) audio never raises `silent_*` | Status shown live in ManualTestApp |

### 12.2 Carrying over existing tests

Every existing `AudioCapture` test file keeps passing. Files that use the device-change seam (`RouteChangeTests`, parts of `AudioRecorderTests`) are adapted to the new seams with the same scenarios and assertions; none is deleted without a replacement that covers the same case. Phase 3 is an explicit audit: a table mapping every old test to where it lives now.

### 12.3 Manual tests

Extend the existing Audio Capture script (no new script, no rewrite). All existing `ac_*` steps stay. New steps (IDs indicative):

- `ac_output_rate_flip` (from #157): flip the output 48 ↔ 44.1 kHz mid-recording.
- `ac_airpods_flap`: AirPods in and out ×3; one reconnect per change; mic gap no worse than #129's numbers.
- `ac_default_input_switch_alive`: two mics plugged in; switch the default in System Settings; the mic follows.
- `ac_coreaudiod_restart_capture`: `sudo killall coreaudiod` mid-recording; both tracks recover.
- `ac_sleep_wake`: close the lid for 30 s mid-recording; both tracks recover.
- `ac_force_reconnect`: the ManualTestApp button; one reconnect per track; tracks aligned.
- `ac_status_warnings`: unplug the only USB mic, mute the input, stop all playback; the expected warnings appear and clear.

ManualTestApp additions: show `state` and `warnings` live on the Audio Capture tab, a Force Reconnect button, and the output-rate flip helper from #157. If the script later needs an overhaul, it is done in two steps: first old and new steps together, then removing the old ones.

The staleness rule applies: every `ac_*` step whose behaviour can change is reset to `not-run`. `md_*` steps are not reset (meeting detection is untouched).

## 13. Phasing (detailed in the implementation plan)

1. **Core:** the supervisor, snapshot, health, epochs, status API and public pokes, with full unit tests against fakes. Not yet wired to live recording.
2. **Port:** wire the supervisor into `AudioRecorder`, move the existing triggers onto it, add the new signals from §5, remove the old route-change path.
3. **Tests:** carry over and adapt every existing test, with the audit table; the new risk tests from §12.1.
4. **Manual Test App:** the new steps, live status, Force Reconnect, the rate-flip helper; reset affected `ac_*` steps.
5. **UI:** show `state` and `warnings` in the app (recording screen and menu bar). Its design is decided in that phase.
