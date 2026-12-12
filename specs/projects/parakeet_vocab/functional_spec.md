---
status: complete
---

# Functional Spec: Parakeet Custom Vocabulary

Evidence for every decision here is in `results.md`; the method is in `eval_method.md`. "Ultra" = Parakeet TDT Ultra (`parakeet-ultra-v2`, the production Parakeet). Builds on the `fluid_v2` branch.

## 1. Scope

In scope:

1. Word-builder fixes for all Parakeet transcripts (§2).
2. Vocabulary boosting for Ultra with a two-tier gate (§3–§5).
3. CTC model download and lifecycle (§6).
4. Engine policy and UI re-enable (§7).
5. LLM prompt support for `(a/b)` markers (§8).
6. STTLab support and reusable eval scripts (§9).
7. Validation on all 16 STTLab meetings (§10).
8. Manual tests (§11).

UI is small and fully specified in §5 and §7, so there is no separate `ui_design.md`.

Out of scope: Cohere vocabulary (backlog), aliases of any kind, vocabulary UI changes (term entry, per-term settings), re-tuning the gate, re-transcribing old meetings automatically, non-English boosting.

## 2. Word builder (`FluidWordBuilder`)

Applies to every Parakeet and Cohere transcript, with or without vocabulary.

1. **Boundary rule = FluidAudio's `buildWordTimings` rule:**
   - A token that starts with `▁` or whitespace starts a new word.
   - A **bare boundary token** (only `▁` or whitespace) starts a new word at the next non-empty piece. Parakeet writes numbers as a bare `" "` then digit pieces. Today they are joined to the previous word ("about5"); after the fix, "about 5".
   - The first piece when no word is open starts a word.
2. **Documented differences from FluidAudio** (kept on purpose):
   - A new-word token that holds only punctuation (e.g. `" -"`, `" '"`) is appended to the previous word. No punctuation-only words.
   - `<unk>` is skipped (FluidAudio skips only `<blank>`, `<pad>` and empty).
   - Word end = end of the last speech piece, not trailing punctuation (fluid_v2 functional spec §4.2).
   - Probability = mean of speech-piece confidences, clamped to [0.01, 1.0]; 1.0 when none are reported.
   - Monotonic start and end times.
3. **Conformance test:** a token-stream fixture with real Parakeet token patterns (bare `" "` + digits, decimals, `" -"`, `" '"`, acronyms with dots, contractions, a leading punctuation token, `<unk>`). The test asserts that our word boundaries equal FluidAudio's public `buildWordTimings(from:)` output, except where the documented differences apply. The fixture text is synthetic (not from private meetings); token shapes come from the Parakeet vocabulary.
4. Existing unit tests that use invented token shapes (`"▁3"`) are kept. New tests use the real shapes.

## 3. When boosting runs

Boosting runs for a transcription job when **all** of these are true:

1. The engine is Parakeet (Ultra).
2. Custom vocabulary is on and the effective vocabulary for the meeting is not empty. The effective vocabulary is assembled by the existing `VocabularyService` from **all sources**: user terms, attendee names, company names and uncommon calendar words.
3. After the booster's term filter (§3.1), at least one term remains.
4. The transcript's language label (`FluidLanguageLabeler`) is `en`. The CTC model is English-only, so this is a model limit, not a missing test.
5. The CTC model is present or can be downloaded (§6).

### 3.1 Term filter (booster only)

- Drop terms with fewer than 4 letters and digits (3-character terms only damaged transcripts in testing).
- Remove duplicates without regard to case (keep the first spelling).
- Keep each term's text exactly as entered. That text is what the transcript shows.
- Whisper keeps receiving the full unfiltered list (no change).

### 3.2 `vocabularyApplied` and `vocabularyUsed`

No change to the existing semantics (fluid_v2 functional spec §6.2):

- `vocabularyApplied = true` when the boosting pipeline ran, even with 0 replacements.
- `false` when it was skipped (non-English, empty after the filter, CTC model unavailable, or rescoring failed).
- Engines without vocabulary support report `nil`.
- `vocabularyUsed` follows the existing rules for a capable engine.

## 4. Boosting pipeline

1. **CTC model:** FluidAudio `CtcModelVariant.ctc110m` (`FluidInference/parakeet-ctc-110m-coreml`, about 98 MB), pinned to a recorded Hugging Face revision.
2. **Rescorer:** `VocabularyBoostingSession` with FluidAudio's default config and default thresholds. One `CustomVocabularyTerm(text:)` per filtered term, no aliases.
3. **Windows:**
   - Split the word list into windows of at most 30 s. To end a window, cut at the largest gap between words in the last third of the candidate window.
   - Window audio = from the first word's start − 0.5 s to the last word's end + 0.5 s, clamped to the audio.
   - Timings are window-local.
