---
status: complete
---

# Implementation Plan: Fluid v2

Phases follow the delivery stages in `functional_spec.md` §9. Details live in `architecture.md` and `components/`. Every phase that touches `Packages/Transcription` marks the `tx_*` manual tests `not-run` (CLAUDE.md staleness rule).

**Mac needed:** Phase 1 (build check, revision SHAs), Phase 4 (build check), and Phases 5, 6 (hardware runs). The other phases can be coded on the Linux VM; CI builds and tests them.

## Phases

### Stage 1: Production engine, no vocabulary
- [x] **Phase 1: Package, types and model files.**
  - Tools 6.2 + FluidAudio `exact: 0.18.6, traits: []`; verify on a Mac (architecture §2.3), with the fallback if needed.
  - `.fluid` cases; `.all` → `required(for:)` at every call site (architecture §3).
  - Method ids, `FluidModelCatalog` with recorded revision SHAs.
  - `FluidModelStore` (download, presence with revision marker, delete).
  - Engine download, presence, delete and disk-check branches.
  - Tests (`fluid_engine.md` §2–3, §14).
- [x] **Phase 2: Fluid transcription pipeline.**
  - `ParakeetTDTAdapter`, `FluidSTT`.
  - `FluidWordBuilder`, `FluidSegmenter` (placeholder constants), `FluidResultBridge`, `FluidLanguageLabeler`.
  - `processAudio` Fluid branch, warm-up and `TranscriberStatusMessage`.
  - CLI `--engine fluid --method`.
  - Unit tests and `FluidAIModelTests` (`fluid_engine.md` §4–9, §13–14).

### Stage 2: Test harness and Cohere build
- [x] **Phase 3: STTLab Fluid tooling.**
  - `sttlab fluid` and `fluid-load`.
  - Analysis challenger slot and the judge-file rename, plus `merge_decisions.py --from`.
  - `--segment-params`.
  - `repeatedRun` flag (builds the pure repeated-run detector that `CohereLoopGuard` reuses later).
  - `nemotron-probe` and `build_fluidaudiocli.sh`.
  - NOTES.md runbook and tests (`sttlab_fluid.md` §1–5, §7, §9).
