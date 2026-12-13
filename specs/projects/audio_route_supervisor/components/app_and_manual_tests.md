---
status: complete
---

# Component: App UI and Manual Test App

Phase 4 (ManualTestApp) and phase 5 (app UI). Paths are relative to the repo root. **The shipped SwiftUI wins over the mocks** (`ui_design.md`): match existing fonts, colours, spacing and row styles; change only what is listed here.

## 1. `CaptureState` plumbing

`CaptureState` (AudioCapture) gains `state: PipelineState` and `warnings: CaptureWarnings` with defaulted init parameters (`architecture.md` §3). Existing constructions (`AudioRecorder.currentState`, `CaptureState.idle`, `RecordingControllerTests.swift:391, :747`) compile unchanged. `AudioRecorderTests.captureStateIdle` adds assertions for the two new fields.

`Packages/BiscottiKit/Sources/Recording/RecorderControlling.swift`: add re-exports next to the existing ones:
```swift
@_exported import enum AudioCapture.PipelineState
@_exported import struct AudioCapture.CaptureWarnings
```

`RecordingState` (`Recording/RecordingState.swift`) gains `public var pipelineState: PipelineState = .recording` and `public var warnings: CaptureWarnings = []`; `.idle` keeps defaults.

`RecordingController.startStateStreamPump` (`RecordingController.swift:407–416`) also copies `captureState.state` → `state.pipelineState` and `captureState.warnings` → `state.warnings`. `finalizeStop` already resets `state = .idle`.

No change to `LiveRecorderAdapter`, `FakeRecorder` or `PreviewRecorder` (they pass `CaptureState` through).

## 2. Shared status text

New `Packages/BiscottiKit/Sources/Recording/RecordingStatusText.swift`:

```swift
public enum RecordingStatusText {
    /// The short serious-issue string for the sidebar and menu bar, or nil.
    public static func seriousNote(pipelineState: PipelineState, warnings: CaptureWarnings) -> String? {
        let noAudio = warnings.contains(.noMicAudio) || warnings.contains(.noSystemAudio)
        if pipelineState == .reconnecting && noAudio { return "Reconnecting audio…" }
        if warnings.contains(.noMicAudio) { return "No mic audio" }
        if warnings.contains(.silentMicAudio) { return "Mic is silent" }
        if warnings.contains(.noSystemAudio) { return "No Mac audio" }
        return nil
    }
}
```

`silentSystemAudio` and a short reconnect (no `no*Audio` yet) return nil.

## 3. Recording pane chips (`RecordingUI`)

### 3.1 View model
`RecordingViewModel` gains:
```swift
enum TrackChipState: Equatable { case healthy, noAudio, silent(serious: Bool) }   // serious: mic red, system amber
enum TrackChipsDisplay: Equatable {
    case tracks(mic: TrackChipState, system: TrackChipState)
    case reconnecting(serious: Bool)
}
var trackChips: TrackChipsDisplay { Self.trackChips(pipelineState:warnings:) }      // from core.recording.state
static func trackChips(pipelineState: PipelineState, warnings: CaptureWarnings) -> TrackChipsDisplay
```
Mapping: `.reconnecting` → `.reconnecting(serious: warnings ∩ [.noMicAudio, .noSystemAudio] ≠ ∅)`; otherwise mic = `.noAudio` if `.noMicAudio`, `.silent(serious: true)` if `.silentMicAudio`, else `.healthy`; system = `.noAudio` if `.noSystemAudio`, `.silent(serious: false)` if `.silentSystemAudio`, else `.healthy`.

### 3.2 View
`RecordingTimeChips.swift` `timeChipsRow`: insert the track chips **before** the ELAPSED chip inside the existing `HStack(spacing: 9)`, no divider:

