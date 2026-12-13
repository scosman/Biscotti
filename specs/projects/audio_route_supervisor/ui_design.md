---
status: draft
---

# UI Design: Audio Route Supervisor

Mocks: the **Recording Audio Status** page in the Biscotti design file (https://claude.ai/artifact/Ev5UFTFwCHWPsUhfAubMX5#page-Recording-Audio-Status). It builds on the shipped *E · Quiet* recording pane (`RecordingUI/RecordingView.swift`) and the auto-stop countdown card (`AutoStopCountdownCard.swift`).

The UI consumes `CaptureState.state` and `CaptureState.warnings` (functional spec §7). Nothing here changes capture behaviour.

## 1. Severity

| Status | Level | Colour |
|---|---|---|
| `state == .reconnecting` | Normal, transient | Neutral sage |
| `.reconnecting` + `noMicAudio` / `noSystemAudio` (after 5 s) | Error | Red |
| `noMicAudio`, `noSystemAudio`, `silentMicAudio` | Error | Red (`signalRed` family) |
| `silentSystemAudio` | Informational | Amber (the "last 5 minutes" amber, never red) |

Red stays reserved for recording and errors, as in the Active Recording handoff.

## 2. Options explored

- **A · Warning card:** a card in the auto-stop slot, one row per warning, with an explanation and one action.
- **B · Track chips:** two always-present chips beside Elapsed / Left, `Mic` and `Mac audio`, with a small live meter when healthy and a coloured one-word state when not.
- **C · Status lockup:** a tag beside the RECORDING badge. Rejected: one tag can say only one thing, with no room for an explanation or an action.

## 3. Recommended design (B + A for errors + menu bar)

### 3.1 Recording pane
- **Track chips (always):** after the time chips, separated by a hairline: `[mic] MIC ▮▮▮▮` and `[speaker] MAC AUDIO ▮▮▮▮`. The meter is decorative (no level data needed; levels stay unwired) and stops under Reduce Motion.
  - Error warning on that track: chip turns red, icon slashed, value `No audio` or `Silent`.
  - `silentSystemAudio`: Mac audio chip turns amber, value `Silent`. **Nothing else** shows for this warning.
- **Reconnecting card:** while `state == .reconnecting`, a card in the auto-stop slot (above the status row): spinner, **"Reconnecting audio…"**, body "Your audio devices changed. Recording continues.", and an indeterminate bar (mirrors the countdown bar). Neutral sage. No button.
  - If a track raises `noMicAudio`/`noSystemAudio` while reconnecting, the card turns red: **"Still reconnecting your microphone…"** (or "…audio from your Mac…"), body "No mic audio for {n}s. Biscotti keeps trying, and the rest of the recording continues."
- **Error card:** for any red warning while recording normally, a card in the same slot with one row per red warning (amber is never in the card). Rows: slashed track icon in a red tile, title, one-line body. The first row may carry one action button.
- **Slot priority** (one card at a time): auto-stop countdown > reconnecting > error card. Auto-stop wins because it ends the recording in seconds.

### 3.2 Chrome
- **Sidebar "Recording now" row:** the "Recording" subtitle becomes the status: `Reconnecting audio…` (neutral), `⚠ No mic audio` / `⚠ No Mac audio` / `⚠ Mic is silent` / `⚠ 2 audio problems` (red). Amber shows nothing here.
- **Header REC pill:** a small warning glyph after the time for red warnings only.

### 3.3 Away from the window
- **Menu bar icon:** a small red dot on the recording icon for red warnings only.
- **Menu bar menu:** while recording, a status row under the recording header: neutral "Reconnecting audio…", red error title, or amber "Nothing is playing on this Mac".
- **Notification:** a red warning that persists **15 s** while the main window isn't frontmost posts one macOS notification (title and body from §4), **once per warning per recording**. Clicking it opens the recording. Amber and reconnecting never notify.

## 4. Copy

| Status | Title | Body | Chip | Action |
|---|---|---|---|---|
| reconnecting | Reconnecting audio… | Your audio devices changed. Recording continues. | — | — |
| reconnecting + no audio | Still reconnecting your microphone… / Still reconnecting audio from your Mac… | No mic audio for {n}s. Biscotti keeps trying, and the rest of the recording continues. | — | — |
| `noMicAudio` | No audio from your microphone | Your voice isn't being recorded right now. Biscotti is trying to reconnect. | No audio | Sound Settings… |
| `noSystemAudio` | Can't record audio from your Mac | Other people on the call aren't being recorded right now. Biscotti is trying to reconnect. | No audio | — |
| `silentMicAudio` | Your microphone is silent | Biscotti is only receiving silence. Check that your mic or headset isn't muted. | Silent | Sound Settings… |
| `silentSystemAudio` | Nothing is playing on this Mac | That's normal before the call starts or when everyone else is muted. | Silent | — |

"Sound Settings…" opens System Settings › Sound (input). "Mac audio" is the user-facing name for the system track.

## 5. Behaviour

- Everything follows `stateStream()`; no polling in the UI.
- Cards appear and disappear with the existing card transition; under Reduce Motion, no spinner rotation, bar slide or meter animation.
- A warning that clears removes its row/chip state immediately. No "recovered" toast.
- Accessibility: the reconnecting card is `role=status` (polite); the error card announces once when it appears. Chips have labels like "Microphone: no audio".
- Dark mode: use the existing dark tokens (`red`, `amber-*`, `sage`) — no new colours.

## 6. Out of scope

- Real audio level meters (levels stay unwired).
- A post-recording summary of outages on the meeting detail page (possible follow-up: "Mic audio missing 0:42–1:10").
