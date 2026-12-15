# Backlog: Known Issues and Follow-ups

Cross-project items and feature ideas that are not part of an active spec project. Each item says where its evidence lives. When an item becomes a project or task, link it here and tick it off.

## Transcription

- [ ] **Cohere word confidence is always 0.**
  - In the saved STTLab Cohere run, all 123,020 words have confidence 0, so the app clamps them to 0.01. The fluid_v2 spec expects the mean CTC posterior from FluidAudio's `CohereWordAligner` (`exp(mean score)`), and `CohereAdapter` passes `timing.confidence` through.
  - The cause is not traced: FluidAudio's aligner at our pin, the pipeline path that copies tokens, or the STTLab run.
  - Impact: anything that uses word confidence gets nothing useful for Cohere, and FluidAudio's confident-word gate in vocabulary boosting never acts.
  - Evidence: `specs/projects/fluid_v2/results/vocab_explore.md` §10.4 (branch `scosman/parakeet_vocab_explore`).

- [ ] **Vocabulary for Cohere** (after the confidence fix).
  - Retry CTC boosting on Cohere with the `specs/projects/parakeet_vocab/eval_method.md` method. Without confidence it was strongly net negative (29 big fixes vs 335 big damages on a sample).
  - Alternative: a learned **swap list** — a map from known mishearings to terms (e.g. a common mishearing → the jargon term), built from judged Parakeet or Cohere errors, applied only where the audio fit is good.
  - Evidence: `specs/projects/parakeet_vocab/results.md` §5.

- [ ] **Explore: use the Parakeet custom-vocabulary model on Cohere and Apple Speech output.** (Exploration needed.)
  - Parakeet's vocabulary boosting uses a separate CTC 110M model (`parakeet_vocab`). Test whether running that model over the same audio can boost terms in Cohere and Apple Speech transcripts too, which would give custom vocabulary on all four engines.
  - Open questions: how to align CTC word timings with another engine's words, what to use as the confidence gate (Cohere confidence is always 0, see above; Apple's confidence is untested), and the extra runtime and memory cost of a second model.
  - Overlaps with **Vocabulary for Cohere** above. Score it with the `specs/projects/parakeet_vocab/eval_method.md` method.

- [ ] **Proper validation of the Parakeet vocabulary gate.** The shipped thresholds were tuned and checked on the same 16 meetings (meeting-parity cross-validation only). Options (choose one or more):
  - leave-one-meeting-out cross-validation;
  - leave-terms-out cross-validation;
  - select 10 new meetings and test on them (judged, `eval_method.md`);
  - bootstrap error bars on the scores.

  Evidence: `specs/projects/parakeet_vocab/results.md` §4.