- `ChipStyle` gains `.error`: fill `Tokens.errorBackground`, kicker and value `Color.signalRedText`. `.warning` stays as is (amber). `.neutral` as is.
- New `trackChip(kind:state:)` built on the same pill geometry as `timeChip` (height 34, radius 10, horizontal padding 14 — use the existing helper's modifiers, factored into a shared `chipBackground(style:)` if needed):
  - leading SF Symbol, 12 pt: mic `mic` / `mic.slash`; system `speaker.wave.2` / `speaker.slash`;
  - kicker `MIC` or `MAC AUDIO` (existing kicker font and tracking);
  - healthy: `RecordingPulseDot(color: Color.sage, diameter: 7)` (below), style `.neutral`;
  - `.noAudio`: value `No audio`, style `.error`, slashed symbol;
  - `.silent(serious: true)`: value `Silent`, `.error`, slashed; `.silent(serious: false)`: value `Silent`, `.warning`, slashed.
- Reconnecting chip (replaces both track chips): `ProgressView().controlSize(.mini)` + `Text("Reconnecting audio…")` in the value font at 12.5 pt; style `.neutral` (grey) or `.error` when `serious`.
- `RecordingPulseDot(color:diameter:)`: extract the solid dot + two ripple rings from `RecordingView.recordingBadge` (`RecordingView.swift:187–219`) into `RecordingUI/RecordingPulseDot.swift`, parameterised by colour and diameter. The badge uses it with `Color.signalRed`, 11 pt (no visual change); the chips use `Color.sage`, 7 pt. Ripples hidden under Reduce Motion, as today. Decorative: `accessibilityHidden(true)`.
- Accessibility: each track chip `.accessibilityElement(children: .ignore)` with label "Microphone" / "Mac audio" and value "recording" / "no audio" / "silent"; the reconnecting chip label "Reconnecting audio".

Ad-hoc recordings (no REMAINING chip) still show the track chips and ELAPSED.

## 4. Sidebar (`AppShellUI`)

- `AppShellViewModel.recordingStatusNote: String?` = `RecordingStatusText.seriousNote(pipelineState: core.recording.state.pipelineState, warnings: core.recording.state.warnings)`.
- `RecordingNowSection` (`AppShellView.swift:843–888`): replace `Text("Recording")` with
  ```swift
  (Text("Recording") + (note.map { Text(" · ") + Text($0).bold() } ?? Text("")))
      .font(.monoMeta).foregroundStyle(Color.inkSecondary)
  ```
  Same font, colour, line limit, selection background. Nothing else changes.

## 5. Menu bar (`MenuBarUI`)

- `MenuBarViewModel.recordingAlertText: String?`: `RecordingStatusText.seriousNote(...)` when `iconState == .recording`, else nil. `IconState` is unchanged.
- `MenuBarLabelView.body`: after the icon, `if viewModel.iconState == .recording, let alert = viewModel.recordingAlertText { Text(alert).font(.caption) }` — same style as the existing next-meeting text.
- `MenuBarContentView` (the menu) is **not** changed.

## 6. Manual Test App (phase 4)

### 6.1 Live status line and Force Reconnect
- `WiredScripts`: `ac_start_recording` also starts a task that reads the recorder's `stateStream()` into a `@MainActor @Observable` `AudioCaptureLiveStatus.shared` (`state`, `warnings`, `isRecording`); the task ends with the stream.
- `AudioCaptureStatusHeader`: one line of text (`Recording · reconnecting · noMicAudio, silentSystemAudio`) and a **Force Reconnect** button that calls `await activeRecorder.forceReconnect(reason: "ManualTestApp button")`, disabled when not recording.
- `ScriptTabView.runner(for:)`: the `audio_capture` script uses `ScriptRunnerView(script:store:header: AudioCaptureStatusHeader())` (the existing header slot).

No output-rate helper: the format-change test uses Audio MIDI Setup by hand.

### 6.3 Script steps
`AudioCaptureScript.swift`: **all 17 existing steps stay, unchanged and in order** (extend, don't overhaul). Append:

| id | kind | content |
|---|---|---|
| `ac_plain_baseline` | question | 5-minute recording, no device changes: no `Reconnect` lines, no gap fills, tracks within 0.1 s, no warnings except `silentSystemAudio` while nothing plays |
| `ac_output_format_change` | question | Built-in or wired output, music playing: in Audio MIDI Setup change the output's format 48 → 44.1 kHz, wait 8 s, change it back, wait 8 s, Stop. The system track plays at the right speed throughout (short gaps at each switch are fine) |
| `ac_output_format_check` | question | For the previous recording: `aac_track_report.py` shows mic − system within ±0.1 s; the log shows `Check system: reconnect (device rate changed)` or `(tap format changed)` for each switch |
| `ac_airpods_flap` | question | AirPods in and out ×3 with video playing: per track, reconnects for a device change (`structural poke`, `structural poke while waiting for audio`, `default device switched`) no more than its `Poke: default input\|output changed` lines, as on main (`functional_spec.md` §6.1); reconnects for `device rate changed`, `tap format changed`, `stalled`, `no hardware built` or `retry` don't count and are noted separately, with any `Mic output rate request` line (category `LiveMicCapture`); mic gaps no worse than #129's (≈2.5 s connect, ≈1.2 s disconnect); status shows `reconnecting` then clears |
| `ac_coreaudiod_restart_capture` | question | `sudo killall coreaudiod` mid-recording: both tracks recover; log shows `Poke: coreaudiod restarted` and the listeners registered again |
| `ac_sleep_wake` | question | Close the lid for 30 s mid-recording, reopen: both tracks recover (via the check or the watchdog); tracks aligned with each other |
| `ac_status_warnings` | question | (a) mute the input → `silentMicAudio` within ~5 s, clears on unmute; (b) unplug the only USB mic while it is the default → `reconnecting`, recovers on the built-in mic; (c) stop all playback → `silentSystemAudio` after ~10 s, clears when audio plays; (d) Force Reconnect → one reconnect per track, status returns to `recording` |

The steps' prompts carry the log predicate for the `Supervisor` category (see §6.5).

`ScriptShapeTests` (`Packages/BiscottiKit/Tests/ManualTestKitTests/ScriptShapeTests.swift`) updated for the new ids and counts.

### 6.4 Results file and staleness
`ManualTestApp/Results/manual_test_results.json`:
- add the seven new ids as `not-run`;
- reset to `not-run` every existing recordable `ac_*` step whose code path changes (all of them run through `AudioRecorder` start/stop and the supervisor, except `ac_request_permissions`/`ac_two_dialogs`, which start the system engine whose build path changed), and `au_record_started` (stops a real recording through `AudioRecorder.stop()`);
- leave `md_*`, `tx_*`, `llm_*`, `mcp_*` untouched (meeting detection is out of scope).

### 6.5 Docs
- `specs/research/audio/hardware_debugging_workflow.md`: new section "Supervisor decisions": the log predicate for category `Supervisor`, how to read `Poke`/`Check`/`Reconnect`/`Status` lines (`components/supervisor.md` §9), and the new steps.
- `specs/research/audio/README.md`: replace the "notification gap" note's recommendation with a pointer to the supervisor design.

## 7. Tests (phase 5)

- `RecordingControllerTests`: the pump copies `state` and `warnings` (uses `FakeRecorder(stateValues:)`).
- `RecordingStatusTextTests`: every priority combination; nil for silent system and short reconnect.
- `RecordingViewModelTests`: `trackChips` mapping table (all warning combinations, reconnecting serious/non-serious).
- `AppShellViewModelTests`: `recordingStatusNote` for recording/not recording.
- `MenuBarViewModelTests`: `recordingAlertText` nil when idle or next-meeting; set while recording with a serious warning.

## 8. References checked

Only `AudioRecorder.live()` is used outside AudioCapture: `Packages/BiscottiKit/Sources/AppCore/AppCore+Live.swift:52`, `ManualTestApp/Sources/WiredScripts.swift:80, :89`. No code outside AudioCapture references `DeviceChangeProvider`, `DeviceChangeEvent`, `LiveDeviceChangeProvider`, `CaptureEngine` or the injecting init.
