---
status: complete
---

# Functional Spec: Fluid v2 (FluidAudio Engine)

## 1. Goal

Add two new local speech-to-text engines, built on the FluidAudio library (https://github.com/FluidInference/FluidAudio), next to Whisper and Apple Speech — four engines total. To the user each is **a model option**, named after its model ("Parakeet Ultra" or "Cohere Nano"), with no mention of FluidAudio. They work like Apple Speech did: everything new lives behind the XPC boundary, and the app only learns about new engine choices.

**Which model ships is decided by a hardware test (§8).** The test runs the shortlisted models on our real meetings and locks one. The project aims to make that model the **new default** for new users, but only if it passes the test.

**Why:** Whisper is accurate but slow and memory-hungry. Apple Speech is fast but makes about twice as many errors that matter (technical terms) and runs only on macOS 26+. Research (`research/fluidaudio-models/research_summary.md`) found FluidAudio models that may beat both: they run on the Neural Engine, on every macOS version we support, with native word timings. One family (Parakeet) also supports custom vocabulary.

**Inputs:** `project_overview.md`; research in `research/fluidaudio-models/`; the Apple engine project (`../apple_speech_engine/`), whose patterns this spec follows unless it says otherwise; the earlier draft `../fluid_audio_engine/` (pre-Apple, out of date; used only for its glue notes).

## 2. Terms

| Term | Meaning |
|---|---|
| **Fluid engine** | The new engine (internal name `fluid`). Never shown to users. |
| **Candidate** | A model under test: Parakeet Ultra, Parakeet v3, Cohere 2.0 Nano (production engine), or Nemotron Unified 0.6B (probe only, §8.3). |
| **Locked model** | The one candidate the test phase picks. It is the only Fluid model the app offers. |
| **Model family** | A group of models that share one FluidAudio API: Parakeet TDT (Ultra, v3), Cohere (Nano), Unified (Nemotron). Each family needs its own adapter in the engine. |
| **Vocabulary boosting** | FluidAudio's custom-vocabulary pass for Parakeet (`VocabularyBoostingSession`). It needs a second small model (Parakeet CTC 110M, about 98 MB). |
| **Fluid ready** | The locked model (and the boosting model, once boosting is built, §6) is on disk. |

Apple terms (engine, Speaker ID, selection, recommended, target engine, effective custom vocabulary) keep their meaning from `../apple_speech_engine/functional_spec.md` §2. This spec generalizes them from two engines to four.

## 3. Scope

### In scope
1. A Fluid engine inside the existing `BiscottiTranscriber.xpc` (still one temporary sub-process per job).
2. Production adapters for the **Parakeet TDT family** (Ultra and v3) and the **Cohere family** (2.0 Nano). The Cohere adapter is built once FluidAudio exports Cohere word timings (#1237), and the model lock waits for it (§9).
3. Shared transcript assembly: the same SpeakerKit speaker attribution, `SegmentBuilder`, sanitizing, embeddings and storage as the other engines.
4. Automatic language handling (no picker) and a detected-language label on each transcript (§5).
5. **Optional, after the lock:** custom vocabulary through vocabulary boosting, built only if the locked model supports it (§6). Until then the Fluid engine has no custom vocabulary.
6. The test phase: a `sttlab fluid` step and a Nemotron probe, reusing the Apple validation's workspace, reference and report (§8).
7. Integration after the lock: two new rows (four total) in the Speech to Text Model sheet, onboarding, the Settings row, the Re-transcribe submenu and the custom vocabulary rules (§7).
8. A default-engine decision based on the test result (§7.5).
9. Unit, AI and manual tests (§10).

### Out of scope
- FluidAudio's own diarizers. SpeakerKit stays the diarizer.
- ~~More than one Fluid model in the app. The sheet shows exactly one Fluid row.~~ *Superseded 2026-12-09:* two Fluid models ship as two engines (§8.6 item 1). The sheet shows four rows.
- A language picker for the Fluid engine.
- Streaming or live transcription.
- Changes to Whisper or Apple Speech behaviour, except the four-engine generalizations listed in §7.
- Re-transcribing old meetings when the default changes. New transcripts only, as today.
- A production adapter for the Unified family (Nemotron). It is built only if the probe shows a clear win (§8.3), which would be a spec amendment.
- Cohere 2.0 full (2B). It is on the watch list, not the shortlist (about 4 GB download, small English gains).

## 4. The Engine (inside `Packages/Transcription`)

### 4.1 Behaviour
- **Input:** the same merged 16 kHz mono audio the other engines get, shared with SpeakerKit, so the word and speaker timelines line up exactly.
- **Output:** the same `TranscriptResult` as today. No downstream type changes.
- **Speaker attribution:** Fluid word timings are bridged into the same path Whisper and Apple use (words → SpeakerKit alignment → `SegmentBuilder` → `TranscriptSanitizer`). Speaker embeddings and voiceprints work the same for all four engines.
- **Model per job:** each job names a specific Fluid model through its method id (§4.3). Before the lock, the CLI and STTLab can run any production candidate. After the lock, the app only ever requests the locked model.

### 4.2 Word rules (all families)
Each word reaching SpeakerKit must have:
- **Text** with a leading space, because SpeakerKit joins words with no separator.
- **Start and end** in absolute seconds. **A word's end is the end of its last non-punctuation piece.** Parakeet emits sentence-final punctuation late (median 0.32 s, up to 3.3 s), and without this rule word ends stretch across pauses and break the 0.15 s speaker-split rule.
- **Probability** set from the model's confidence where available, or **1.0** where not. Never 0, because `TranscriptSanitizer` drops low-probability trailing words.
- **Punctuation and casing** kept from the model, since the UI and the LLM use the text verbatim.

### 4.3 Method ids
- Every Fluid model has its own `TranscriptionMethod` id. The final ids are `parakeet-ultra-v2` (Ultra with `melChunkContext` on) and `cohere-nano-v1` (see architecture §3.2). The engine maps an id to its model, family and settings. (The ids `parakeet-ultra-v1` and `parakeet-v3-v1` existed during testing and are deleted in Phase 6.)
- `TranscriptionMethod.engine` returns `.parakeet` or `.cohere` by family for these ids. Each transcript stores the id, as today, so the version picker's "(methodId)" label shows which model made it.

### 4.4 Long audio
- A 1-hour meeting runs as one job. Chunking happens inside the library. Parakeet uses 15 s windows with seam repair. Cohere uses **pause-aligned** chunking of about 20 s, never FluidAudio's overlapping sliding windows (research: every good published Cohere result used quiet-point cuts, and 20 s windows stay below the 256-token cap).
- **Cohere only:** a **loop guard**. When a window repeats a run of 8 or more words 3 or more times, split the window and decode again. If `cappedWindows` is above 0 (the token cap was hit and a window's tail dropped), log it, re-decode that window as two halves, and keep the better result.
- **Cohere only:** **verbatim** mode. Clean mode was seen dropping real clauses.

### 4.5 Model files and downloads
- Fluid models live in Biscotti's existing models folder, beside the Whisper and Speaker ID models, so the existing download and delete UI covers them.
- **Pinning:** exact FluidAudio version (initially `0.18.6`) and pinned model revisions. A FluidAudio or model upgrade is treated like a model change and needs at least a quick STTLab re-run before it ships.
- Downloads show **determinate** progress for Fluid engines (Cohere, Parakeet): FluidAudio's byte-weighted `DownloadProgress.fractionCompleted` is mapped (not forwarded raw): `ParakeetProgressMapper` re-bases Parakeet's 4 (or 3, fused) sequential per-call signals into one weighted 0→1 curve (network phase ≈85 % of the bar), and `rescaleCohereProgress` rescales Cohere's single-call fraction from its 0→0.5 cap to 0→1, before `DownloadProgressThrottle` (>= 1 % delta, monotonic, clamped to [0, 1]) dedupes for XPC. The mapped fraction is forwarded through the XPC boundary via `TranscriberStatusReporting.reportDownloadProgress(_:)` and displayed in the UI's `EngineDownloadState.downloading(fraction:)`. Whisper remains indeterminate. *(Updated 2026-12-10, originally indeterminate/A1.)*
- The Fluid model is a new download component (`ModelComponent`), separate from Whisper and Speaker ID. Speaker ID is still required for every engine.

### 4.6 Lifecycle
- Same per-job lifecycle as Whisper: load, run, unload, and the XPC process exits after the job.
- **Cancellation:** the app has no job cancel today, and this project adds none. The Fluid code honours Swift task cancellation (CLI, STTLab, tests) and releases its models when cancelled (architecture A9).
- **First-load compile:** Core ML compiles the model for the Neural Engine on first use, which can take tens of seconds. There's no job-level "Preparing…" stage, so during a job this time shows as the existing "Transcribing…". To avoid it, the model is warmed up right after download, with a "Preparing…" row state in the sheet and onboarding (architecture A6, A8).

### 4.7 XPC interface
- **No `@objc` protocol change is expected.** The existing JSON payloads already carry a `TranscriptionConfig` (method + optional locale) and a set of `ModelComponent`s. The Fluid engine adds new enum cases and method ids inside those payloads.
- Every XPC-visible change (new enum cases, new payload fields, any protocol change) is listed in the architecture doc for user review before it is built.

## 5. Language

- **No picker.** The Fluid engine detects the language itself. Parakeet Ultra covers 25 European languages automatically (v3 not kept). Cohere Nano covers 14 languages, including Arabic, Chinese, Japanese and Korean, with `language: nil` (automatic).
- **Detected-language label:** no candidate reports which language it heard, so after transcription the engine detects the language of the text with `NLLanguageRecognizer` and stores it in the transcript's existing `language` field. If detection is not confident, `language` is `"unknown"`, the engine's existing fallback (architecture A10).
- **Cohere and spaceless scripts:** when the detected language is Chinese or Japanese, chunk texts are joined with no separator.
- **Unsupported languages:** the model transcribes as best it can, and the output may be poor. This is the same as Whisper on rare languages. The UI states coverage ("25 languages" or "14 languages") as a trait (§7.1), so users can choose Whisper for broader coverage.

## 6. Custom Vocabulary

**Built after the lock, for Parakeet Ultra** (user decision 2026-12-09; supersedes "only if it's worth it"). Both models are locked (§8.6). Ultra supports vocabulary boosting; Cohere does not. Vocabulary boosting for Ultra is planned work, gated by the STTLab A/B (§6.2). The test pass criteria still do not depend on custom vocabulary.

### 6.1 Before boosting is built (and permanently if it is never built)
The Fluid engine has **no custom vocabulary**. It follows Apple's rules: the job sends no vocabulary and records an empty `vocabularyUsed`, the toggle shows off while the Fluid model is the target, and the same alerts apply (§7.4).

### 6.2 Boosting stage (Parakeet Ultra is locked; no longer optional)
- The engine runs FluidAudio vocabulary boosting after decoding. It updates word text in place and keeps the word timings. The Fluid engine then becomes a **vocabulary-capable** engine, like Whisper. The job sends the effective vocabulary.
- **Download:** the boosting model (Parakeet CTC 110M, about 98 MB) is **always** downloaded with the Fluid component, so there's one row, one download and one size caption.
- FluidAudio ignores terms shorter than 3 characters. Biscotti keeps sending them, and Whisper still uses them. This difference is documented, not worked around.
- Boosting is English-only. If the detected language (§5) isn't English, the engine skips boosting and records `vocabularyUsed = []` for that transcript.
- **Gate:** before enabling it, an STTLab A/B on the 16 meetings (with and without boosting, using each meeting's vocabulary as Biscotti would assemble it) must show it doesn't make transcripts worse. If it does, boosting isn't enabled and §6.1 stays in force.
- **Gate failed (2026-12-10).** The STTLab A/B showed vocabulary boosting degrades WER (+0.41pp with default thresholds, 1.2% precision). Stricter thresholds (cbw=0, minSimilarity=0.7) also failed. §6.1 stays in force: Ultra ships without custom vocabulary. The CTC model is not downloaded. The booster infrastructure (splice, session, STTLab CLI flags) is preserved for future tuning. See `results/vocabulary.md`.

## 7. Integration (after the lock)

### 7.1 Speech to Text Model sheet
- ~~A **third row** for the locked model. Row order: the recommended engine first, then the others in a fixed order (Fluid, Apple, Whisper).~~ *Superseded 2026-12-09:* two rows for the two locked models — four rows total (Cohere, Parakeet Ultra, Apple Speech, Whisper). Order set in the UI design step (see `ui_design.md` §2.5).
- Same row anatomy as the other two: Recommended badge, name, selection control (✓ Default / Choose Model), a 2×2 trait grid, a technical line and a primary action (Download / progress / Delete).
- **Name:** the model name only, for example "Parakeet" or "Cohere Nano". The technical line can carry the specific model and size (for example "Parakeet TDT 0.6B · 630 MB"), but never "FluidAudio".
- **Traits:** written from the test results after the lock (for example speed relative to Whisper, "25 languages", "Custom vocabulary" or "No custom vocabulary", depending on §6). Copy is set in the UI design step, with placeholders until the lock.
- **Availability:** every supported macOS version (FluidAudio needs macOS 14+). No disabled state.
- **Delete:** removes the Fluid model files, with the confirmation copy pattern of Whisper's ("This frees about N MB…").

### 7.2 Onboarding
- The Transcription row shows "Model: {name}" with "Change…", unchanged otherwise. It downloads whichever engine is the target.
- Size caption from the Fluid component size. Disk check per row, as for Whisper.

### 7.3 Settings row and Re-transcribe submenu
- **Settings → AI Enhancements → Speech to Text Model:** unchanged behaviour. It shows the target's label.
- **Re-transcribe submenu:** an item for each Fluid model (four items total), with the same rules as the others (enabled when ready, "(current transcription)" marker, disabled reasons "(not downloaded)", "(downloading…)", "(download failed)"). The current-transcription marker reads the method id's engine (§4.3).
- **Pipeline auto-jump rule (2026-12-10).** Supersedes `llm_features` §13.1 (auto-jump to Summary). When a pipeline run activates, the view picks a tab **once per run**: (a) **summary-only runs** (Generate / Regenerate) always go to `.summary` -- matching the existing §13.1 behaviour for manual Generate/Regenerate; (b) **transcription-driven runs** (recording, re-transcribe, retry) go to `.summary` when the summary is blank (the pipeline-status control is visible there), or `.transcript` when a summary already exists (the in-progress spinner is visible there). After that choice, later stage changes in the same run do not move the tab. When the run ends the flag resets so the next run can choose again. This prevents the bug where Re-transcribe briefly showed the Transcript tab, then jumped to Summary.

### 7.4 Custom vocabulary rules for four engines
The Apple rules (`../apple_speech_engine/functional_spec.md` §7) generalize from "Whisper vs Apple" to **"vocabulary-capable engines vs not"**:
- Effective custom vocabulary = the stored preference is on **and** the target engine is vocabulary-capable.
- **Turning the toggle on while the target can't use vocabulary:** the alert offers to switch to the **recommended vocabulary-capable engine** (the Fluid model if it is capable and recommended, else Whisper). Copy names that engine and its download size. Final copy is set in UI design.
- **Switching to an engine without vocabulary while it's on:** the existing "Turn Off Custom Vocabulary?" alert, with the engine's name substituted.
- **Deleting the target:** after a delete, the target moves to the recommended engine if it is ready, else to any other ready engine, else stays (shows Download). If that move turns vocabulary off, the delete confirmation adds the existing extra sentence.
- While the Fluid engine has no vocabulary support (§6.1), it behaves exactly like Apple in all of the above. If the boosting stage ships (§6.2), it behaves like Whisper.

### 7.5 Default engine
- ~~**The test decides.** If the locked model meets the pass criteria (§8.4) and beats Whisper overall, **Recommended becomes the Fluid model on every macOS version**.~~ **Superseded** by §8.6 (2026-12-09): recommendation by RAM, with two locked models. Whisper is never recommended for new users. See §8.6 for the full policy.
- **New users only** (user decision, as in the Apple project). When Recommended changes to Fluid, existing installs that finished onboarding with an empty selection are pinned to `whisper` once at launch, so their transcripts don't change engine, and they aren't forced into a large download at their next meeting. This is the Apple project's §4.4 migration, brought back for this case. New users get the recommended Fluid model by default. This also supersedes the `apple_speech_engine` functional spec §13 decision (Whisper default for new users on every macOS version).
- Users with an explicit selection keep it.

## 8. Test Phase (locks the model)

### 8.1 Harness
- **Same test as the Apple validation** (`../apple_stt_validation/`): the STTLab CLI and the existing `~/STTLabData/run1` workspace. That's 16 real meetings (13.4 h) with Whisper, SpeakerKit diarization and the reference transcript already computed, plus the run 1 LLM judgements reused where text matches.
- New command `sttlab fluid` runs each production candidate through the **production `Packages/Transcription` Fluid engine** (not a separate STTLab copy), so the test also validates the code that ships. It runs on the home Mac (macOS 15). No second Mac and no runner app are needed.
- `analyze prep` / LLM judging / `analyze final` gain Fluid columns: the report compares every candidate with Whisper, Apple and the reference.

### 8.2 What is measured (per candidate)
- WER against the reference (pooled and per meeting), plus substitutions, deletions and insertions.
- LLM-judged mistakes that matter (med + high) and high-severity mistakes, with and without technical terms.
- Speaker agreement with the reference, and word timing against the reference.
- Speed (real-time factor), peak engine memory and first-load time.
- Stability: completed or failed per meeting, plus hangs, dropped passages and repeated-text loops.
- **Parakeet Ultra:** `melChunkContext` on vs off. The better setting becomes part of the method.
- Custom vocabulary is **not** part of the model test. All candidates run without vocabulary. Boosting has its own A/B later, if it's built (§6.2).

### 8.3 Nemotron probe
Nemotron Unified 0.6B is probed through FluidAudio's own command-line tool (FluidAudioCLI) from STTLab, **without** a production adapter. Its output is bridged into the same analysis. It is promoted to a production adapter (spec amendment) only if it clearly beats the best production candidate on accuracy **and** speaker alignment. Its estimated word ends are the main thing to watch.

### 8.4 Pass criteria
A candidate passes only if all of these hold:
1. **Accuracy:** WER and LLM-judged mistakes that matter are at least as good as Whisper's.
2. **Speaker alignment:** speaker agreement with the reference is at least as good as Whisper's.
3. **Stability:** 16/16 meetings complete, with no hangs, no dropped passages and no repeated-text loops.
4. **Language support:** judged on coverage only (no non-English test meetings). The candidate covers at least English plus the major European languages. Coverage is reported side by side (Parakeet 25 European, Cohere 14 incl. CJK and Arabic, Whisper 99, Apple ~30–40 locales).

Speed and memory are reported with no hard bar.

### 8.5 Lock
- Among passing candidates, the user picks one, weighing accuracy first, then speed and memory, then language coverage, then whether custom vocabulary is possible later (Parakeet yes, Cohere no). **Decision rule — jargon and custom vocabulary (user, 2026-12-09):** a worse jargon rate is acceptable only if the user could fix it with a few key terms they use often. No user enters 20 terms. Few enter 5. So mostly favour the better model. The exception: if "enter your top 5 terms" could close the gap and swing the result, discuss before locking. See `results/parakeet.md` for the quantitative test of this rule. The decision and its numbers are recorded in `results/` in this project (as in the Apple validation).
- **The lock waits for Cohere** (user decision): the Parakeet runs and the Nemotron probe go first. Cohere Nano is run as soon as FluidAudio ships Cohere word timings, and the lock happens after that. Integration (§7) starts after the lock.
- If no candidate passes, the project stops after the test. The engine code stays unshipped, and we record why.

### 8.6 Decisions after Phase 5 results (2026-12-09)

Phase 5 results are in `results/parakeet.md`. All candidates passed the §8.4 criteria. The user locked **both** leading models:

1. **Two-model lock.** Cohere Transcribe 2.0 Nano (`cohere-nano-v1`) and Parakeet TDT Ultra with `melChunkContext` on (`parakeet-ultra-v2`). Both are user-selectable. This changes the "one locked model" rule in §2, §3 (scope), §7.1 (one row), and D1. Parakeet v3 and Nemotron are not locked; their leftovers are deleted (D9 updated). The old method ids `parakeet-ultra-v1` and `parakeet-v3-v1` (and any Nemotron id) are removed in Phase 6.

   **Two-model engine design (decided 2026-12-09, Option B: two engines).** `.fluid` is replaced by two engine cases, `.cohere` and `.parakeet`, giving four engines total: `.whisper`, `.apple`, `.cohere`, `.parakeet`. One `TranscriptionMethod` each. Everything engine-keyed (download state, vocabulary capability, recommendation, sheet rows, Re-transcribe menu, chosen-by-user flag) stays per engine. `ModelComponent.fluid` splits into `.cohere` and `.parakeet` (one per model, matching the two download folders). "Fluid" stays an internal detail of the Transcription package (shared pipeline code; e.g. an `isFluid` helper on the engine/method). `TranscriptionConfig` gets per-engine factories (`.cohere()`, `.parakeet()`), replacing `.fluid()`/`fluidCurrent`. No user-data migration is needed: the app layer never shipped `.fluid` (`SpeechEngineManager` has no Fluid support yet; Phase 9 adds the four-engine logic). Rationale: Option A (one `.fluid` engine with a model sub-selection) would force vocabulary capability, recommendation, download state, display and sheet rows to become per-model special cases everywhere.

2. **Recommendation policy (replaces §7.5 and the "test decides" rule).**
   - **Cohere Nano:** recommended for Macs with 16 GB RAM or more.
   - **Parakeet Ultra:** recommended for Macs with less than 16 GB RAM.
   - **Apple Speech:** never recommended.
   - **Whisper:** never recommended. It becomes the "long-tail language" choice.
   This supersedes §7.5's single-default model and the `apple_speech_engine` functional spec §13 (Whisper default for new users on every macOS version). New users get the RAM-appropriate Fluid model.

3. **Vocabulary boosting is planned work.** Because Ultra is locked, the Phase 8 boosting stage is no longer optional. The STTLab A/B gate stays: if boosting makes transcripts worse, it is not enabled and Ultra runs without vocabulary. See §6. **Gate failed (2026-12-10):** Ultra ships without custom vocabulary. See `results/vocabulary.md`.

4. **Upgrade UX for existing Whisper users (Phase 7 decision).** The sidebar shows an upgrade prompt to every user who has Whisper only by default (never chose it intentionally). Copy like "Upgrade to a more accurate model" (the final copy is designed in Phase 10). The prompt opens Settings and the model-choice sheet. **No dismiss action** on the prompt. ~~A Whisper user with custom vocabulary can still upgrade to Ultra, which supports vocabulary.~~ *Ultra no longer supports vocabulary (gate failed 2026-12-10). A Whisper user with custom vocabulary who upgrades to Ultra loses vocabulary support; the existing "Turn Off Custom Vocabulary?" alert covers this.*

   ~~**`sttEngineChosenByUser` flag (decided 2026-12-09).**~~ *Superseded 2026-12-10 by the generation rule below.* ~~A new persisted `Bool` setting, default `false`. Set `true` when the user picks an engine in the model-choice sheet or in onboarding (an explicit choice). Also set `true` as soon as the user clicks the sidebar upgrade prompt and the selection screen opens — seeing the choices and not changing is their choice. App-made writes (`persistTargetIfUnset()` default, the existing-user pin) do **not** set it. Existing users: onboarding saved the recommended engine (`"whisper"`) for everyone, so intent is unknowable; every existing Whisper user with the flag `false` sees the prompt. The prompt shows when: selected engine is Whisper **and** `sttEngineChosenByUser == false`. Apple users see no prompt. New users get Cohere (16 GB+ RAM) or Parakeet Ultra (< 16 GB) by default, so they see no prompt either.~~

   **`sttEngineChosenInGeneration` + `currentModelGeneration` (implemented 2026-12-10).** A persisted `Int` setting (`sttEngineChosenInGeneration`), default `0`. `SpeechEnginePolicy.currentModelGeneration` (a code constant, currently `1`) represents the latest model generation. The prompt shows when `sttEngineChosenInGeneration < currentModelGeneration` for **any** engine — not only Whisper. Stamped to `currentModelGeneration` when: (a) the model sheet opens (`onAppear`), or (b) onboarding's model-download step completes. App-made writes (`persistTargetIfUnset()`, existing-user pin) do **not** stamp it. Text: "New models available". This replaces the boolean `sttEngineChosenByUser` flag with a versioned scheme so future model additions can re-show the prompt by bumping `currentModelGeneration`.

   **Welcome alert (added 2026-12-11).** A native SwiftUI `.alert()` (app icon at top, bold title, body, buttons) shown on the first main-window appearance after launch when both `sttGenerationWelcomeShown < currentModelGeneration` AND `sttEngineChosenInGeneration < currentModelGeneration`. A new persisted `Int` setting `sttGenerationWelcomeShown` (default `0`) is stamped to `currentModelGeneration` when the alert is presented. Title: "More accurate, faster transcription"; body: "New models make half the errors, or run up to 16× faster."; primary: "See New Models" (opens Settings + model sheet); secondary: "Not Now" (cancel role, dismiss). New users never see it (onboarding stamps `sttEngineChosenInGeneration`). The sidebar "New models available" prompt remains but reverts to its original small size (metaText, spacingXS padding).

## 9. Delivery Stages (for the implementation plan)

1. **Production engine, no vocabulary:** the Parakeet TDT adapter (Ultra and v3), shared glue, language labelling, downloads, the CLI flag, and unit and AI tests.
2. **Test harness and Parakeet runs:** `sttlab fluid`, the Nemotron probe and the report changes. Run the Parakeet candidates on hardware.
3. **Cohere adapter and run:** *blocked until FluidAudio exports Cohere word timings (#1237; open PR #1240 started 2026-12-08).* Cohere adapter, loop guard, pause-aligned chunking; then run it in STTLab.
4. **Lock:** results write-up and model decision. ~~Non-locked adapters from another family are deleted; same-family variants stay.~~ **Superseded (2026-12-09):** both families locked; delete v3 and Nemotron only (§8.6).
5. ~~**Optional: vocabulary boosting** (§6.2). Only if the locked model is in the Parakeet family.~~ **Superseded (2026-12-09):** vocabulary boosting for Parakeet Ultra is planned work, not optional (§8.6). Includes its STTLab A/B gate.
6. **UI integration:** sheet rows, onboarding, Settings, Re-transcribe, four-engine vocabulary rules, default decision and the existing-user pin.
7. **Docs and final manual-test pass.**

Stages 1–2 don't depend on Cohere. Stage 3 waits for an external release, so the plan has a pause there.

## 10. Testing

- **Unit tests (CI, macOS 15, no models):** method id → model/family/engine mapping; config and payload encoding; token → word folding; punctuation end-time rule; leading space and probability defaults; Cohere loop guard and capped-window handling on synthetic token streams; language labelling; vocabulary splice on synthetic rescoring results (stage 5 only); component presence and delete; app-side four-engine selection, recommendation, vocabulary rules, delete fallback, migration, sheet/onboarding/Re-transcribe row states.
- **AI tests (`make test-ai`, human-run):** each production candidate end to end on the existing 3-speaker fixture (non-empty words with timings, speakers assigned, language label set). Stage 5 adds vocabulary boosting on a fixture with a known term.
- **Manual tests:** new `tx_fluid_*` steps (download, transcribe a recording, delete, re-transcribe, first-load compile). Mark the Transcription script `not-run` per the staleness rule.

## 11. Decisions Log

| # | Question | Decision |
|---|---|---|
| D1 | Number of Fluid rows | ~~One. The test picks the best model.~~ **Updated (2026-12-09):** two models locked as two engines (Option B, §8.6 item 1), four rows total. |
| D2 | Row name | The model name. No mention of FluidAudio. |
| D3 | Default | Aim for the new default; the test decides (§7.5). Decided: recommendation by RAM (§8.6). |
| D4 | Custom vocabulary | ~~Planned for Parakeet Ultra after the lock (§6, §8.6). Gated by the STTLab A/B. Not part of the model test.~~ **Gate failed (2026-12-10).** Ultra ships without custom vocabulary. Only Whisper supports vocabulary. See `results/vocabulary.md`. |
| D5 | Language | No picker; judged on coverage only (§5, §8.4). |
| D6 | Test harness | Same test as the Apple validation, through the production engine (§8.1). |
| D7 | Nemotron | Probe via FluidAudio's command-line tool; production adapter only if it clearly wins (§8.3). |
| D8 | Cohere timing | Hold the lock until Cohere timings ship (§8.5). |
| D9 | Non-locked adapters | ~~Delete the other family's adapter after the lock; keep same-family variants.~~ **Updated (2026-12-09):** both families are locked (Cohere Nano + Parakeet Ultra). Delete Parakeet v3 and Nemotron leftovers only. The shared Parakeet TDT adapter, the Cohere adapter and both locked catalog entries stay. |
| D10 | Boosting model download | Always downloaded with the Fluid component, once boosting is built. |
| D11 | Default change for existing users | New users only; existing users with no explicit choice are pinned to Whisper (§7.5). |

## 12. Constraints and Risks

- **Platform:** Apple Silicon, macOS 15+; runs in the hardened-runtime XPC service; no new permissions.
- **Packaging:** FluidAudio links its TTS and diarizer code unless `Packages/Transcription` moves to Swift tools-version 6.2. Whether that works with argmax-oss-swift is unconfirmed; the architecture step settles it (one `make build`). Linking unused code is acceptable if 6.2 fails.
- **Licenses:** Parakeet (CC-BY-4.0) needs attribution next to SpeakerKit's. Cohere (Apache-2.0) needs license and notice text.
- **External dependency:** Cohere's timing export is not in our control (§8.5 hold).
- **Library churn:** FluidAudio's patch releases have changed defaults. The exact pin and re-test rule (§4.5) cover it.
- **Unmeasured until the test:** full-meeting accuracy through v0.18.x, Mac memory and first-load time. Boosting on 1-hour audio is measured only if stage 5 runs.
