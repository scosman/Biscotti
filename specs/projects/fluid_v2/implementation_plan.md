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
  - `.cohere` and `.parakeet` engine/component cases; `.all` → `required(for:)` at every call site (architecture §3).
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
- [x] **Phase 6: Results and two-model lock.**
  - Re-pin FluidAudio to upstream `FluidInference/FluidAudio` revision `21da845be254c736aa7f02e68e0b5e129f8deb6f` (done, commit `76938e4`; a `// TODO` remains to re-pin to a tagged release when one ships).
  - Write `results/overview.md` with the pass/fail table (`sttlab_fluid.md` §8).
  - **User decision (2026-12-09): lock both models.** Cohere Transcribe 2.0 Nano (`cohere-nano-v1`) and Parakeet TDT Ultra with `melChunkContext` on (`parakeet-ultra-v2`). Both are user-selectable.
  - **Two-model engine design (decided 2026-12-09, Option B: two engines).** Replace `.fluid` with `.cohere` and `.parakeet` — four engines total. Everything engine-keyed stays per engine. `ModelComponent.fluid` splits into `.cohere` and `.parakeet`. `TranscriptionConfig` gets `.cohere()` and `.parakeet()` factories. "Fluid" stays an internal detail. No user-data migration. See architecture §3.1–3.2 and functional spec §8.6 item 1 for the full record. Rationale: Option A (one `.fluid` engine with model sub-selection) would force per-model special cases everywhere.
  - Delete the old method ids `parakeet-ultra-v1`, `parakeet-v3-v1` (and any Nemotron id). Delete Parakeet v3 and Nemotron leftovers (catalog entries, adapter code if separate from the shared Parakeet TDT adapter, and tests). The shared Parakeet TDT adapter stays for Ultra. The Cohere adapter stays. Updates D9.
  - Build the deferred Cohere loop-guard split-and-re-decode and capped-window re-decode-as-two-halves (functional spec §4.4), informed by the loop patterns seen in the Phase 5 runs.
  - Measure `{Size}`, `{N}`, `{LangCount}` for **both** locked models.
  - Default decided (2026-12-09): recommendation by RAM (see functional spec §8.6). Implement in Phase 9.

- [x] **Phase 7: Decide upgrade-model UX** (decided 2026-12-09).
  - **Decision:** recommend an upgrade in the **sidebar** for every user who has Whisper only by default (never chose it intentionally). Copy like "Upgrade to a more accurate model" (the UI design is reviewed with the user in Phase 10). The prompt opens Settings and the model-choice sheet.
  - The `sttEngineChosenByUser` flag is needed (decided 2026-12-09; full rules in Phase 9 and functional spec §8.6 item 4): existing users whose Whisper selection was written by the existing-user pin or who never made a selection count as "by default". Users who pick Whisper in the sheet or onboarding count as intentional.
  - ~~Keep the custom-vocabulary check: a Whisper user with custom vocabulary can still upgrade to Ultra, which supports vocabulary.~~ *Ultra no longer supports vocabulary (gate failed 2026-12-10). A Whisper user with custom vocabulary who upgrades to Ultra loses vocabulary support; the existing "Turn Off Custom Vocabulary?" alert covers this.*
  - Recorded in `functional_spec.md` §8.6 and `ui_design.md` §7. The UI design itself is reviewed with the user in Phase 10.

### Stage 5: Vocabulary boosting
- [x] **Phase 8: Vocabulary boosting for Parakeet Ultra.**
  - Parakeet Ultra is locked (2026-12-09), so this phase is no longer optional.
  - Review the `vocabularyApplied` result field (architecture §4).
  - CTC model in the component; `FluidVocabularyBooster` splice; `supportsCustomVocabulary = true`.
  - STTLab A/B gate (keep the gate: if it fails, boosting stays off and Ultra runs without vocabulary).
  - Tests (`fluid_engine.md` §11).

### Stage 6: UI integration
- [x] **Phase 9: App logic for four engines.**
  - `SpeechEngineManager`, policies, `SpeechEngineDisplay`, `EngineDownloadState.preparing` — generalized from three engines to four (`.whisper`, `.apple`, `.cohere`, `.parakeet`).
  - `TranscriptionService` components and vocabulary. **Vocabulary capability:** only Whisper supports custom vocabulary (Parakeet, Cohere and Apple do not — gate failed 2026-12-10, `results/vocabulary.md`).
  - Existing-user pin in `AppCore`. The pin must **not** set `sttEngineChosenByUser`.
  - Settings and Meeting Detail logic.
  - **Recommendation policy by RAM** (2026-12-09 decision): Cohere recommended for 16 GB+ Macs; Parakeet Ultra recommended for less than 16 GB. Apple Speech and Whisper are never recommended. Implement in `SpeechEnginePolicies`.
  - **Four-row sheet:** Cohere, Parakeet Ultra, Apple Speech, Whisper (order reviewed with the user in Phase 10).
  - **`sttEngineChosenByUser` flag** (decided 2026-12-09, functional spec §8.6 item 4): new persisted `Bool`, default `false`. Set `true` when the user picks an engine in the model-choice sheet or in onboarding (explicit choice). Also set `true` as soon as the user clicks the sidebar upgrade prompt and the selection screen opens — seeing the choices and not changing is their choice. App-made writes (`persistTargetIfUnset()` default, the existing-user pin) do **not** set it. Existing Whisper users with the flag `false` see the sidebar upgrade prompt. Apple users: no prompt. New users get the RAM-appropriate Fluid engine by default, so no prompt.
  - **Sidebar upgrade prompt** (Phase 7 decision): shows when selected engine is Whisper **and** `sttEngineChosenByUser == false`. **No dismiss action.** Clicking it sets the flag `true` and opens Settings → the model-choice sheet.
  - Tests (`app_integration.md` §2–3, §7–10).
- [x] **Phase 10: UI.**
  - Sheet four rows, order, alerts, "Language:" line.
  - `SpeechEngineLanguages` + `LanguageListFormatter` help tags.
  - Onboarding row, Re-transcribe submenu, licence notices.
  - **Build without a pre-build review** (user decision 2026-12-09, autonomous run). Follow the current code as the main guide plus the rough notes in `ui_design.md` §7. Log every UI decision for the user's review at the Phase 11 stop.
  - Sidebar upgrade prompt copy and layout (Phase 7 decision, `ui_design.md` §7.2).
  - Tests (`app_integration.md` §4–6, §8, §10; UI design §8 checklist).

### Stage 7: Docs and manual tests
- [x] **Phase 11: Docs and manual-test pass.**
  - `tx_fluid_*` manual-test steps (architecture §8).
  - CLAUDE.md and `specs/research/` updates (new engine, STTLab Fluid runbook).
  - Human hardware pass, including the XPC first-load check; commit the results.
  - *Docs and manual-test-step definitions are done. The hardware pass was carried forward to `specs/projects/parakeet_vocab/backlog.md` B2 and done by the user on 2026-12-12 (all manual-test steps pass; commit `56a8f8d`).*

- [x] **Phase 12: Backlog.** Decide each open backlog item with the user, then close or dismiss them all. *Carried forward to `specs/projects/parakeet_vocab/backlog.md` and decided there (B1 closed; B2–B5 dismissed).*
