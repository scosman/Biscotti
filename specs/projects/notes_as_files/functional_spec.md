---
status: complete
---

# Functional Spec: Notes as Files

Each meeting's notes (AI summary plus the user's notes) live as one markdown file in a folder, instead of in the SwiftData database. Biscotti reads and writes that file, and picks up edits made to it in other apps. Everything else about a meeting (title, calendar data, audio, transcripts, speakers, tags) stays in the database.

See `project_overview.md` for the motivation. This spec is the complete behavior.

## 1. Terms

| Term | Meaning |
|---|---|
| **Notes folder** | The one folder holding every notes file. Flat: no subfolders. |
| **Notes file** | One markdown file per meeting, in the notes folder. |
| **Note body** | The notes file minus its frontmatter. What the user sees and edits. |
| **Live notes** | The timestamped notes typed during a recording. Saved to `Meeting.notes` at stop, as today. Never shown directly. |
| **Pipeline write** | Biscotti writing a whole notes file from a template: on creation, Re-summarize, Re-transcribe, "Manual notes only", "Start blank note", migration, CSV import. |
| **Edited** | The notes file differs from what Biscotti's last pipeline write produced (an edit in Biscotti or any other app). How this is tracked is decided in architecture. |
| **Tracked file** | A notes file Biscotti created (or adopted in migration) and follows. |

## 2. The notes folder

### 2.1 Default location

- If the user has iCloud Drive: `iCloud Drive/Biscotti` (that is `~/Library/Mobile Documents/com~apple~CloudDocs/Biscotti`).
- Otherwise: `~/Documents/Biscotti`.
- Biscotti creates the folder if it doesn't exist.
- No onboarding step chooses it. New users get the default silently; the macOS file-access prompt (if any) appears at the first file write.

### 2.2 Changing the folder (Settings)

- Settings shows the current folder, with **Show in Finder** and **Change…** (standard folder picker).
- Changing it moves every tracked notes file into the new folder, with a progress bar.
- The move is all-or-nothing: if any file can't be moved, files already moved are moved back, the folder setting is unchanged, and an error explains what failed.
- Filename collisions in the new folder get the usual suffix (§3.3).
- After the move, files left behind in the old folder that Biscotti didn't create stay where they are. The old folder is not deleted.

### 2.3 Folder unavailable

When the notes folder can't be read or written (signed out of iCloud, external drive missing, permission revoked):

- The Notes tab shows "Folder Unavailable" ("The notes folder <path> is unavailable.") with a **Retry** button. The editor is not shown, so nothing can be typed and lost.
- Pipeline writes are skipped. The meeting keeps its "needs a file" state, and the write happens on the next attempt once the folder is back (next app activation or next pipeline run).
- There is no database fallback for reading notes.

## 3. The notes file

### 3.1 Contents

```markdown
---
biscotti_link: "biscotti://meeting/7F3A2C1E-…"
---
<AI summary>

# Notes
<live notes>
```

- **Frontmatter:** exactly one key written by Biscotti, `biscotti_link` (name locked). Its value is the meeting's existing app link, which opens the meeting in Biscotti (and its transcript and audio).
- **Body:** the AI summary, then `\n\n# Notes\n`, then the live notes exactly as `NotesMarkdown` generates them today (the `### Notes During Meeting` section with timestamp links).
- **No live notes:** the line under `# Notes` is `[No notes recorded during meeting]`.
- **No summary** (AI off, or "Manual notes only"): the body starts directly with `# Notes`.
- No `# Title` heading, date line or attendee list in the file. The title lives in the database (§3.3).
- UTF-8, `\n` line endings, ends with one `\n`.

### 3.2 The file is opaque

- Nothing parses the body. `# Notes` is only part of the template; the user or another app may delete or move it freely.
- Biscotti's editor hides the frontmatter and writes it back unchanged on save, including keys other apps added. If the frontmatter is missing or invalid, Biscotti saves the body without adding one; `biscotti_link` is only written by pipeline writes.

### 3.3 Filenames

