---
status: draft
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
  - healthy: `TrackMeter` (below), style `.neutral`;
  - `.noAudio`: value `No audio`, style `.error`, slashed symbol;
  - `.silent(serious: true)`: value `Silent`, `.error`, slashed; `.silent(serious: false)`: value `Silent`, `.warning`, slashed.
- Reconnecting chip (replaces both track chips): `ProgressView().controlSize(.mini)` + `Text("Reconnecting audio…")` in the value font at 12.5 pt; style `.neutral` (grey) or `.error` when `serious`.
- `TrackMeter`: four 2.5 × (5, 10, 7, 11) pt capsules, `Tokens.liveGreen` (`Color.sage`), animated with a repeat-forever scale like `WarningDot`; static under `reduceMotion`. Decorative: `accessibilityHidden(true)`.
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

### 6.1 Live status header
- New `ManualTestApp/Sources/AudioCaptureLiveStatus.swift`: `@MainActor @Observable final class AudioCaptureLiveStatus { static let shared; var isRecording, elapsed, state: PipelineState, warnings: CaptureWarnings }` plus `func follow(_ recorder: AudioRecorder)` which starts a task reading `recorder.stateStream()` and stops when it ends.
- `WiredScripts` `ac_start_recording` calls `AudioCaptureLiveStatus.shared.follow(recorder)` after `start`.
- New `AudioCaptureStatusHeader: View`: one row — elapsed, `state`, each warning as a coloured tag (red for no/silent mic and no system, amber for silent system), and a **Force Reconnect** button (`await recorder.forceReconnect(.all, reason: "ManualTestApp button")`, disabled when not recording).
- `ScriptTabView.runner(for:)`: the `audio_capture` script uses `ScriptRunnerView(script:store:header: AudioCaptureStatusHeader())` (the generic header slot at `ScriptRunnerView.swift:6`).

### 6.2 Output-rate flip
Port `ManualTestApp/Sources/OutputRateFlip.swift` from PR #157's branch (`claude/cool-mccarthy-7hvqhc`) as-is (it uses its own Core Audio calls; `CoreAudioHelpers` is internal to AudioCapture) and its `ac_output_rate_flip` wiring in `WiredScripts`. Nothing else from #157 is used.

### 6.3 Script steps
`AudioCaptureScript.swift`: **all 17 existing steps stay, unchanged and in order** (extend, don't overhaul). Append:

| id | kind | content |
|---|---|---|
| `ac_supervisor_setup` | instruction | How to read the `Supervisor` log category and run `Tools/aac_track_report.py`; the header shows state and warnings live |
| `ac_plain_baseline` | question | 5-minute recording, no device changes: no `Reconnect` lines, no gap fills, tracks within 0.05 s, no warnings except `silentSystemAudio` while nothing plays |
| `ac_output_rate_flip` | action | (from #157) flip the default output's rate and back while recording |
| `ac_output_rate_recovery` | question | system track has audio after each switch; mic − system within ±0.1 s; log shows `Check system: reconnect (deviceFormatChanged…)` or `tapChanged` per switch |
| `ac_airpods_flap` | question | AirPods in and out ×3 with video playing: one reconnect per settled change per track (log), mic gaps no worse than #129's (≈2.5 s connect, ≈1.2 s disconnect), header shows `reconnecting` then clears |
| `ac_default_input_switch_alive` | question | two mics plugged in; switch the default input in System Settings mid-recording: mic follows (`deviceSwitched`), voice on the new mic |
| `ac_coreaudiod_restart_capture` | question | `sudo killall coreaudiod` mid-recording: both tracks recover; `Poke: coreaudiod restarted`; listeners re-registered |
| `ac_sleep_wake` | question | close the lid 30 s mid-recording, reopen: both tracks recover; tracks aligned (shorter than wall time by the sleep, accepted) |
| `ac_force_reconnect` | action | calls `forceReconnect(.all, …)` on the active recorder |
| `ac_force_reconnect_check` | question | one reconnect per track in the log; tracks still aligned; header returned to `recording` |
| `ac_status_warnings` | question | (a) mute the input in System Settings → `silentMicAudio` within ~5 s, clears on unmute; (b) unplug the only USB mic while it is the default → `reconnecting`, then recovers on the built-in mic; (c) stop all playback → `silentSystemAudio` after ~10 s, clears when audio plays |

`ScriptShapeTests` (`Packages/BiscottiKit/Tests/ManualTestKitTests/ScriptShapeTests.swift`) updated for the new ids and counts.

### 6.4 Results file and staleness
`ManualTestApp/Results/manual_test_results.json`:
- add every new recordable id as `not-run` (not the instruction);
- reset to `not-run` every existing recordable `ac_*` step whose code path changes (all of them run through `AudioRecorder` start/stop and the supervisor), and `au_record_started` (stops a real recording through `AudioRecorder.stop()`);
- leave `md_*`, `tx_*`, `llm_*`, `mcp_*` untouched (meeting detection is out of scope).

### 6.5 Docs
- `specs/research/audio/hardware_debugging_workflow.md`: new section "Supervisor decisions": the log predicate for category `Supervisor`, how to read `Check`/`Reconnect`/`Rate`/`Status` lines (`components/supervisor.md` §10), and the new steps.
- `specs/research/audio/README.md`: replace the "notification gap" note's recommendation with a pointer to the supervisor design.

## 7. Tests (phase 5)

- `RecordingControllerTests`: the pump copies `state` and `warnings` (uses `FakeRecorder(stateValues:)`).
- `RecordingStatusTextTests`: every priority combination; nil for silent system and short reconnect.
- `RecordingViewModelTests`: `trackChips` mapping table (all warning combinations, reconnecting serious/non-serious).
- `AppShellViewModelTests`: `recordingStatusNote` for recording/not recording.
- `MenuBarViewModelTests`: `recordingAlertText` nil when idle or next-meeting; set while recording with a serious warning.

## 8. References checked

Only `AudioRecorder.live()` is used outside AudioCapture: `Packages/BiscottiKit/Sources/AppCore/AppCore+Live.swift:52`, `ManualTestApp/Sources/WiredScripts.swift:80, :89`. No code outside AudioCapture references `DeviceChangeProvider`, `DeviceChangeEvent`, `LiveDeviceChangeProvider`, `CaptureEngine` or the injecting init.
