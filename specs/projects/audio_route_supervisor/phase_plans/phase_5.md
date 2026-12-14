---
status: complete
---

# Phase 5: UI — track chips, reconnecting chip, sidebar note, menu bar text

## Overview

Shows the supervisor's status (`CaptureState.state` / `.warnings`) in the app: track chips and a reconnecting chip on the recording pane, a bold note on the sidebar "Recording now" subtitle, and short text beside the menu bar icon, for serious issues only (`ui_design.md`, `components/app_and_manual_tests.md` §1–5, §7). The shipped SwiftUI look wins: existing pill geometry, fonts, tokens and the RECORDING badge dot (extracted as `RecordingPulseDot`, sage in the chips). No cards, notifications or menu items. Nothing in capture changes.

## Steps

1. **`Packages/BiscottiKit/Sources/Recording/RecorderControlling.swift`**: re-export `enum AudioCapture.PipelineState` and `struct AudioCapture.CaptureWarnings` next to the existing re-exports.
2. **`Recording/RecordingState.swift`**: `import AudioCapture`; add `public var pipelineState: PipelineState = .recording` and `public var warnings: CaptureWarnings = []` (init unchanged, `.idle` keeps the defaults).
3. **`Recording/RecordingController.swift`** `startStateStreamPump`: per `CaptureState`, copy `elapsed`, `state` → `pipelineState`, `warnings` into a copy of `state` and assign once if it changed (one observation change per tick instead of three).
4. **`Recording/RecordingStatusText.swift`** (new): `public enum RecordingStatusText { public static func seriousNote(pipelineState:warnings:) -> String? }` with the §5 priority: reconnecting with a `no*Audio` warning → `Reconnecting audio…`; `noMicAudio` → `No mic audio`; `silentMicAudio` → `Mic is silent`; `noSystemAudio` → `No Mac audio`; else nil.
5. **`RecordingUI/RecordingViewModel.swift`**: public `TrackChipState` (`healthy`, `noAudio`, `silent(serious:)`) and `TrackChipsDisplay` (`tracks(mic:system:)`, `reconnecting(serious:)`) beside `RemainingChip`; `var trackChips` from `core.recording.state`; pure `static func trackChips(pipelineState:warnings:)` with the §3.1 mapping.
6. **`RecordingUI/RecordingPulseDot.swift`** (new): `struct RecordingPulseDot(color:diameter:)` — solid dot plus the two ripple rings moved verbatim from `RecordingView.recordingBadge` (owns its `rippleActive` state, reads Reduce Motion, `accessibilityHidden`). `RecordingView.recordingBadge` uses `RecordingPulseDot(color: .signalRed, diameter: 11)`; the view's `rippleActive` state goes.
7. **`RecordingUI/RecordingTimeChips.swift`**:
   - `ChipStyle` gains `.error` and owns its colours (`fill`, `kickerColor`, `valueColor`): error = `Tokens.errorBackground` fill, `Color.signalRedText` text. A shared `chipPill(_:)` modifier holds the pill geometry (14 pt horizontal padding, 34 pt height, radius 10) used by `timeChip`, `trackChip` and the reconnecting chip.
   - `trackChip(kind:state:)`: 12 pt SF Symbol (`mic`/`mic.slash`, `speaker.wave.2`/`speaker.slash`), kicker `MIC`/`MAC AUDIO`, then a sage 7 pt `RecordingPulseDot` (healthy, `.neutral`) or a value `No audio` / `Silent` (`.error`, or `.warning` for non-serious silent). Accessibility: one element, label "Microphone"/"Mac audio", value "recording"/"no audio"/"silent".
   - `reconnectingChip(serious:)`: mini `ProgressView` (tinted red when serious) + `Reconnecting audio…` at 12.5 pt mono medium; `.neutral` or `.error`. Accessibility label "Reconnecting audio"; posts a polite announcement when it appears.
   - `timeChipsRow`: track chips (or the reconnecting chip) before ELAPSED, no divider. The row becomes `FlowLayout(horizontalSpacing: 9, verticalSpacing: 9)` instead of `HStack(spacing: 9)` so four chips with values wrap rather than truncate in a narrow pane (one row whenever they fit, as today).
8. **`AppShellUI/AppShellViewModel.swift`**: `import Recording`; `public var recordingStatusNote: String?` from `RecordingStatusText.seriousNote`.
9. **`AppShellUI/AppShellView.swift`** `RecordingNowSection`: the subtitle becomes `Recording · <note>` with the note emphasised, same font, colour and selection style; plain `Recording` otherwise.
10. **`MenuBarUI/MenuBarViewModel.swift`**: `import Recording`; `public var recordingAlertText: String?` — the serious note when `iconState == .recording`, else nil.
11. **`MenuBarUI/MenuBarLabelView.swift`**: after the icon, `Text(alert).font(.caption)` when `recordingAlertText` is set. `MenuBarContentView` unchanged.
12. **`Packages/BiscottiKit/Package.swift`**: `Recording` added to the `AppShellUI` and `MenuBarUI` target dependencies (both now name `RecordingStatusText`).
13. **`Tests/BiscottiTestSupport/TestHelpers.swift`**: `CaptureState.recording(state:warnings:)` builder for a recording-in-progress snapshot.

## Tests

- `RecordingControllerTests` — `pumpCopiesPipelineStateAndWarnings`: a `FakeRecorder` stream with `.reconnecting` + `[.noMicAudio, .silentSystemAudio]` lands in `state.pipelineState` / `state.warnings`; `stop()` resets them to the idle defaults.
- `RecordingStatusTextTests` (new) — `priorityTable`: parameterised over every case in the priority table and its combinations (long reconnect beats everything; `noMicAudio` beats `silentMicAudio` beats `noSystemAudio`); `nilForInformationalOrShort`: nil for no warnings, `silentSystemAudio` alone, a short reconnect (no `no*Audio`), and a short reconnect with `silentSystemAudio`.
- `RecordingViewModelTests` — `trackChipsMapping`: parameterised mapping table (healthy, each warning alone, mic + system combinations, silent + no-audio on the same track, reconnecting short / serious via mic or system); `trackChipsFollowsRecordingState`: the instance property reflects a pumped capture state.
- `AppShellViewModelTests` — `recordingStatusNoteNilWhenIdle`, `recordingStatusNoteNilWhenHealthy`, `recordingStatusNoteWhileRecording` (pumped `noMicAudio` → `No mic audio`).
- `MenuBarViewModelTests` — `recordingAlertTextNilWhenIdle`, `recordingAlertTextNilForNextMeeting`, `recordingAlertTextNilWhenHealthy`, `recordingAlertTextSetForSeriousWarning` (pumped long reconnect → `Reconnecting audio…`), `recordingAlertTextNilForSilentSystemAudio`.
