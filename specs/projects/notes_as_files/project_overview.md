---
status: draft
---

# Notes as Files

Meeting notes stop living in the SwiftData database and live as plain markdown files in a folder instead: one file per meeting, holding the AI summary and the user's notes. This replaces the "Auto-export meetings to a folder" backlog item (one-way export), whose analysis led here.

## Why

It unlocks a lot:

- Obsidian "integration": a vault is just markdown in folders.
- Access from mobile: default to an iCloud Drive folder named "Biscotti", so any app can open and edit the notes.
- Two-way sync: I edit in another app, and the edits appear in Biscotti.

## Design

- **Transcripts stay in the database.** They carry word timings, speaker IDs, versions and voiceprints that markdown can't hold. No transcript file.
- **One file per meeting, holding summary and notes.** The first tab in a meeting becomes "Notes" and contains:
  - the AI summary first,
  - then `# Notes`, followed by any live notes the user took during the meeting.
  - There's no split-out UI any more: a single tab of plain text. That's actually a cleaner UI.
- **Splitting the file.** The summary is everything above the `# Notes` line. If the user deletes the `# Notes` heading, a save fails. When the AI writes a summary, it goes at the top, followed by `\n\n# Notes\n`.
- **Frontmatter.** The file carries a markdown metadata field linking back to the Biscotti meeting, for:
  1. playing audio,
  2. using the app,
  3. detecting moved files.

  Biscotti's editor hides the frontmatter and keeps it intact (including keys other apps add).
- **Moved and renamed files.** Reconnect files to meetings by the meeting ID in the frontmatter, not by path. The stored path is just a cache. A file moved outside the folder is treated as deleted; moved back, it reconnects. Duplicated files share an ID: keep the tracked one and ignore the copy.
- **Renaming a file in another app renames the meeting** (the title follows the file name).
- **Deleting a notes file is exactly that: deleting the summary and notes.** Nothing more, nothing less. The meeting remains.
- **When the AI may write.** Auto-runs only create a notes file for a meeting that has never had one, so a deleted note stays deleted and an old file syncing in later doesn't collide with a new one.
- **Sync is the fun part.** Watch the folder and pick up external writes: the UI updates for any open notes, and search updates its index. Maybe store a "last file edit time" in SwiftData as the trigger. Design TBD.
- **Default location.** `iCloud Drive/Biscotti` if the user has iCloud Drive, otherwise `~/Documents/Biscotti`. No onboarding step; Settings can change it. Update the marketing text, since notes in iCloud no longer "never leave your Mac".
- **Migration.** A one-time, non-destructive migration on launch moves existing summaries and notes into the folder in this format. The old database columns and content are not deleted, for safety: we just stop writing them, and the database stays as a backup.

## Accepted costs

- Reads of summary and notes go to a file.
- Search needs a second update feed (from the folder watcher, not just SwiftData history).
- Saving can fail (folder unavailable): design for it.
- iCloud can move old files off the Mac (download on open, which fails offline): design for it.
- Edits arrive while a note is open in Biscotti: design for it.
