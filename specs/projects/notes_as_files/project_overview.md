---
status: complete
---

# Notes as Files

Meeting notes stop living in the SwiftData database and live as plain markdown files in a folder instead: one file per meeting, holding the AI summary and the user's notes. This replaces the "Auto-export meetings to a folder" backlog item (one-way export), whose analysis led here.

## Why

It unlocks a lot:

- Obsidian "integration": a vault is just markdown in folders.
- Access from mobile: default to an iCloud Drive folder named "Biscotti", so any app can open and edit the notes.
- Two-way sync: I edit in another app, and the edits appear in Biscotti.

## Design

### What lives where

- **Transcripts stay in the database.** They carry word timings, speaker IDs, versions and voiceprints that markdown can't hold. No transcript file.
- **One file per meeting, holding summary and notes.** The first tab in a meeting becomes "Notes" and shows this file. There's no split-out UI any more: a single tab of plain text. That's actually a cleaner UI. The file is:
  - the AI summary first,
  - then `# Notes`, followed by the notes taken during the meeting.
- **Live notes keep going into the `Meeting.notes` field, same as today.** That field isn't deprecated: it isn't rendered any more, but it is used. It's the saved record of notes taken during the meeting, and the pipeline injects it below `# Notes`.
- **The AI summary column stops being written.** Old database columns and content are not deleted, for safety. The database stays as a backup.

### Creating the file

- **No placeholder file.** After a recording, the Notes tab shows the summarizing spinner. Notes are saved in the database but not visible yet. The file is created once the summary exists, as: summary + `\n\n# Notes\n` + the live notes.
- **No live notes:** the `# Notes` section reads `[No notes recorded during meeting]`.
- **Summarizing fails:** a Retry button. If the user took notes, a secondary "Manual notes only" button fills the file instantly from the saved notes.
- **AI turned off, or no model downloaded:** create the notes-only file right at stop, with no spinner.
- **Waiting is a lock-out.** The user can't type in the Notes tab until the summary lands. Accepted for now.
- **When the AI may write.** Auto-runs only create a notes file for a meeting that has never had one, so a deleted note stays deleted and an old file syncing in later doesn't collide with a new one.

### Re-summarize

- Re-summarize reruns the full pipeline and replaces the whole file: new summary + `# Notes` + the live notes re-injected from the database, exactly as the first time.
- **Edited files are locked.** People often just edit the summary. If the file has changed at all since the pipeline wrote it (anywhere, including under `# Notes`), the user is warned "Re-summarize will lose your edits" and has to agree. How we track edits is for architecture (for example, a hash of the whole file or a precise modified time, as last written).

### The file is opaque text

- `# Notes` is just part of the template the pipeline writes. Nothing parses the file or splits it into summary and notes, so the user (or another app) can delete or move the heading freely.
- Everything that used the summary (MCP, Send-to, search, CSV export) uses the whole note instead. The search index uses one "notes" column instead of separate summary and notes columns.

### Frontmatter

- The file carries one frontmatter key, `biscotti_link: "biscotti://meeting/<id>"` (key name locked), for:
  1. playing audio,
  2. using the app,
  3. a future fallback for reconnecting files (below).
- Biscotti's editor hides the frontmatter and keeps it intact, including keys other apps add.

### Titles and filenames

- **The title lives in the database** (`Meeting.title`), as today. It is not in the frontmatter. The filename is a "best approximation" of it.
- **No AI guidance on titles.** The AI just generates the best possible title, as today.
- **No typing filter.** Users can type any character in a title. The database keeps it exactly; only the filename gets cleaned up.
- **The filename is the sanitized title**, using the existing filename cleanup (`SendFilename.sanitize`). Example: "1:1 Steve / Boris" keeps its exact title in Biscotti, while the file gets a safe name.
- **Title changes flow out only.** When the title changes in Biscotti (user rename, calendar link, AI title), the file is renamed to match. Renaming a file in another app doesn't change the meeting's title: Biscotti and the filename can drift apart, accepted.
- For reference: macOS rejects `/` in filenames; Finder hides `:` but it works in Biscotti and Obsidian. Name length is limited to about 255 bytes (less in practice: a 235-character, 255-byte test name failed in Finder), so the cleanup must cap the length.

### Sync

- **Moved and renamed files: follow a macOS bookmark.** Each meeting stores a bookmark to its file (as `AudioFileRef` already does for recordings), which macOS keeps pointing at the file through moves and renames on the same disk. If the bookmark resolves, follow the file; if it doesn't, the note was deleted. Rebuilding links from `biscotti_link` (for example after restoring the folder on a new Mac) is P2. To verify on hardware: bookmarks survive changes that iCloud syncs in from another device.
- **Ignore every file Biscotti didn't create.** iCloud conflict copies ("Name 2.md"), copies made in Finder and notes the user adds to the folder are invisible to Biscotti.
- **Deleting a notes file is exactly that: deleting the summary and notes.** Nothing more, nothing less. The meeting remains.
- **Check for changes, don't watch the folder.** Check the size and modified date of every tracked file when the app becomes active, and when a search runs if the last check is more than a minute old. Re-read and re-index only files that changed. Watch only the note open in the editor, which is the one case that needs instant updates. MCP reads files directly, so it's always current. Exactly what we store as the trigger (for example a "last file edit time" in SwiftData) is for architecture.
- **The other app wins.** When the open note changes in another app, the editor reloads. Anything typed but not yet saved is lost; autosave keeps that window to about a second.

### Location and migration

- **Default location.** `iCloud Drive/Biscotti` if the user has iCloud Drive, otherwise `~/Documents/Biscotti`. No onboarding step; Settings can change it. Changing the folder moves every notes file to the new folder, with a progress bar, and fails safely (nothing moved) if anything goes wrong. Update the marketing text, since notes in iCloud no longer "never leave your Mac".
- **Migration.** A one-time, non-destructive migration on launch writes existing summaries and notes into the folder in this format. Nothing in the database is deleted.

## Accepted costs

- Reads of summary and notes go to a file.
- Search needs a second update feed (from the change check, not just SwiftData history), and is stale for edits made while Biscotti is in the background until the next check.
- Saving can fail (folder unavailable): design for it.
- iCloud can move old files off the Mac (download on open, which fails offline): design for it.
- Edits arrive while a note is open in Biscotti: design for it.
