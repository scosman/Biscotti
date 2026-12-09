---
status: complete
---

# Implementation Plan: Fluid v2

Phases follow the delivery stages in `functional_spec.md` §9. Details live in `architecture.md` and `components/`. Every phase that touches `Packages/Transcription` marks the `tx_*` manual tests `not-run` (CLAUDE.md staleness rule).

**Mac needed:** Phase 1 (build check, revision SHAs) and Phases 4, 5, 6 (hardware runs). The other phases can be coded on the Linux VM; CI builds and tests them.

## Phases

### Stage 1: Production engine, no vocabulary
- [ ] **Phase 1: Package, types and model files.**
  - Tools 6.2 + FluidAudio `exact: 0.18.6, traits: []`; verify on a Mac (architecture §2.3), with the fallback if needed.
  - `.fluid` cases; `.all` → `required(for:)` at every call site (architecture §3).
  - Method ids, `FluidModelCatalog` with recorded revision SHAs.
  - `FluidModelStore` (download, presence with revision marker, delete).
  - Engine download, presence, delete and disk-check branches.
  - Tests (`fluid_engine.md` §2–3, §14).
- [ ] **Phase 2: Fluid transcription pipeline.**
  - `ParakeetTDTAdapter`, `FluidSTT`.
  - `FluidWordBuilder`, `FluidSegmenter` (placeholder constants), `FluidResultBridge`, `FluidLanguageLabeler`.
  - `processAudio` Fluid branch, warm-up and `TranscriberStatusMessage`.
  - CLI `--engine fluid --method`.
  - Unit tests and `FluidAIModelTests` (`fluid_engine.md` §4–9, §13–14).

### Stage 2: Test harness and Parakeet runs
- [ ] **Phase 3: STTLab Fluid tooling.**
  - `sttlab fluid` and `fluid-load`.
  - Analysis challenger slot and the judge-file rename, plus `merge_decisions.py --from`.
  - `--segment-params`.
  - `repeatedRun` flag (builds the pure repeated-run detector that `CohereLoopGuard` reuses later).
  - `nemotron-probe` and `build_fluidaudiocli.sh`.
  - NOTES.md runbook and tests (`sttlab_fluid.md` §1–5, §7, §9).
- [ ] **Phase 4: Parakeet runs (Mac).**
  - Runs: Ultra (default and `melChunkContext` on), v3, and the Nemotron probe.
  - Analyze, then judge (with reuse).
  - Segment tuning: commit the `FluidSegmenter.Parameters.tuned` values and write `results/segmenting.md`.
  - Interim `results/parakeet.md`. If Nemotron clearly wins, stop and amend the spec (functional spec §8.3).

### Stage 3: Cohere (blocked)
- [ ] **Phase 5: Cohere adapter and run.** *Blocked until FluidAudio ships Cohere word timings (#1237 / PR #1240).*
  - Bump the FluidAudio pin, then a quick STTLab re-run of the Parakeet leader (functional spec §4.5).
  - Cohere API addendum to `fluid_engine.md`.
  - `CohereAdapter`, `CohereChunker`, `CohereLoopGuard`, capped windows, spaceless-script bridge rule.
  - Catalog entry, plus unit and AI tests.
  - STTLab run, analyze and judge.

### Stage 4: Lock
- [ ] **Phase 6: Results and model lock.**
  - Write `results/overview.md` with the pass/fail table (`sttlab_fluid.md` §8).
  - **User decision.** If nothing passes, record why and stop the project here.
  - Set `fluidCurrent` (a new id if the `melChunkContext` setting changed).
  - Delete the other family's adapter, catalog entries and tests (D9).
  - Measure the `{Size}`, `{N}`, `{LangCount}` values for the UI.
  - Decide the default (functional spec §7.5).

### Stage 5: Optional vocabulary boosting
- [ ] **Phase 7: Vocabulary boosting** (only if a Parakeet model is locked and the user wants it).
  - Review the `vocabularyApplied` result field (architecture §4).
  - CTC model in the component; `FluidVocabularyBooster` splice; `supportsCustomVocabulary = true`.
  - STTLab A/B gate; tests (`fluid_engine.md` §11).
  - If the gate fails, leave it disabled.

### Stage 6: UI integration
- [ ] **Phase 8: App logic for three engines.**
  - `SpeechEngineManager`, policies, `SpeechEngineDisplay`, `EngineDownloadState.preparing`.
  - `TranscriptionService` components and vocabulary.
  - Existing-user pin in `AppCore`.
  - Settings and Meeting Detail logic.
  - Tests (`app_integration.md` §2–3, §7–10).
- [ ] **Phase 9: UI.**
  - Sheet third row, order, alerts, "Language:" line.
  - `SpeechEngineLanguages` + `LanguageListFormatter` help tags.
  - Onboarding row, Re-transcribe submenu, licence notices.
  - Tests (`app_integration.md` §4–6, §8, §10; UI design §6 checklist).

### Stage 7: Docs and manual tests
- [ ] **Phase 10: Docs and manual-test pass.**
  - `tx_fluid_*` manual-test steps (architecture §8).
  - CLAUDE.md and `specs/research/` updates (new engine, STTLab Fluid runbook).
  - Human hardware pass, including the XPC first-load check; commit the results.
