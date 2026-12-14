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

## 6. Manual Test App (phase 4, rebuilt after review)

Phase 4 first shipped seven `.humanQuestion` steps that asked the human to record for minutes, run `log show` and `aac_track_report.py`, and judge the output. On hardware review they were replaced by one-click scenarios that check themselves. This section describes the rebuilt design.

### 6.1 Live status line and Force Reconnect
- `WiredScripts`: `ac_start_recording` (and every scenario) reads the recorder's `stateStream()` into a `@MainActor @Observable` `AudioCaptureLiveStatus.shared` (`state`, `warnings`, `isRecording`); the task ends with the stream.
- `AudioCaptureStatusHeader`: one line of text (`Recording · reconnecting · noMicAudio, silentSystemAudio`) and a **Force Reconnect** button that calls `await activeRecorder.forceReconnect(reason: "ManualTestApp button")`, disabled when not recording. A running scenario is the active recorder (`WiredScripts.claimActiveRecorder`, marked as the scenario's), so the button works on it too; a scenario refuses to start while another recording runs, and Start / Stop Recording refuse (with a message) while a scenario records.
- `ScriptTabView.runner(for:)`: the `audio_capture` script uses `ScriptRunnerView(script:store:header: AudioCaptureStatusHeader())` (the existing header slot).

### 6.2 The `.scenario` step type
`TestStep.scenario(id:label:cues:run:)` (`ManualTestKit`), opt-in: no other script uses it, so no other tab renders differently. `StepView` hands it to `ScenarioStepView`, which shows the label (title line, then setup text), **Run** and **Stop**, every `ScenarioCue` (current one highlighted; a person icon for the human's steps; a `command` with a Copy button), the live `ScenarioProgress` (`Recording 1:05 · next step in 8 s` plus a note), and the `ScenarioOutcome` (green/red detail, recorded as the result note; **Copy details and log lines** adds the status history and log excerpt). `run` gets a `ScenarioContext` (progress out, Stop in) and returns the outcome; it does not throw. A `ScenarioOutcome.refusal` (the run could not start: another recording, an unsuitable output, setup failed) is shown inline and records nothing, so an earlier result stands.

Each scenario is a `SupervisorScenario` (`Scripts/SupervisorScenarios.swift`): id, label, and a `ScenarioPlan` of cues and timed phases (`seconds`, an optional app `Action`, an optional `Event` that ends the phase early: a coreaudiod restart seen in the log, a wake, or Stop). A human-assisted plan ends with an open-ended `stopPressed` phase (its time is only a cap), so the human, not a timer, ends the run. Stop on an automatic plan before its phases run out aborts the run and records nothing (`ScenarioPlan.outcomeWhenStopped`). App side (`ManualTestApp/Sources`): `SupervisorScenarioSession` runs a plan (test tone via `TestTonePlayer`, which plays it from an `afplay` child process so that, as in Biscotti, no audio plays inside the recording app; recorder, phases, Stop, an 8 s grace for a reconnect in progress, analysis); `ScenarioDeviceRestore` remembers the output rate / default output / input mute a run changed and puts them back after stop and on `willTerminate` (a crash or force quit skips it; the labels of those scenarios say what they change); `ScenarioAudioDevices` holds the Core Audio calls (nominal rate, default output, input mute); `ScenarioEvidenceReader` reads the log with `OSLogStore(scope: .currentProcessIdentifier)`, the tracks (ADTS + `AVAudioFile` decode) and the status history.

Analysis is pure and unit-tested in `ManualTestKit/RecordingAnalysis`: `ADTSTrack` (port of `Tools/aac_track_report.py`), `DecodedTrack` (peak, tone frequency), `SupervisorLog` (parses `Reconnect`/`Poke`/gap fill/`Listener` lines), `StatusTimeline`, `SupervisorChecks` and `SupervisorScenarioVerdicts` (the pass rules).

### 6.3 Script steps
`AudioCaptureScript.swift`: **the 17 original steps stay, unchanged and in order**. After them:

| id | kind | content |
|---|---|---|
| `ac_sup_intro` | instruction | How the scenarios work (one click, steps shown, Stop any time) |
| `ac_sup_baseline` | scenario, automatic, 3 min | No reconnects, gap fills or warnings; tracks within ±0.1 s; tone intact |
| `ac_sup_force_reconnect` | scenario, automatic, 30 s | One `structural poke` reconnect per track, recovered, status back to normal |
| `ac_sup_silent_system` | scenario, automatic, 40 s | Tone silenced → `silentSystemAudio` after about 10 s; cleared when it resumes |
| `ac_sup_output_rate` | scenario, automatic, 35 s | Output 48 ↔ 44.1 kHz and back via Core Audio: a system format-change reconnect per change, recovered, aligned, tone at the right pitch throughout |
| `ac_sup_airpods` | scenario, human, ~1½ min | AirPods in/out ×2: the flap rule (`functional_spec.md` §6.1) per track, mic gaps ≤ 4 s, recovered |
| `ac_sup_airpods_listen` | question | Voice audible in that `mic.aac`, apart from short gaps |
| `ac_sup_coreaudiod_restart` | scenario, human, ~1 min | `sudo killall coreaudiod` (Copy button); the app then switches the output away and back: both tracks recover after the restart, listeners back, audio at the end |
| `ac_sup_sleep_wake` | scenario, human, ~1 min | Lid closed ~15 s: the Mac slept, both tracks have audio after wake, aligned |
| `ac_sup_mic_mute` | scenario, human, ~40 s | Input muted (by the app when it can) → `silentMicAudio`, cleared on unmute |

Pass rules in detail: `specs/research/audio/hardware_debugging_workflow.md` §8. Dropped from the first version: the 5-minute human soak and the USB-mic unplug sub-test. Human-assisted checks count and order events rather than timing them.

`ScriptShapeTests` cover ids, order, recordability, that each scenario step matches its `SupervisorScenario`, that phases cover every cue, that automatic scenarios have no human step, a two-minute budget for human-assisted phases, and that no step asks for a command-line check.

### 6.4 Results file and staleness
`ManualTestApp/Results/manual_test_results.json`: the seven first-version ids are removed and the nine recordable `ac_sup_*` ids added as `not-run`. The rebuild does not touch `Packages/AudioCapture`, so no other result is reset.

### 6.5 Docs
- `specs/research/audio/hardware_debugging_workflow.md` §8 "Supervisor decisions": the log predicate for category `Supervisor`, how to read `Poke`/`Check`/`Reconnect`/`Status` lines (`components/supervisor.md` §9), and the `ac_sup_*` scenarios with their pass rules.
- `specs/research/audio/README.md`: replace the "notification gap" note's recommendation with a pointer to the supervisor design.

## 7. Tests (phase 5)

- `RecordingControllerTests`: the pump copies `state` and `warnings` (uses `FakeRecorder(stateValues:)`).
- `RecordingStatusTextTests`: every priority combination; nil for silent system and short reconnect.
- `RecordingViewModelTests`: `trackChips` mapping table (all warning combinations, reconnecting serious/non-serious).
- `AppShellViewModelTests`: `recordingStatusNote` for recording/not recording.
- `MenuBarViewModelTests`: `recordingAlertText` nil when idle or next-meeting; set while recording with a serious warning.

## 8. References checked

Only `AudioRecorder.live()` is used outside AudioCapture: `Packages/BiscottiKit/Sources/AppCore/AppCore+Live.swift:52`, `ManualTestApp/Sources/WiredScripts.swift:80, :89`. No code outside AudioCapture references `DeviceChangeProvider`, `DeviceChangeEvent`, `LiveDeviceChangeProvider`, `CaptureEngine` or the injecting init.