- [x] **Phase 4: Cohere adapter build.** *User decision (2026-12-09): build now, ahead of Mac runs, with FluidAudio pinned to `main` revision `4f2da07` (PR #1240 word aligner + #1243 fp16 pow fix). Re-pin to a tagged release when one ships. If Cohere shows timing issues in testing, wait for #1237 before locking.*
  - Bump the FluidAudio pin to `main` revision `4f2da071b5c4d2fd948676163fb55a4a78e5de3c`.
  - Cohere API addendum to `fluid_engine.md` (from the real API at the pinned revision).
  - `CohereAdapter`, `CohereLoopGuard`, capped windows, spaceless-script bridge rule.
  - Catalog entry, plus unit and AI tests.
  - Update `build_fluidaudiocli.sh` to the same revision.

### Stage 3: Mac runs
- [x] **Phase 5: Mac runs (Mac).**
  - Runs: Parakeet Ultra (default and `melChunkContext` on), Parakeet v3, the Nemotron probe, and Cohere Nano — all on the pinned `main` revision.
  - Analyze, then judge (with reuse). Judged head-to-head: Ultra mcc-on vs Cohere Nano (3,945 regions, 10 Sonnet judges).
  - Segment tuning: committed `FluidSegmenter.Parameters.tuned` values (3/8/30 s, kept placeholders) and wrote `results/segmenting.md`.
  - Interim `results/parakeet.md` with full Cohere results and judged head-to-head. Nemotron did not clearly win (WER 10.54% vs Whisper 10.35%, worst speaker agreement and word timing); no spec amendment.

### Stage 4: Lock
- [ ] **Phase 6: Results and two-model lock.**
  - Re-pin FluidAudio to upstream `FluidInference/FluidAudio` revision `21da845be254c736aa7f02e68e0b5e129f8deb6f` (the strided-copy fix merged upstream). Re-pin to a tagged release when one ships. Currently on fork `scosman/FluidAudio` branch `fix/cohere-alignment-strided-copy` at `f037511` for the Cohere strided-copy perf fix (see `fluidaudio_cohere_alignment_slow_path.md`).
  - Write `results/overview.md` with the pass/fail table (`sttlab_fluid.md` §8).
  - **User decision (2026-12-09): lock both models.** Cohere Transcribe 2.0 Nano (`cohere-nano-v1`) and Parakeet TDT Ultra with `melChunkContext` on. Ultra needs a new method id (the mcc-on setting changed from the original `parakeet-ultra-v1`; assign one, e.g. `parakeet-ultra-v2`). Both are user-selectable.
  - **Open design question (propose, then the user decides, then amend architecture):** how two Fluid models fit the engine model. Options include one `.fluid` engine with two selectable models, or two engine entries. This affects `fluidCurrent`, `SpeechEngineManager`, the existing-user pin, and the Speech to Text Model sheet (now four rows: Cohere, Parakeet Ultra, Apple Speech, Whisper). The coding agent proposes; the user decides.
  - After the design decision above: set the method id(s) for both locked models (Ultra mcc-on needs a new id).
  - Delete Parakeet v3 and Nemotron leftovers only (catalog entries, adapter code if separate from the shared Parakeet TDT adapter, and tests). The shared Parakeet TDT adapter stays for Ultra. The Cohere adapter stays. Updates D9.
  - Build the deferred Cohere loop-guard split-and-re-decode and capped-window re-decode-as-two-halves (functional spec §4.4), informed by the loop patterns seen in the Phase 5 runs.
  - Measure `{Size}`, `{N}`, `{LangCount}` for **both** locked models.
  - Default decided (2026-12-09): recommendation by RAM (see functional spec §8.6). Implement in Phase 9.

- [x] **Phase 7: Decide upgrade-model UX** (decided 2026-12-09).
  - **Decision:** recommend an upgrade in the **sidebar** for every user who has Whisper only by default (never chose it intentionally). Copy like "Upgrade to a more accurate model" (the UI design is reviewed with the user in Phase 10). The prompt opens Settings and the model-choice sheet.
  - A persisted "engine chosen by user" flag is needed: existing users whose Whisper selection was written by the existing-user pin (§2.4 of `app_integration.md`) or who never made a selection count as "by default". Users who pick Whisper in the sheet or onboarding count as intentional.
  - Keep the custom-vocabulary check: a Whisper user with custom vocabulary can still upgrade to Ultra, which supports vocabulary.
  - Recorded in `functional_spec.md` §8.6 and `ui_design.md` §7. The UI design itself is reviewed with the user in Phase 10.

### Stage 5: Vocabulary boosting
- [ ] **Phase 8: Vocabulary boosting for Parakeet Ultra.**
  - Parakeet Ultra is locked (2026-12-09), so this phase is no longer optional.
  - Review the `vocabularyApplied` result field (architecture §4).
  - CTC model in the component; `FluidVocabularyBooster` splice; `supportsCustomVocabulary = true`.
  - STTLab A/B gate (keep the gate: if it fails, boosting stays off and Ultra runs without vocabulary).
  - Tests (`fluid_engine.md` §11).

### Stage 6: UI integration
- [ ] **Phase 9: App logic for three engines (now four models).**
  - `SpeechEngineManager`, policies, `SpeechEngineDisplay`, `EngineDownloadState.preparing`.
  - `TranscriptionService` components and vocabulary.
  - Existing-user pin in `AppCore`.
  - Settings and Meeting Detail logic.
  - **Recommendation policy by RAM** (2026-12-09 decision): Cohere recommended for 16 GB+ Macs; Parakeet Ultra recommended for less than 16 GB. Apple Speech and Whisper are never recommended. Implement in `SpeechEnginePolicies`.
  - **Four-row sheet:** Cohere, Parakeet Ultra, Apple Speech, Whisper (order reviewed with the user in Phase 10).
  - **Sidebar upgrade prompt** (Phase 7 decision): for users with Whisper by default only. Needs the persisted "engine chosen by user" flag. Opens Settings and the model-choice sheet.
  - Tests (`app_integration.md` §2–3, §7–10).
- [ ] **Phase 10: UI.**
  - Sheet four rows, order, alerts, "Language:" line.
  - `SpeechEngineLanguages` + `LanguageListFormatter` help tags.
  - Onboarding row, Re-transcribe submenu, licence notices.
  - **Run the UI design by the user before building.** The rough notes in `ui_design.md` §7 are the starting point; the user approves the final design.
  - Sidebar upgrade prompt copy and layout (Phase 7 decision, `ui_design.md` §7.2).
  - Tests (`app_integration.md` §4–6, §8, §10; UI design §8 checklist).

### Stage 7: Docs and manual tests
- [ ] **Phase 11: Docs and manual-test pass.**
  - `tx_fluid_*` manual-test steps (architecture §8).
  - CLAUDE.md and `specs/research/` updates (new engine, STTLab Fluid runbook).
  - Human hardware pass, including the XPC first-load check; commit the results.

- [ ] **Phase 12: Backlog.** Decide each open backlog item with the user, then close or dismiss them all.