- **Name:** `<yyyy-MM-dd> <sanitized title>.md`. The date is the meeting's start date (or its creation date if it has none), in the user's local time zone.
- **Sanitizing:** the existing `SendFilename.sanitize` (strips `* " \ / < > : | ? # ^ [ ]` and control characters, collapses whitespace, strips leading dots). If the result is empty: `Untitled Meeting`.
- **Length:** the whole filename is capped at 200 bytes of UTF-8 (decomposed form), cut on a character boundary before `.md`. A Finder test showed 255 bytes is too long in practice.
- **Collisions:** if the name is taken, append `-2`, `-3`, … before `.md`. The check ignores case. Once assigned, a file keeps its suffix until the title changes.
- **Title changes flow out only.** When the title changes in Biscotti (user rename, calendar link, AI title), Biscotti renames the file to the new name (re-running the collision rule). If the rename fails, or the folder is unavailable, the old name stays and the rename is retried at the next title change or app activation.
- **Renaming in another app never changes the title.** The filename is only a "best approximation" of the title; they may drift apart.
- **No typing filter:** users can type any character in a title. Only the filename is cleaned.

## 4. Creating the notes file

### 4.1 After a recording (or audio import)

1. On stop, live notes are saved to `Meeting.notes`, as today.
2. While transcription and summarizing run, the Notes tab shows the summarizing progress state. There's no file yet and the user can't type in the tab.
3. When the summary is ready, Biscotti creates the file (§3.1) and the tab shows it.

### 4.2 AI off or no model

If AI Analysis & Summary is off, or no language model is downloaded, Biscotti creates the notes-only file right at stop. No progress state.

### 4.3 Summarizing fails

The Notes tab shows the failure with:

- **Retry** (primary): reruns summarizing.
- **Manual notes only** (secondary), when live notes exist: creates the notes-only file immediately from `Meeting.notes`.
- **Start blank note** (secondary), when there are no live notes: creates a file with an empty body.

### 4.4 When the AI may create a file

Automatic runs only create a file for a meeting that has **never had one**. A meeting whose file was deleted (§6.3) is never given a new file automatically. Only an explicit user action (Generate Summary, Re-summarize, Re-transcribe, Manual notes only, Start blank note) creates one.

A meeting that never had a file and has no pipeline running (for example, an older meeting with no summary or notes) shows "No notes yet" with **Generate Summary** (when a model is available) and **Manual notes only** (live notes exist) or **Start blank note** (none).

### 4.5 Imported meetings

- Imported audio follows §4.1–4.3 (no live notes).
- CSV import creates the file at import time:
  - `summary` column empty: the file body is the `notes` column as-is.
  - Otherwise: the normal template, with `summary` above `# Notes` and the `notes` column below.
  - Both empty: no file (the meeting has never had one).

## 5. Editing in Biscotti

### 5.1 The Notes tab

- The meeting's tabs become **Notes** and **Transcript**. Notes is first and the default.
- The Notes tab is one markdown editor showing the note body. The former Summary and Notes tabs are gone.
- Links `biscotti://meeting/<id>?tab=summary` and `?tab=notes` both open the Notes tab (they exist in already-sent notes and MCP output).
- Edits autosave as today. Any edit makes the file "edited".

### 5.2 Save failures

If a save fails (folder unavailable, file locked, disk full), the editor shows an inline "Couldn't save" error. Biscotti keeps retrying while the meeting is open. The unsaved text stays in the editor until it saves or the user leaves the meeting.

### 5.3 File not downloaded (iCloud)

If iCloud has moved the file off the Mac, opening the meeting starts the download and the tab shows "Downloading from iCloud…". Offline: "Can't download this note while offline" with **Retry**.

## 6. Changes from other apps

### 6.1 Finding changes

- Biscotti checks every tracked file for changes (size and modified time) when the app becomes active, and when a search runs if the last check is more than one minute old.
- Changed files are re-read and re-indexed for search.
- The note open in the editor is watched continuously and updates within about a second.
- MCP reads files directly, so it is always current.

