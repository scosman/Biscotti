---
status: complete
---

# UI Design: Notes as Files

Native SwiftUI, using the existing design system (`DesignSystem` tokens, `Banner`, serif titles, sage accent). Behavior is in `functional_spec.md`; this doc covers what each surface looks like and says. The migration overlay has a visual comp: [Biscotti — notes migration overlay](https://claude.ai/artifact/3v1AgixvmPzHGPk3ct9SHC).

## 1. Meeting screen

### 1.1 Tabs

- The tab picker shows **Notes | Transcript** (was Summary | Transcript | Notes). Notes is first and the default.
- The transcript version picker stays on the Transcript tab, unchanged.
- The Copy button on the Notes tab copies the note body.

### 1.2 ⋯ menu

- New item **Show Notes File in Finder** (icon `doc.text.magnifyingglass`), directly after "Reveal recording in Finder". Shown only when the meeting has a tracked file that can be found.
- **Regenerate Summary** keeps its name and sheet.
- **Send to** lists Bear and Apple Notes only (Obsidian removed).
- No path line above the editor. The migration screen and Settings explain the folder.

### 1.3 Notes tab states

The editor fills the tab when a file exists. Every other state is a centered block in the style of today's "No summary yet": a 15pt secondary-ink message, an optional 13pt sub-line, then buttons (primary = `.borderedProminent`, secondary = `.bordered`, destructive = borderless red text).

| State | Message / sub-line | Buttons |
|---|---|---|
| **Pipeline running** (transcribing, speakers, preparing) | Today's stage progress list (`EnhancementPipelineView`), unchanged | — |
| **Summary streaming** | Today's read-only editor with "Generating summary…" above it. It shows only the summary as it arrives, which is the top of the file. When the summary completes, the file is written and the editor switches to the full, editable note. | — |
| **Never had a file** | "No notes yet" | **Generate Summary** (when a model is available); secondary **Manual Notes Only** (live notes exist) or **Start Blank Note** (none) |
| **Summarizing failed** | "Couldn't generate the summary." | **Retry**; secondary **Manual Notes Only** or **Start Blank Note**, as above |
| **File deleted** | "Notes file was deleted" / "The meeting, transcript and audio are still here." | **Generate Summary** (hidden without a model), **Start Blank Note**, **Delete Meeting…** (destructive text button, opens the usual confirmation) |
| **Folder unavailable** | "Folder Unavailable" / "The notes folder <path> is unavailable." (path in mono, abbreviated with `~`) | **Retry** |
| **Downloading from iCloud** | Small spinner + "Downloading from iCloud…" | — |
| **Offline, file not downloaded** | "Can't Download Notes" / "This note is in iCloud and your Mac is offline." | **Retry** |
| **No transcript and no file** | Today's "No transcript available." | — |
| **AI off or no model, never had a file** | "No notes yet", plus today's settings hint line ("An AI model is needed to summarize." / "Turn on AI summaries in Settings…") as a sub-line | **Start Blank Note** or **Manual Notes Only**; borderless **Open Settings** |

"Never had a file" and "Summarizing failed" share one view: the primary action (Generate Summary or Retry) and the message change, while the secondary button logic is the same.

**Couldn't save** is not a centered state: the existing red `Banner` ("Couldn't save your notes. Retrying…") sits above the editor, which stays visible and editable. It disappears when a save succeeds.

**External change while open:** the editor reloads in place, with no banner.

### 1.4 Prompts and dialogs

**Re-transcribe** (only when the file is edited). An alert right after the user picks an engine:

- Title: "Also replace this meeting's notes?"
- Message: "Biscotti can write a new summary from the new transcript. This replaces the notes file, including your edits."
- Buttons: **Keep Notes** (default), **Replace Notes**, **Cancel**.

**Regenerate Summary** (edited file): today's inline warning in `SummaryPromptSheet`, reworded to "Regenerating will replace your edits to this meeting's notes."

**Delete Meeting** confirmation message: "This permanently deletes the recording and transcript, and moves the notes file to the Trash."

## 2. Migration overlay

A full-window overlay covering the main window (sidebar included), in the onboarding style: paper background, centered column, serif headline, footer lockup. See the comp for exact layout.

### 2.1 Intro

- Headline (serif, 40pt): "Your notes are now files"
- Sub-line: "Each meeting's summary and notes are now a markdown file you can open in any app — like Obsidian, or the Files app on your iPhone with iCloud Drive."
- Folder card (white card, hairline): folder icon tile, "Notes folder" label, the path in mono (`iCloud Drive › Biscotti`), **Change…** button.
- Footnote under the card (12.5pt secondary): "With iCloud Drive, your notes sync through your iCloud account. Audio and transcripts stay on this Mac."
- **Continue** (primary, large). macOS may then ask for folder access.

### 2.2 Progress

- Headline: "Moving your notes…"
- Progress bar with mono label "212 of 412". No buttons.
- When done, the overlay fades out to the app.

### 2.3 Error

- Headline: "Couldn't write to this folder"
- Sub-line explaining the cause, for example "Biscotti doesn't have permission to use <path>. Allow access in System Settings › Privacy & Security › Files and Folders, or choose another folder."
- Folder card as in §2.1.
- **Try Again** (primary) and **Change…** (secondary, on the card).

### 2.4 Resume after interruption

- Headline: "Finishing moving your notes…"
- Progress bar only.

## 3. Settings

- New section **Notes**, right after General, with one row:
  - Title "Notes Folder", sub-line with the path in mono.
  - Trailing **Show in Finder** and **Change…** (bordered, small).
- **Change…** opens the folder picker, then a confirmation alert: "Move 412 notes to <folder>?" with **Move** (default) and **Cancel**.
- While moving: a sheet with "Moving notes…" and a progress bar.
- On failure: alert "Couldn't move your notes" / "Nothing was moved. <reason>" with **OK**.

## 4. Copy changes

- **README:** replace "Meeting notes stay private and local" with wording that's true with iCloud ("Notes are plain files you control"). Keep the audio and transcript claims. FAQ "Is it really private?": add one sentence that notes sync through iCloud Drive if the notes folder is there.
- **Onboarding welcome** ("Nothing you say ever leaves your Mac.") stays: audio and transcripts don't leave the Mac. Exact strings to review are listed in architecture.