4. **One token per word:** the rescorer gets one `TokenTiming` per `FluidWord` (token = `" "` + word text, confidence = word probability). Its `wordRange` therefore indexes our words directly; add the window's start index. Never apply a `wordRange` computed from raw decoder tokens.
5. **Candidates:** every `RescoringResult` with `shouldReplace`, a `wordRange` and a `replacementWord`. The term is the filtered term whose text equals `replacementWord` (ignoring case). Sort by start index. A candidate that overlaps an earlier accepted candidate is dropped.
6. **Gate** (features defined exactly in `eval_method.md` §6):

   | Tier | Rule | Action |
   |---|---|---|
   | HIGH | term length ≥ 4, word probability < 0.9, term fit > 0 | Replace |
   | LOW | not HIGH; term length ≥ 4, word probability < 0.99, term fit > −1.5, original frequency ≤ 5 | Write `(original/term)` |
   | — | anything else | Keep the original |

   The thresholds are constants in one place, with a comment that points to `eval_method.md` and `results.md`.
7. **Failure handling:** if the CTC model is missing or fails to load, or rescoring returns nothing because of an error, the job completes with the unboosted words and `vocabularyApplied = false`. It is logged and is never a user-visible error. Boosting must never fail a transcription.
8. **Performance:** measured in validation (§10). Expectation: rescoring adds about 10–40 s per hour of audio in a release build (debug measured 15–80 s per meeting). If a 60-minute meeting adds more than 60 s in release, report it to the user before shipping.

## 5. Output text (UX)

No datastore schema change. Results are plain word text in the existing transcript words.

**Punctuation handling (both tiers):** "core" = the replaced span's text without the first word's leading punctuation and the last word's trailing punctuation. The removed leading and trailing punctuation is kept around the new text.

| Tier | Original span | Result words | Example |
|---|---|---|---|
| HIGH | `fresco.` | the term's words; the trailing `.` is kept on the last word | `Fresko.` |
| HIGH | `lane graph,` | `LaneGraph,` | |
| LOW | `fresco.` | one word: `(fresco/Fresko).` | |
| LOW | `gonna get` | one word: `(gonna get/Gonaget)` | |

(Examples use invented terms.)

- **Order:** original first, then the term, joined by `/` in parentheses. No spaces around `/`.
- **Timing:** a HIGH term that has several words spreads the span's time evenly by character count (existing `splitReplacementText`). A LOW marker is one word that spans the whole original span.
- **Probability:** the minimum over the replaced span (both tiers).
- **Term text:** exactly as the user entered it. Sentence-start casing is not changed.
- **Downstream behavior:** search indexes the marker text, so both forms can be found. Speaker attribution, segmentation (`FluidSegmenter`: a trailing `.` still ends a sentence) and the result bridge treat a marker as a normal word.
- **Reading a marker:** the user clicks the line to play its audio and decides (existing behavior; no new UI).

## 6. CTC model download and lifecycle

1. **New download:** when the user downloads Parakeet, the CTC model downloads as part of the same job. The progress bar covers both, weighted by bytes (about 632 MB Parakeet + 98 MB CTC). The disk-space estimate includes it. Download state, failure and retry work as for Parakeet today; a CTC failure fails the Parakeet download, as any other part would.
2. **Existing Parakeet installs (upgrade):** Parakeet counts as present and ready without the CTC model. The CTC model is fetched at the start of the next transcription job that needs boosting (§3), in the existing model-download step of the job, with the existing status message. If that fetch fails (offline), the job runs without vocabulary (§4.7), and the next job tries again.
3. **Presence:** Parakeet readiness depends only on the Parakeet files. The CTC model has its own presence check (files plus revision marker).
4. **Delete:** deleting Parakeet also deletes the CTC model (existing behavior).
5. **Cache location:** under the app's models directory (`models/FluidInference/parakeet-ctc-110m-coreml/`), not FluidAudio's default Application Support folder.

## 7. Engine policy and UI

1. `SpeechEngine.supportsCustomVocabulary` = Whisper and Parakeet. Cohere and Apple stay unsupported.
2. **Speech to Text Model sheet:** the Parakeet row trait changes from "No custom vocabulary" (minus) to "Custom vocabulary" (check), with help text "Works for English meetings." Cohere keeps "No custom vocabulary".
3. **Settings vocabulary section:**
   - The existing "Requires {engine}" alert and message keep their logic. The list of capable engines now reads "Whisper and Parakeet Ultra".
   - The vocabulary engine offered (`SpeechEnginePolicy.vocabularyEngine`): the recommended engine if it is capable; otherwise **Parakeet Ultra**, if this Mac can run it; otherwise Whisper.
