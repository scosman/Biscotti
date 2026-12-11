# Audio hardware debugging workflow

How to diagnose, fix and validate audio-capture behaviour on real hardware. It worked well on the `audio_change_handling` work (2026-10-06): 0-byte `mic.aac`, mic/system reconnect gaps, and a false-gap-fill regression were each found, fixed and confirmed from evidence, not guesses. **Use this loop for any change to `Packages/AudioCapture`** (or other audio code), in addition to the manual-test rules in `CLAUDE.md`.

For mic-user / meeting-detection blips (auto-stop countdown on a short dropout) use the ManualTestApp playbook and its log analysis in [§7](#7-meeting-detection-playbook-how-claude-analyses-the-log).

The loop:

1. **Evidence first.** Before you read code, get the facts: the recording files on disk and the unified log for that recording. Diagnose from them.
2. **Fix it, and add a test that writes real audio.** The test must go through the real format/rate path (see [Writing audio tests](#5-writing-audio-tests)).
3. **Build the app and give the human one specific scenario to run** ("record, unplug the mic at ~9 s, switch to AirPods, plug back at ~20 s, talk, stop").
4. **Check the result yourself.** Read the log and measure the files. Report numbers (durations, gap sizes, counts), not impressions. Compare with a clean baseline recording.
5. Repeat until the numbers are correct. A pass on the normal path does not prove a recovery path ran — check that the log line for that path is present.

---

## 1. Logging

### One-time setup (human runs it, needs sudo)

By default macOS keeps `default`/`notice`, `error` and `fault` messages, but `info` and `debug` stay only in a short memory buffer. Info lines from a recording are often gone a few minutes later. Persist them:

```
sudo log config --subsystem net.scosman.biscotti --mode "level:info,persist:info"
```

This is a prefix match, so it covers `net.scosman.biscotti.audiocapture` and the other subsystems. It creates `/Library/Preferences/Logging/Subsystems/net.scosman.biscotti.plist`. The agent cannot run `log config` (it needs root). Ask the human to run it with `! sudo …`.

### Logging rules for audio code

- Log every state change on the audio path at **`.notice` or higher**, so it persists even without the setup above: engine start/stop, route/config changes and the decision taken, reconnects, recovery, gap fills, first buffer, failures.
- Put the numbers in the message with **`privacy: .public`**: device IDs, sample rates, channel counts, `running=`/`bufferDelivered=` flags, gap seconds, frame counts. Without `.public` they show as `<private>`. Device *names* may stay private; the IDs are enough to follow a device.
- One line per event, with all the decision inputs in it. These lines made each diagnosis in this work possible:
  - `Mic setup: input=… id=137 rate=48000; output=… id=142 rate=48000; tap rate=48000 channels=2`
  - `Mic config change: running=false, bufferDelivered=false`
  - `Config-change honoured — restarting existing mic engine during startup`
  - `Mic gap fill: 2.980779s (71539 frames)` / `System gap fill: …`
- Never log on the real-time audio thread at a high rate (once per session, like `First mic buffer delivered`, is fine).

### Reading the log (agent)

- Use **`/usr/bin/log`**: in zsh, a bare `log` is a builtin and fails with `too many arguments`.
- `log show` **refuses to run in the Bash sandbox** (`log: Cannot run while sandboxed`). Run it with the sandbox disabled. It is read-only.
- The sandbox and non-sandbox `$TMPDIR` are different directories. If you save a log to a file outside the sandbox, use the absolute path (`/var/folders/…/T/…`) when you read it back.
- Useful predicates:

```
# Our capture events + AVAudioEngine lifecycle, without high-rate noise
/usr/bin/log show --style compact --info --start '2026-10-06 16:15:00' --predicate \
  '(subsystem == "net.scosman.biscotti.audiocapture" AND NOT eventMessage CONTAINS "heartbeat" AND NOT eventMessage CONTAINS "[diag]") OR (subsystem == "com.apple.avfaudio" AND process == "Biscotti" AND NOT eventMessage CONTAINS "channel layout")'

# Everything from one process in a short window (Core Audio / VPIO internals), then filter with grep
/usr/bin/log show --style compact --info --debug --start '… 13:30:16' --end '… 13:30:22' --predicate 'processID == 78689'

# Only errors/faults
… --predicate 'process == "Biscotti" AND messageType == error'
```

- Default-device changes: Core Audio logs each one in our process at default level (`com.apple.coreaudio:ddagg`: `HAL notification: default input device changed`, then `fetched default input device, ID = …`). Use these lines to count and time route events when our own `.info` route-change lines were not persisted. Filter with `--predicate 'processID == <pid>'` and `grep ddagg`.
- `com.apple.avfaudio:avae` lines show the AVAudioEngine lifecycle and are often the key evidence: `start, was running 0`, `iounit configuration changed > stopping the engine`, `… > posting notification`, `stop, was running 1|0`. A `stop, was running 0` at user stop means the engine was already dead.
- To list unique errors in a window: `awk '$3=="E"||$3=="F"'`, then remove TIDs and hex addresses, then `sort | uniq -c`. **Compare with a clean recording** before you blame an error: most Core Audio errors are always there.

### Known benign Core Audio noise

They appear in good recordings too. Do not chase them unless the count or timing differs from a clean baseline:

| Message | Meaning |
|---|---|
| `throwing -10877`, `Error code 2003332927 reported at GetProperty`, `Cannot retrieve theDeviceBoardID string` | Property queries on elements/devices that do not support them |
| `failed to run downlink DSP` / `ProcessDownlinkAudio 'stat'` | Once per VPIO engine start, at about the first buffer |
| `Error getting channel layout from agg device on bus 1` | VPIO aggregate setup |
| `IOWorkLoop: skipping cycle due to overload`, `AUHAL stream format error` | At the moment a device is unplugged |
| `no object with given ID <n>` | Teardown removes listeners from a device that is already gone |
| `Failed expectation of constructed aggregate` | macOS rebuilds an aggregate while the device set changes |

---

## 2. Recordings on disk

- `~/Library/Application Support/Biscotti/Recordings/<UUID>/mic.aac` and `system.aac` (ADTS AAC, 24 kHz mono by default).
- **mtime is evidence.** A file's mtime is its last write. A 0-byte `mic.aac` with mtime = recording *start* while `system.aac` has mtime = recording *end* means the mic file was created and never written. This one check proved the 0-byte bug and dated its start (2026-10-01) across all recordings.
- Find the newest recording: `ls -t` (the shell may alias `ls` to `ls -l`; use `/bin/ls -t` in scripts).

## 3. Audio analysis

**`Tools/aac_track_report.py`** (no dependencies; runs in the sandbox):

```
python3 Tools/aac_track_report.py              # latest recording: durations, bytes/sec profile, mic - system
python3 Tools/aac_track_report.py <UUID>       # one recording
python3 Tools/aac_track_report.py --list 10    # summary of the latest 10
```

It parses ADTS frame headers. Each frame holds exactly 1024 samples, so `frames × 1024 / rate` is the **exact** track length. No decoding is needed.

How to use the numbers:

- **Track vs track:** `mic − system` should be within about ±0.2 s (AAC priming/padding). A clean recording here was −0.04 s.
- **Track vs wall time:** get wall time from the log (`First mic buffer delivered` → `stop, was running 1` at user stop). Each track should match it within about 0.2 s. This shows *which* track is wrong:
  - mic **short** by the reconnect gaps (−5.16 s) → gaps not filled
  - mic **long** (+0.55 s over 28.7 s ≈ 2 %) → false fills; the log then showed ~90 `Mic gap fill: 0.006s` lines in a 0.19/0.30/0.31 s cycle, which pointed to the resampler
  - system **short** (−0.98 s) after AirPods changed the output twice → system reconnect gaps not filled
- **bytes/sec profile:** a rough activity signal. Silence encodes to about 250 B/s, speech to several KB/s. Zeros mean nothing was written. A step change can show where a device changed.
- Gap fills from the log must add up: the sum of the fill lengths should equal the wall time missing from the track.

Other tools, when they are needed: `afinfo` / `afconvert` (they fail in the sandbox with `AudioFileOpenURL failed`; run them outside the sandbox), or `ffprobe`/`sox` if installed, for decoded-sample checks (RMS per window, finding digital silence runs). The human listening to the audio is still useful for quality, but alignment and duration errors are not audible on one track; measure them.

## 4. Building and handing a build to the human

- Build with `mcp__hooks-mcp__build_app` (it builds from the **main checkout**, so the code must be checked out there; see below).
- The app lands in `~/Library/Developer/Xcode/DerivedData/Biscotti-<hash>/Build/Products/Debug/Biscotti.app`. There can be several `Biscotti-*` folders (one per worktree). Pick the one whose `info.plist` `WorkspacePath` is the main checkout, and confirm the binary time (`Contents/MacOS/Biscotti.debug.dylib`) is the build you just made.
- Confirm the build has the change: `strings …/Biscotti.debug.dylib | grep -c '<new log message>'`.
- Confirm the test ran the new build: look for a log line that only the new code writes (for example `Mic setup:`).
- Tell the human: quit the installed Biscotti first. The Debug build is ad-hoc signed, so macOS may ask for mic/system-audio permission again.
- **Launch the `.app` from Finder, not with Run in Xcode,** for tests where another app also uses the mic (Meet in Safari, Zoom, and so on). When Xcode launches Biscotti, macOS attributes Biscotti's VPIO to Xcode (`AVAUVoiceIOInitializeListenersForBundleID: for net.scosman.biscotti -> com.apple.dt.Xcode`) and the debugger is attached. In that state (Dec 2026), Safari's mic stopped when a Meet call joined while Biscotti recorded, and it came back only when Biscotti released the mic (2 of 2 runs). This gave a false auto-stop. The same Debug build launched from Finder, and the installed Release build, did not fail.
- Give **one concrete scenario with timings** and the log lines that show success. Then check the logs and files yourself; do not ask the human to read them.
- Intermittent bugs need several runs in **one app process**. Report how many runs actually hit the failure condition (the log shows it), not only how many passed.

### Testing a PR or another branch

hooks-mcp runs `make` in the session's main checkout, not in a worktree. To build or test other code with it, put that code in the main checkout: switch to the branch, or `git switch --detach <commit>` on a clean tree. Switch back when done. Use a worktree for reading and diffs only.

## 5. Writing audio tests

- **Write real AAC files** through the production writer (`ExtAudioFile`, as in `MicCaptureSessionTests` / `SystemGapFillTests`), then measure the file duration. This catches both over- and under-filling.
- **Use the real hardware formats and rates, through the real converter.** The tap delivers 48 kHz; files are 24 kHz. The first gap-fill tests wrote buffers already at 24 kHz, skipped `AVAudioConverter`, and missed the false-fill bug: the resampler holds back frames between calls, so output frame counts do not match the input's host-time span. Every timing test must include a source-rate ≠ file-rate case.
- Simulate host times explicitly: contiguous buffers, jitter below the threshold, a real multi-second gap, and a gap across a tap replacement (reconnect).
- Put timing math in pure functions (`AudioFrameCount.swift`: `leadingSilenceFrameCount`, `gapSilenceFrameCount`) and test their edge cases separately.
- Compute any duration from the **same buffer** whose host time you use (input frames ÷ input rate), never from a converted output.
- Assert durations with an AAC padding tolerance (about 0.15–0.2 s), and assert fill counts (zero for continuous audio).
- **Duration is not content. Also decode the file and check the samples.** Send a phase-continuous tone, decode the AAC, and check that each 100 ms window has almost all of its energy in the tone bin (`MicCaptureContentFidelityTests`). Use a multi-channel tap format and **odd buffer sizes** (e.g. 441 frames). With an odd frame count at 48 → 24 kHz, the converter keeps part of the input buffer for its next call.
- **Give `AVAudioConverter` a new input buffer on each call.** The converter keeps a reference to an input buffer that it did not fully consume, and it reads the remaining frames on the next `convert` call. If you reuse one buffer and write the next entry into it, the audio is garbled but still audible.
- **Give `AVAudioConverter` an output buffer with spare room.** If a buffer's converted length is not a whole number of frames and the output buffer holds only the rounded-down length, the converter falls behind on each call and then skips a whole input buffer. Measured: 0.42 s lost in 184 s at 48 → 24 kHz with 441-frame buffers. `SystemFormatConverter` adds 1024 frames of room.
- **Test the system engine's own lifecycle, not only a fake engine.** `LiveSystemCaptureEngine.TapHardware` replaces only the Core Audio tap calls; with `FakeTapHardware`, `start()`, `reconnect()` and `stop()` run with the real writer thread and file (`SystemReconnectTests`). A fake engine hid that one failed reconnect stopped the system track for good (#125).
- **Set an `ExtAudioFile` client format once, before the first write.** A later `kExtAudioFileProperty_ClientDataFormat` set returns `-66565` (`kExtAudioFileError_InvalidOperationOrder`). Keep one client format for the whole recording and convert each buffer to it: the mic uses `processingFormat`, the system track `SystemFormatConverter.clientFormat`. Tests must change the tap format mid-recording (`SystemFormatChangeTests`).
- **Both tracks use a writer thread.** `MicCaptureSession` and `LiveSystemCaptureEngine` each use a pre-allocated ring buffer + dedicated writer thread. The tap/IOProc callback enqueues data and returns immediately; conversion, gap fill and AAC encoding happen on the writer thread. This keeps the callback non-blocking (no long gap fills under a lock) and lets `close()`/`stop()` drain pending writes deterministically before disposing the file. Gap detection still uses the tap buffer's host time and input-buffer duration (ring entry metadata), not writer-thread timing.

## 6. Case study: `audio_change_handling` (PR #101)

| Problem | How it was found | Fix | Confirmed by |
|---|---|---|---|
| 0-byte `mic.aac`, intermittent since 2026-10-01 | mtime at recording start; `avae` log: `stopping the engine` ~300 ms after start, before the first buffer; our handler ignored the notification; `stop, was running 0` at user stop | PR #94: restart the stopped engine in place; retry; fail loudly | Log: `running=false, bufferDelivered=false` → `restarting existing mic engine during startup` → `Mic startup restart completed: running=true`, then audio |
| Mic track short after unplug/replug | mic 22.87 s vs system 28.03 s; two reconnect windows in the log | Fill reconnect gaps with silence (host-clock gap) | Durations match; one `Mic gap fill` per reconnect |
| Mic track 2 % too long (regression) | mic 29.44 s vs system 28.89 s; ~90 periodic 6 ms fills in the log, starting before any reconnect | Compute duration from the input buffer, not the resampled output; threshold 5 ms → 100 ms; converter-path tests | Only reconnect-sized fills; mic 23.64 s for 23.47 s wall time |
| System track short after an output change | system 22.66 s vs mic 23.64 s after AirPods switched the output twice | Same gap fill for `LiveSystemCaptureEngine` | AirPods in and out with system audio playing: `System gap fill` 0.81 s + 0.35 s; mic 66.30 s, system 66.39 s for 66.25 s wall time |
| Long gap fill blocks the mic tap callback | CR review: at the 300 s cap, `fillGapWithSilence` runs ~879 `ExtAudioFileWrite` calls under the session lock; later callbacks drop buffers and `stop()` stalls | Move all mic writes to a writer thread via a pre-allocated SPSC ring buffer (mirrors `LiveSystemCaptureEngine`). Gap detection preserves input-buffer host time + duration from ring entry metadata | Test: 60 s gap fill does not drop subsequent buffers (file duration matches) |
| Mic garbled but audible on every recording (regression from the writer-thread change) | Human A/B: clean at `07da284`, garbled after `e3566bf`. Log: no `Mic gap fill` lines and no `Mic ring overflow` lines, so the timing was correct and the samples were corrupt | The writer thread reused one input buffer for the 48 → 24 kHz `AVAudioConverter`; the converter reads unconsumed frames from it on the next call. Make a new buffer per entry | Content test (decoded tone, 4-channel tap, 441-frame buffers): worst window 0.27 → >0.9 tone energy |

## 7. Meeting-detection playbook: how Claude analyses the log

The ManualTestApp **Meeting Detection** tab (script `meeting_detection`, steps `md_*`) runs a live production `MeetingDetector` — no recording, no AppCore, so no auto-stop — and writes everything it reports to a plain-text session log. It answers one question: when a real-world blip (Meet account switch, Meet mic switch, plugging in a DAC) triggers the auto-stop countdown, was the non-self mic-user dropout really ≥ 5 s at the Core Audio level, or did the detector miss / see late the "mic is back" transition?

### Where the file is

`ManualTestApp/Results/logs/meeting_detection_<YYYY-MM-DD_HH-mm-ss>.log` (local start time), one file per Start Detector press, beside `manual_test_results.json` (same `SRCROOT` / `MANUAL_TEST_RESULTS_PATH` resolution; ad-hoc launches fall back to `~/Documents/ManualTestApp/logs/`). The tab shows the path with Reveal in Finder / Copy Path. Read it directly if the session runs on the Mac; otherwise the human pastes or commits it.

### Line format

`<local time, ms> [<active step ID or ->] <message>` — e.g.
`2026-12-08 17:42:05.250 [md_meet_account_switch] mic users dropped (1->0): now=[] was=[com.google.Chrome.helper pid=123 obj=45] ignoredSelf=[] ignoredSystem=[]`.
The step column is whatever the human had selected in the tab's Current step picker; `===== STEP <id> BEGIN =====` lines mark each switch. The same detector lines (without the step column) are logged at `.notice` in the unified log, subsystem `net.scosman.biscotti`, category `Detection` — so they also appear for real Biscotti runs.

| Line | Meaning |
|---|---|
| `session start: … micStopDebounce=5.0 seconds …` | Detector timings for this run |
| `mic users appeared (0->N)` / `dropped (N->0)` / `changed (N->M)` | Non-self mic-user set changed; `now=`/`was=` list bundle ID, pid, Core Audio object ID; `ignoredSelf=` (Biscotti/ManualTestApp) and `ignoredSystem=` (non-meeting `com.apple.*`) show what was not counted |
| `mic-stop debounce started (5.00s)` | Set went empty; the 5 s debounce is running |
| `mic-stop debounce cancelled: dropout absorbed, gap=X.XXs` | Users came back within the debounce — **no event, no countdown** |
| `EVENT allMicUsersStopped: mic-stop debounce fired, gap=5.00s` | Dropout lasted ≥ 5 s — in Biscotti this starts the 10 s auto-stop countdown |
| `EVENT micUsersResumed: total gap=X.XXs` | Users came back after the stop event — in Biscotti this cancels the countdown |
| `EVENT started: …` / `EVENT stopped: …` | Meeting-app detection (3 s start / 8 s stop debounce) |

### Pass/fail rule (each of `md_meet_account_switch`, `md_meet_mic_switch`, `md_dac_route_change`)

Take the lines attributed to that step (from its `STEP … BEGIN` marker to the next one):

- **PASS** if there is no `EVENT allMicUsersStopped`, or every `EVENT allMicUsersStopped` is followed by an `EVENT micUsersResumed` while the human was still in the meeting (in Biscotti the countdown would have been cancelled).
- **FAIL** if an `EVENT allMicUsersStopped` has no following `EVENT micUsersResumed` although the human kept the mic on — the "mic is back" transition was missed.
- **Report the numbers** for every dropout: each `dropped` → `appeared` pair and its gap (`debounce cancelled` or `micUsersResumed` gap), which processes left and which came back (a new pid/obj ID after a tab reload is expected), and whether the returning process was ignored (self/system). A gap well over 5 s with a clean `appeared` line means the blip is genuinely long at the Core Audio level (a debounce-length question, not a detection bug).

Give the human a one-paragraph verdict per step; on FAIL they paste it into that step's note.

### Pass/fail rule (`md_coreaudiod_restart`)

This step checks that detection survives a coreaudiod restart, which drops every Core Audio listener. `AudioActivityMonitor` registers its listeners again after a wait (15 s after a registration that worked; doubling up to 600 s while registrations fail). There is no polling. The human runs `sudo killall coreaudiod`, waits 30 s, checks that Meet's mic level moves (turning the mic off and on in Meet if not), leaves the meeting, waits 30 s, and rejoins.

1. In the unified log (subsystem `net.scosman.biscotti.audiocapture`), in this order:
   - `coreaudiod restarted — ending the stream so listeners are registered again` (category `ProcessActivity`)
   - `Audio process notifications stopped; registering them again in 15 s` (category `AudioActivityMonitor`)
   - about 15 s later, `Reconcile (initial): added=[…] removed=[] tracked=N` (`ProcessActivity`), then `Audio process notifications working again (registration 2)` (`AudioActivityMonitor`)
2. In the session log, after the 30 s wait that follows the restart: leaving gives `mic users dropped (N->0)`, and rejoining gives `mic users appeared (0->N)` with an `EVENT micUsersResumed`.

- **PASS** if both hold. The 30 s waits matter: leaving must come after the re-registration, and rejoining must come after the 20 s of active mic checks that a drop starts, so both lines come from notifications.
- **INCONCLUSIVE, not FAIL,** if the last `mic users …` line before the leave has an empty `now=` set (that line may come before the re-registration, from the detector's active checks after the restart's drop): Meet did not get the mic back after the restart, so leaving had nothing to drop. Ask the human to rerun, toggling Meet's mic first.
- **FAIL** if leaving or rejoining adds no session-log line (detection is dead), or the unified log lacks the restart line (`kAudioHardwarePropertyServiceRestarted` did not fire) or the `working again` line (registering again failed; look for `Failed to register process list listener` and the next `registering them again in` wait). If the restart line is there but no `registering them again in` line follows, the old stream never ended: suspect that removing listeners on their own dispatch queue blocked (the restart callback defers `finish()` onto that queue). `Removing … listener failed` lines (category `CoreAudioHelpers`) right after the restart line are expected, because the restart already dropped those listeners: record their status as a finding, not a FAIL.

```
/usr/bin/log show --style compact --info --start '<restart time - 1 min>' --predicate \
  'subsystem BEGINSWITH "net.scosman.biscotti" AND (category == "ProcessActivity" OR category == "AudioActivityMonitor" OR category == "Detection" OR category == "CoreAudioHelpers")'
```

### Check: listener removal works (any md_* session)

Every stream removes its listeners when it ends (consumer stops, or re-registration after a restart). The remove calls pass the same `AudioObjectPropertyListenerBlock` that was registered, because the HAL matches listeners by block identity; if removal silently failed, every Stop/Start and every re-registration would leak listeners. To check, with `.info` persisted (§1): in the Meeting Detection tab press Start Detector, Stop Detector, then Start Detector again, then turn the Meet mic off and on once. Each toggle must give **one** `Listener fired: obj=N IsRunningInput` line per process (category `ProcessActivity`); two or more for one toggle mean the first session's listeners were not removed. Also look for `Removing system listener failed` / `Removing process listener failed` (category `CoreAudioHelpers`, `.error`); `Removing process listener: obj=N already gone` (`.info`) is expected when a process exited. A `Removing process listener failed` line for an obj whose process had exited (or for any process after a coreaudiod restart) means the HAL reports a gone process with a different status: record the status as a finding, not a FAIL; duplicate `Listener fired` lines are the FAIL signal. Also, after any `Reconcile (…): … removed=[…]` line (e.g. the account-switch reload), `ProcessActivity` lines must keep appearing; if they stop, suspect that removing a departed process's listeners on the listener queue blocked (FAIL).

### Rule: auto-stop confirms actively that the mic stopped

Meeting detection (start and stop of a meeting) is driven by Core Audio notifications. The auto-stop path does not trust the notifications alone, because a false stop loses audio. When the non-self mic-user set goes empty, `MeetingDetector`:

1. Reads the Core Audio state again every 1 s (`micActiveCheckInterval`). It stops when mic users come back, or after `micStopDebounce + micStopConfirmWindow` (5 s + 15 s, which covers AppCore's 10 s countdown).
2. Reads the state again before it emits `allMicUsersStopped`.

Before the countdown stops the recording, AppCore calls `MeetingDetector.confirmMicUsersStopped()` for one more read. If a mic user is back, AppCore cancels the countdown and the recording continues.

Why: Core Audio does not send a notification for every mic change. On 2026-12-08, Safari switched its Meet mic to a USB mic (Big Blue Microphone). `IsRunning` fired while Safari's input was still off, and Safari's input started 0.3 s later with no notification. The detector saw the mic go away and never saw it come back, but the meeting continued. In the logs, the only listener that fired was `IsRunning`. No `IsRunningInput` fire was seen, in this run or in earlier runs.

In a session log, a mic return found by an active read looks the same as a notified one (`mic users appeared`, then `debounce cancelled` or `micUsersResumed`). The difference: no `Listener fired` line for that process at that time. AppCore logs `Auto-stop countdown cancelled: reason=micUsersResumed` both when the final check finds the mic and when the `micUsersResumed` event cancels the countdown.

### Going deeper: listener-level evidence

If a resume looks missed or late, check whether Core Audio told us. AudioCapture logs (subsystem `net.scosman.biscotti.audiocapture`): category `ProcessActivity` — `Reconcile (process-list listener|initial): added=[obj…] removed=[obj…] tracked=N` (`.notice`), `Listener fired: obj=N IsRunningInput` (`.info`); category `AudioActivityMonitor` — `Snapshot changed: N processes; mic=[…]` (`.info`). The `.info` lines need the one-time `log config` from [§1](#1-logging). Use the session file's timestamps for the window:

```
/usr/bin/log show --style compact --info --start '2026-12-08 17:42:00' --end '2026-12-08 17:44:00' --predicate \
  'subsystem BEGINSWITH "net.scosman.biscotti" AND (category == "Detection" OR category == "ProcessActivity" OR category == "AudioActivityMonitor")'
```

No `Listener fired: obj=<new obj> IsRunningInput` for the returning process → Core Audio never reported it (or we had no listener: look for its obj ID in a `Reconcile … added=` line). A listener fire with no `Snapshot changed` showing it in `mic=[…]` → the monitor's snapshot did not see `IsRunningInput` true. For a real Biscotti run, the AppCore side is in category `Detection`: `Auto-stop countdown begin: 10s`, `Auto-stop countdown cancelled: reason=keepRecording|micUsersResumed|recordingStopped`, `Auto-stop countdown fired: reason=fired`, and `Received .allMicUsersStopped|.micUsersResumed -- …` when an event caused no countdown change.

## 8. Before/after test for same-device output format changes

GitHub #88: a sample-rate change on the **same** default output device (AirPods A2DP → HFP when another app opens their mic while Biscotti records from a different input; another app or Audio MIDI Setup changing the output's nominal rate) fires no default-device notification, so before PR #109 nothing reconnected the system tap. The fix has two triggers, each started by one line (see the README note on #88):

| Trigger | Line | Comment it out to disable |
|---|---|---|
| Output-rate listeners (`OutputDeviceFormatWatcher`) | `formatWatcher.start()` in `LiveDeviceChangeProvider.deviceChanges()` | no per-device listeners are registered; default-device changes still reconnect |
| Stall watchdog | `startWatchdog()` at the end of `AudioRecorder.start(paths:)` | no stall checks |

With both commented out, everything still compiles and the recorder behaves as before the fix. There is no runtime switch: build once with the lines commented out, once without.

**Scenario** (ManualTestApp → Audio Capture): steps `ac_output_rate_setup` / `ac_output_rate_flip` / `ac_output_rate_recovery`. Default output = built-in or wired speakers (AirPods output refuses most rate changes). Start Recording, play continuous music and talk, after ~10 s run `ac_output_rate_flip` (48 kHz → 44.1 kHz for 8 s, then back for 8 s; it picks 48 kHz when the output is at 44.1 kHz), then Stop Recording. Audio MIDI Setup (output → Format) is the manual fallback. AirPods variant: default input = built-in mic, output = AirPods, record with music playing, then join a call in a meeting app that uses the AirPods mic.

The switch also reaches the voice-processing mic, which uses the output device: it may restart, and if it rebuilds, `ensureOutputRateMatchesInput()` sets the output straight back to the input's rate (`Mic output rate request` in the log). Count the rate switches from the log, not from the action.

**Measure** each run:

```
python3 Tools/aac_track_report.py ~/Documents/ManualTestApp/Captures
/usr/bin/log show --last 10m --style compact --info --predicate \
  'subsystem == "net.scosman.biscotti.audiocapture" AND (eventMessage CONTAINS[c] "format changed" OR eventMessage CONTAINS[c] "reconnect" OR eventMessage CONTAINS "watchdog" OR eventMessage CONTAINS "gap fill" OR eventMessage CONTAINS "Mic output rate" OR eventMessage CONTAINS "Capture st")'
```

1. **Fix disabled:** record the outcome, whatever it is. Possible results: the system track goes silent after the first switch (watchdog territory), keeps audio but plays at the wrong speed or turns choppy (`mic − system` drifts by about the rate ratio; many small `System gap fill` lines), or is fine (Core Audio coped; also a valid finding). No `Output device format changed` lines.
2. **Fix enabled:** `Output device format changed: device N nominal 48000.0 Hz, … -> nominal 44100.0 Hz, …` then `Output device changed -- reconnecting system capture` and `Reconnect: tap format 44100.0 Hz 1 ch (was 48000.0 Hz)` for each switch (both listeners' notifications for one switch are read once, 300 ms after the first; a second reconnect follows only if the stream rate settles later than that). The system track has audio after both switches with only a short gap at each, and `mic − system` is within about ±0.1 s. `System stream watchdog: …` lines appear only if the tap stalled without a format notification.
3. Check that stopping did not reconnect: no `reconnecting system capture` after the `Capture stopped` line, even though the mic engine restores the output rate at stop when it changed it at start (`Mic output rate request`).