### 6.2 Conflicts with the open editor

The other app wins. When the open note changes on disk, the editor reloads it. Text typed in Biscotti but not yet saved is lost; autosave keeps that window to about a second.

### 6.3 Deleted files

- Deleting a notes file deletes the meeting's summary and notes. Nothing else: the meeting, transcript and audio remain.
- The Notes tab shows "Notes file was deleted" with **Delete Meeting**, **Generate Summary** and **Start blank note**.
  - Generate Summary runs the full pipeline and creates a new file (template with the live notes from `Meeting.notes`).
  - Start blank note creates a file with an empty body. Typing directly is not possible in this state.
- Search drops the deleted note's text.

### 6.4 Moved and renamed files

- Biscotti follows each tracked file through moves and renames (by macOS bookmark), anywhere on the same disk.
- If the file can no longer be found, it counts as deleted (§6.3).
- Files Biscotti didn't create are ignored: iCloud conflict copies (`Name 2.md`), copies made in Finder, and other notes in the folder.

## 7. Re-summarize and Re-transcribe

### 7.1 Re-summarize

- Re-summarize (including with a per-meeting custom prompt) reruns the full pipeline and replaces the whole file: new summary + `# Notes` + the live notes from `Meeting.notes`.
- If the file is edited, the user must confirm first. Reuse the existing warning ("Regenerating will replace the summary you edited for this meeting."), reworded to "…will replace your edits to this meeting's notes."
- The confirmation holds for that run only, in memory. Edits made while it runs are overwritten when it finishes.
- On a meeting whose file was deleted, Re-summarize creates a new file.

### 7.2 Re-transcribe

- File exists and is **edited**: when the user chooses Re-transcribe, Biscotti asks right away whether to also replace the notes with a new summary: **Replace Notes** or **Keep Notes**. Same wording style as §7.1.
- File exists and is **not edited**: no question; after transcription, the summary pipeline replaces the file.
- Replace Notes: after transcription, the summary pipeline replaces the whole file, as Re-summarize does. The approval is held in memory until that run ends.
- Keep Notes: the transcript updates and the file is untouched.
- No file yet (never had one): no question; the file is created as in §4.1.
- File deleted: no question; no file is created.

## 8. Deleting a meeting

Deleting a meeting in Biscotti moves its notes file to the Trash.

## 9. Other features

| Feature | Change |
|---|---|
| **Search** | Indexes the note body as one "notes" field, replacing separate summary and notes fields. Matches snippets from it. Fed by the change check (§6.1) as well as database changes. |
| **MCP** | `biscotti_get_meeting` replaces `summary` and `notes` with one `notes` field: the note body, `null` when there's no file. Tool and schema descriptions updated (search fields, `app_url` tab names). |
| **Send to Obsidian** | Removed from the Send-to menu: the notes folder replaces it. Stored "sent to Obsidian" records stay readable (the destination value is kept so existing records still decode) but are no longer shown. |
| **Send to Bear / Apple Notes** | Same as today (title heading, date line, attendees, tags), except the summary and notes sections become the note body. The notes file's frontmatter isn't included. "Already sent" detection hashes the new content. |
| **Copy (Notes tab)** | Copies the note body. |
| **CSV export** | Writes the note body into `notes` and leaves `summary` empty. Import handles that shape (§4.5), so round trips don't duplicate text. |
| **AI speaker naming, title generation** | Unchanged. They read the transcript, not the notes. |

## 10. Migration

### 10.1 When it runs

A full-screen migration screen appears at launch when all of these are true:

- onboarding is complete,
- at least one meeting has a non-empty summary or notes in the database,
- migration state is not `done` (§10.4).

It cannot be skipped.

### 10.2 The screen

- Explains that notes now live as markdown files, readable in other apps and, with iCloud, on iPhone and iPad.
- Shows the folder it will use (§2.1) with **Change…**.
- **Continue** starts the migration. This is the first file write, so the macOS file-access prompt appears here, in context.
- A progress bar while files are written, then the app opens normally.
- If access is denied or the folder can't be written: an error with **Try Again** and **Change…**.