4. **"Turn Off Custom Vocabulary?" alert** in the model sheet: no logic change. It now appears only when switching to Cohere or Apple with vocabulary on.
5. **Re-transcribe alert on vocabulary change:** no logic change. It now applies to Parakeet meetings too, because it keys on vocabulary-capable engines.
6. Copy that says "only Whisper supports custom vocabulary" anywhere in the app or docs is updated.

## 8. LLM prompts

In `IntelligencePrompts`, add one sentence to the transcript instructions of the analysis (speaker) and summary system prompts:

> Some words in the transcript are written as (A/B): the speech engine was unsure whether the speaker said A or B. Use the context to pick the likely one, and never write the (A/B) form in your output.

Test it with the local model on one transcript that has markers. The summary must not contain `(…/…)` forms, and it should use the right term where the context makes it clear.

## 9. STTLab and eval tooling

1. `sttlab fluid run --vocab-json …` uses the production pipeline (same code as the app), so STTLab results equal app results.
2. `sttlab fluid boost` (offline rescore on saved tokens) also calls the production booster. Its experiment options (raw mode, CTC 0.6B, custom thresholds, aliases) are removed, except a `--gate off` option that writes every candidate as HIGH (for future tuning runs). It keeps the count-only diagnostics and per-replacement events, including the tier chosen.
3. `sttlab vocab export` writes each STTLab meeting's real effective vocabulary (from the Biscotti store via `VocabularyService`) to a JSON file in the private workspace, with an option to add an extra term list (the validation jargon list) to every meeting.
4. `experiments/STTLab/scripts/vocab_eval/` (from the explore branch): `extract.py`, `judge_prompt_template.md`, `score.py`. `score.py` gains a mode that scores the production tiers from the events (instead of re-deriving tiers from thresholds).

## 10. Validation (all 16 STTLab meetings)

1. **Vocabulary per meeting:** the meeting's real effective vocabulary (all sources) **plus** the 31-term jargon list from the explore work, as if the user had entered it (private file in the workspace).
2. **Run:** `sttlab fluid run` with Ultra, production pipeline, on all 16 meetings (decode + boost).
3. **Checks before judging:**
   - The diagnostics show `spanMismatches == 0`.
   - The production tiers equal the explore results for the same tokens and the jargon-only list (parity check on 2 meetings with `sttlab fluid boost`).
   - Rescore time and peak memory are recorded per meeting (release build).
4. **Judge:** every HIGH and LOW swap, with `eval_method.md` §4 (Sonnet judges, glossary, an 80-swap second-judge overlap).
5. **Score** with `eval_method.md` §5 and apply the §8 decision rules. Report:
   - the method table for the production tiers vs no gate;
   - a per-term table (in chat; counts only in committed docs);
   - attendee-name results separately (a new term class);
   - marker density per meeting.
6. **If a rule fails:** stop and decide with the user. Do not re-tune silently.
7. Write `validation.md` in this project (counts only).

## 11. Manual tests and unit tests

- **`tx_fluid_parakeet_vocab` (action):** in the ManualTestApp, transcribe the 3-speaker fixture via XPC with Parakeet Ultra and a fixed vocabulary list (two spoken terms + one unspoken sound-alike). Displays the full transcript (segments with speaker labels and times), a per-term analysis (occurrence count and context excerpts), and LOW marker details.
- **`tx_fluid_parakeet_vocab_ok` (humanQuestion):** asks the human to judge whether spoken terms appear correctly, the unspoken sound-alike is not forced in, and the transcript reads normally. Also covers the loaded-model success path end-to-end (real CTC `.mlmodelc` files on hardware).
- **CTC upgrade path (unit tests, not manual):** covered by `FluidModelStoreCTCTests` in `Packages/Transcription`:
  - `ensureBoostingModel` invokes the download when CTC is absent (recorded through the `_boostingDownloadOverride` seam).
  - `loadBoostingModels` returns nil for a non-boosting model (Cohere).
  - A CTC fetch failure causes `loadBoostingModels` to return nil — the job runs unboosted with `vocabularyApplied == false` (§4.7, §6.2).
  - `ensureBoostingModel` is a no-op for non-boosting models.
  - **Not unit-testable:** the CTC-present skip path (`boostingModelPresent` → true → no download) needs real `.mlmodelc` files; it is covered on hardware by `tx_fluid_parakeet_vocab`. The loaded-model success path (`CtcModels.load` → non-nil → `vocabularyApplied == true`) likewise needs real models and is covered by the same hardware step.
- Existing `tx_*` steps that this change can affect are already `not-run`. Keep them `not-run`.