- [ ] **Optional: report the long-meeting findings to FluidAudio** (public issue [#1151](https://github.com/FluidInference/FluidAudio/issues/1151), counts only).
  - Possible findings to share: whole-meeting batch use; their confident-word gate at 0.99 is too lenient for us (0.9 plus a replacement-score floor works); the two-tier replace / show-both idea.
  - It is public, so it needs the user's OK first.

- [ ] **Compound-term guard for vocabulary boosting.**
  - The production gate cannot distinguish common-word compound brand names from real fixes. One such term produced 4 HIGH-tier big-damage swaps across 4 meetings (-40.0 HIGH score) in the 16-meeting validation.
  - A rule that demotes all-common-word compounds to LOW was considered but rejected because it also demotes high-value compound terms. Any guard needs testing on new judged data (not the validation set).
  - Evidence: `specs/projects/parakeet_vocab/validation.md` (Rule 4).

- [ ] **Vocabulary extraction quality.**
  - The store-derived effective vocabulary includes email addresses (25 unique across 13 meetings in the validation set) and at least one markup-like token from calendar data. These pass the 4-character letter/digit filter but are unlikely to appear in speech, so they waste boost budget and risk false matches.
  - Consider: a stricter filter (reject tokens with `@`, `.com`, HTML-like patterns) or a separate extraction pass that cleans calendar-sourced terms.
  - Evidence: `specs/projects/parakeet_vocab/validation.md` (Vocabulary section).

## App updates

- [ ] **Clearer update-available banner in Settings.**
  - Today the only sign of an update is a dot on the Settings icon, and Settings says little about what the dot means. Users can miss it.
  - Add a green banner at the top of Settings while an update is available (`UpdateStatus.updateAvailable` from `AppCore/UpdateChecker.swift`). Show the new version and a button that opens the release (or, once the item below is built, installs it).

- [ ] **In-app updater (Sparkle or similar).**
  - Download and install updates in the app, instead of sending users to the GitHub release page to download the DMG by hand.
  - Evaluate Sparkle against alternatives. Check: signature checks (EdDSA plus Developer ID), where the appcast is hosted (GitHub Releases?), and the privacy promise in `UpdateChecker` (contact `api.github.com` only, collect nothing). Sparkle's system profiling must stay off.
  - Depends on signing and notarization (Project 9).

## Storage

- [ ] **Setting to remove old recordings.**
  - A simple setting in Settings:
    - Title: "Keep Recordings"
    - Subtitle: "Moves audio files to trash after transcribing. Summaries, notes and transcripts remain in Biscotti."
    - Options, in this order: **Forever** (default), 6 months, 3 months, 2 months, 1 month, 14 days, 7 days, 1 day.
  - Only the audio files go to the Trash (recoverable by the user). The meeting, its transcript, summary, notes and speaker names stay.
  - Audio that hasn't been transcribed is never deleted automatically. Audio is removed only once its transcription has finished, so the transcript is safe.
  - Confirmation sheet when the user picks a setting that would remove audio from existing meetings:
    - Title: "Delete Audio from N Meetings?"
    - Body: "This will immediately delete the audio from N meetings, and will delete audio older than [X] going forward."
    - N counts only meetings whose audio would actually be removed (transcribed and older than the new setting).
  - Check before building: when the cleanup runs (launch, then periodically), that a meeting still recording or transcribing is never touched, and how meeting detail handles a missing recording (playback and re-transcribe disabled with a clear note, not an error).

## Export and sync

- [ ] **"Just files": store meetings as markdown files.** (Idea.)
  - Summaries, titles, transcripts and notes live as markdown files in a folder the user controls, instead of only inside the app's database.
  - Why: it's the ideal interop option. Obsidian works perfectly (a vault is just markdown in folders), and iCloud Drive sync works perfectly with no CloudKit work.
  - Related: a bigger version of **Auto-export meetings to a folder** below (files become the source of truth, not a copy), and an alternative to **Optional iCloud sync for the SwiftData store**.

- [ ] **Auto-export meetings to a folder.**
  - Option to save summaries and transcripts as markdown files in a folder outside the app, kept up to date automatically. This gives two things almost for free:
    1. Read access on mobile, if the default folder is in iCloud Drive.
    2. Obsidian integration: a vault is just markdown in folders.
  - UI principle: this is a power-user feature, so many settings are fine, but the default flow must be simple. Turning it on should take one toggle plus picking a folder from the suggested options, with good defaults for everything else. Put the rest (what to export, naming, conflict behaviour, and so on) under an "Advanced" disclosure or similar.
  - Layout: one folder per meeting, with the summary and the transcript inside.
  - Setting for what to export: summary only, or summary and transcript.
  - Folder picker with a clear design that highlights these options:
    - **iCloud Drive / Biscotti**, for read access on mobile.
    - **Obsidian**: detect the user's vault(s) and offer a `Biscotti` subfolder inside one.
    - **Custom folder** (standard picker; keep a security-scoped bookmark if it's needed).
  - Edits are the hard part, because users can edit summaries and transcripts in Biscotti.
    - P1: re-export when a meeting changes.
    - P2: conflict handling. Before writing, check whether the file on disk still matches what we last wrote (store a hash). If it matches, overwrite it. If not, the user may have edited it in another app and it may hold important information, so leave it alone and write a new file next to it with `[edited <date time>]` appended to the name (for example `Summary [edited 2026-01-01 14-22-22].md`; `:` is not allowed in macOS filenames).
  - Related: `specs/projects/obsidian_bear_export/` built one-click export to Obsidian, Bear and Apple Notes by URL scheme. Its `ExportDestination` design reserves a future `file` case (locator = file path), which this feature could use. Reuse its markdown exporter.

- [ ] **Optional iCloud sync for the SwiftData store.**
  - A setting to sync the meeting database across the user's Macs through CloudKit (SwiftData's `ModelConfiguration` with a CloudKit database).
  - Check before building:
    - CloudKit's model rules: no unique constraints, every property optional or with a default, all relationships optional. Our schema and its migrations may need changes.
    - Whether audio recordings sync (large files), or only transcripts and summaries.
    - An iCloud container entitlement and provisioning profile for the Developer ID build (Project 9).
    - The privacy story: today all data stays on the device. Sync must be opt-in and off by default.