### 10.3 What it writes

For each meeting with a non-empty summary or notes in the database:

- The file body is the template (§3.1): summary, `# Notes`, then `Meeting.notes` (or the placeholder if empty).
- Meetings with neither get no file and count as "never had one".
- A meeting whose summary was hand-edited (`editedSummary = true`) starts as **edited**, so Re-summarize warns. Others start unedited.
- The database's summary and notes are left untouched. After migration, Biscotti never writes `Meeting.summary` again; `Meeting.notes` is still written at recording stop (§4.1).

### 10.4 Migration state

Stored in user defaults: `notStarted`, `started` or `done`.

- `notStarted`: show the migration screen (§10.2) when §10.1 applies.
- `started`: set when the user presses Continue. If the app quits or crashes before finishing, the next launch resumes migration automatically, showing only the progress overlay (the user already agreed and chose the folder).
- `done`: set when every meeting has been handled. The screen never shows again.

## 11. Migration safety and downgrades

Migration must be safe to run many times, and safe across downgrades. The failure to prevent: install the new version, edit notes in files, install an older version (which may drop database fields it doesn't know), install the new version again, and migration runs fresh and overwrites the edits.

Rules:

1. **Never overwrite or delete a notes file during migration.** Files are only ever created, and creation fails rather than replacing an existing file.
2. **Adopt before creating.** Before writing a meeting's file, migration scans the folder for a file whose `biscotti_link` names that meeting. If one exists, it is adopted as the tracked file (counted as edited) and nothing is written.
3. **Per-meeting state is plain database data.** The bookmark, edit baseline and "has had a file" are SwiftData fields, added the usual additive way. An older version may drop them; rules 1–2 keep that safe (see limitations). App-level settings (migration completed, folder location) live in user defaults.
4. **The database is never cleared.** Summary and notes columns are kept as a backup.
5. **Resumable.** If migration is interrupted (crash, quit), the next launch resumes it (§10.4); rules 1–2 make the rerun harmless.

Accepted limitations:

- After a downgrade that drops the new fields, the next migration re-adopts every file by `biscotti_link` and counts it as edited (Re-summarize asks first). Notes files the user had deleted are recreated from the database copy. No file is overwritten.
- Edits made in an older Biscotti after a downgrade go to the database only and are not brought into the files on re-upgrade.

## 12. Privacy copy

Notes in iCloud Drive leave the Mac. Update copy that says notes never leave the Mac, without weakening the audio and transcript claims (which remain true):

- `README.md` (the "Meeting notes stay private and local" row, the FAQ).
- In-app copy that says nothing leaves the Mac in a way that covers notes (onboarding welcome, AI download text). Exact strings listed in architecture.

## 13. Testing requirements

- **Migration:** run it repeatedly on the same data; simulate a downgrade (clear the new per-meeting fields, keep the files, edit some files) and rerun; interrupt it mid-way and rerun. After every run: no file overwritten, no duplicate files, database unchanged.
- **Change check:** external edits, deletes, moves and renames are detected; Biscotti's own writes aren't reported as external edits.
- **Filenames:** sanitizing, the 200-byte cap with emoji and decomposed accents, case-insensitive collisions, renames on title change.
- **Manual hardware tests** (new ManualTestApp script or app-level checklist): the file-access prompt on the migration screen for iCloud Drive and `~/Documents`; bookmarks surviving moves and renames, including changes synced in by iCloud from another device; an iCloud file moved off the Mac, opened online and offline; editing the open note in Obsidian.

## 14. Out of scope

- Transcript files. Transcripts stay in the database only.
- Typing in the Notes tab while summarizing runs.
- Changing a meeting's title by renaming its file.
- Reconnecting files by `biscotti_link` outside migration (for example, after restoring the folder on a new Mac). P2.
- Conflict handling between several Macs editing the same notes.
- Crash-safe live notes during recording (backlog).
