---
status: complete
---

# UI Design: Audio Route Supervisor

Mocks: the **Recording Audio Status** page in the Biscotti design file, section **"Round 2 · Chosen — status chips"** and **"Round 2 · Menu bar label"** (https://claude.ai/artifact/Ev5UFTFwCHWPsUhfAubMX5#page-Recording-Audio-Status). The sections below them are earlier explorations (cards, status tag, menu rows, notifications) and are **not** to be built.

**The macOS app's current code and look win over the mocks.** The mocks are rough: they show placement, states and copy. Where they differ from the shipped SwiftUI (`RecordingUI/RecordingView.swift`, `RecordingTimeChips.swift`, `AppShellUI/AppShellView.swift` `RecordingNowSection`, `MenuBarUI/MenuBarLabelView.swift`) in colour, font, spacing or row style, match the app. For example, the sidebar's selected recording row uses the app's accent wash, not the mock's red. This is not a licence for a redesign: change only what this document lists.

The UI consumes `CaptureState.state` and `CaptureState.warnings` (functional spec §7). Nothing here changes capture behaviour.

## 1. Severity

| Status | Level | Shown as |
|---|---|---|
| `state == .reconnecting`, ≤ 5 s | Normal, transient | Grey reconnecting chip |
| `state == .reconnecting`, > 5 s | Serious | Red reconnecting chip, sidebar note, menu bar text |
| `noMicAudio`, `silentMicAudio` | Serious | Red Mic chip, sidebar note, menu bar text |
| `noSystemAudio` | Serious | Red Mac audio chip, sidebar note, menu bar text |
| `silentSystemAudio` | Informational | Amber Mac audio chip only |

"> 5 s" is the same threshold that raises `noMicAudio` / `noSystemAudio` during a reconnect (functional spec §7), so the UI can treat "reconnecting and a `no*Audio` warning is set" as the long case. No separate UI timer.

## 2. Recording pane: status chips

The time-chip row (`RecordingTimeChips`) gains track chips **to the left of** Elapsed / Left, in the same pill style, with **no divider**:

`[Mic ▮▮▮▮] [Mac audio ▮▮▮▮] [Elapsed 14:52] [Left 15:08]`

- **Healthy:** each chip shows a track icon (`mic` / `speaker.wave.2`), the kicker label (`MIC`, `MAC AUDIO`) and a small live dot: **the existing RECORDING badge dot and its ripple, reused in sage** instead of red (minimal new code; the mocks' four-bar meter is superseded). Static under Reduce Motion, as the badge already is.
- **Warning on a track:** that chip turns red (`noMicAudio`, `silentMicAudio`, `noSystemAudio`) or amber (`silentSystemAudio`). The icon becomes the slashed variant (`mic.slash` / `speaker.slash`) and the meter is replaced by a one-word value: `No audio` or `Silent`. Use the app's existing red-wash and amber-warning chip treatments (the amber is the same as the last-5-minutes "Left" chip).
- **Reconnecting:** the two track chips are replaced by **one** chip: a small spinner and **"Reconnecting audio…"**.
  - ≤ 5 s: the same light grey pill as Elapsed.
  - > 5 s: red text and red wash, red spinner.
- Ad-hoc recordings (no "Left" chip) keep the track chips and Elapsed.
- No cards. The auto-stop countdown card is unchanged.

## 3. Sidebar "Recording now" row

Keep the current design (title, then the mono "Recording" subtitle, current colours and selection style). For serious issues only, append the status to the subtitle in bold:

`Recording · **No mic audio**`

Nothing is appended for a short reconnect or for `silentSystemAudio`.

## 4. Menu bar label

`MenuBarLabelView` currently shows only the recording icon while recording. For serious issues only, show short text beside the icon, in the same style as the existing next-meeting text. The menu itself is **not** changed.

## 5. Strings

Sidebar note and menu bar text use the same string. When several apply, show one, by priority:

| Priority | Case | String |
|---|---|---|
| 1 | Reconnecting > 5 s | Reconnecting audio… |
| 2 | `noMicAudio` | No mic audio |
| 3 | `silentMicAudio` | Mic is silent |
| 4 | `noSystemAudio` | No Mac audio |

Chip strings:

| Chip | Label | Value |
|---|---|---|
| Mic, healthy | MIC | (sage live dot) |
| Mac audio, healthy | MAC AUDIO | (sage live dot) |
| `noMicAudio` / `noSystemAudio` | MIC / MAC AUDIO | No audio |
| `silentMicAudio` / `silentSystemAudio` | MIC / MAC AUDIO | Silent |
| Reconnecting | — | Reconnecting audio… |

"Mac audio" is the user-facing name for the system track.

## 6. Behaviour

- Everything follows `stateStream()`; no polling in the UI.
- A warning that clears restores the chip immediately. No "recovered" message.
- Accessibility: each chip has a label ("Microphone: recording", "Microphone: no audio", "Reconnecting audio"); the reconnecting chip is a polite live region.
- Dark mode: the existing dark tokens; no new colours.

## 7. Not in this project

- Cards, notifications, menu items, a status tag beside RECORDING (explored, rejected).
- Audio level meters (real or decorative).
- A post-recording summary of outages on the meeting detail page.
