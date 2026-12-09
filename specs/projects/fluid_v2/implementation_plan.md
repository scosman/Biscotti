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
- [ ] **Phase 5: Mac runs (Mac).**
  - Runs: Parakeet Ultra (default and `melChunkContext` on), Parakeet v3, the Nemotron probe, and Cohere Nano — all on the pinned `main` revision.
  - Analyze, then judge (with reuse).
  - Segment tuning: commit the `FluidSegmenter.Parameters.tuned` values and write `results/segmenting.md`.
  - Interim `results/parakeet.md` plus Cohere results. If Nemotron clearly wins, stop and amend the spec (functional spec §8.3).

### Stage 4: Lock
- [ ] **Phase 6: Results and model lock.**
  - Re-pin FluidAudio to upstream `FluidInference/FluidAudio` (a tagged release containing PR #1240 + the strided-copy alignment fix, or later). Currently on fork `scosman/FluidAudio` branch `fix/cohere-alignment-strided-copy` at `f037511` for the Cohere strided-copy perf fix (see `fluidaudio_cohere_alignment_slow_path.md`). If Cohere showed timing issues, wait for #1237 before locking.
  - Write `results/overview.md` with the pass/fail table (`sttlab_fluid.md` §8).
  - **User decision.** If nothing passes, record why and stop the project here.
  - Set `fluidCurrent` (a new id if the `melChunkContext` setting changed).
  - Delete the other family's adapter, catalog entries and tests (D9).
  - If Cohere is locked: build the deferred loop-guard split-and-re-decode and capped-window re-decode-as-two-halves (functional spec §4.4), informed by the loop patterns seen in the Phase 5 runs.
  - Measure the `{Size}`, `{N}`, `{LangCount}` values for the UI.
  - Decide the default (functional spec §7.5).

- [ ] **Phase 7: Decide upgrade-model UX** (discussion with the user).
  - If the locked model is much better than Whisper, existing users should be advised to upgrade in the UI (probably the sidebar).
  - Needs the Phase 5/6 results to decide.
  - Include checks such as whether the user has custom vocabulary (Whisper-only).
  - Output: a decision recorded in the spec (and in `ui_design.md` if it changes the UI), feeding the app-logic and UI phases.

### Stage 5: Optional vocabulary boosting
- [ ] **Phase 8: Vocabulary boosting** (only if a Parakeet model is locked and the user wants it).
  - Review the `vocabularyApplied` result field (architecture §4).
  - CTC model in the component; `FluidVocabularyBooster` splice; `supportsCustomVocabulary = true`.
  - STTLab A/B gate; tests (`fluid_engine.md` §11).
  - If the gate fails, leave it disabled.

### Stage 6: UI integration
- [ ] **Phase 9: App logic for three engines.**
  - `SpeechEngineManager`, policies, `SpeechEngineDisplay`, `EngineDownloadState.preparing`.
  - `TranscriptionService` components and vocabulary.
  - Existing-user pin in `AppCore`.
  - Settings and Meeting Detail logic.
  - Tests (`app_integration.md` §2–3, §7–10).
- [ ] **Phase 10: UI.**
  - Sheet third row, order, alerts, "Language:" line.
  - `SpeechEngineLanguages` + `LanguageListFormatter` help tags.
  - Onboarding row, Re-transcribe submenu, licence notices.
  - Tests (`app_integration.md` §4–6, §8, §10; UI design §6 checklist).

### Stage 7: Docs and manual tests
- [ ] **Phase 11: Docs and manual-test pass.**
  - `tx_fluid_*` manual-test steps (architecture §8).
  - CLAUDE.md and `specs/research/` updates (new engine, STTLab Fluid runbook).
  - Human hardware pass, including the XPC first-load check; commit the results.

- [ ] **Phase 12: Backlog.** Decide each open backlog item with the user, then close or dismiss them all.
