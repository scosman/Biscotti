---
status: complete
---

# Phase 6: Results and Two-Model Lock

## Overview

Locks both Cohere Nano and Parakeet Ultra, replaces the single `.fluid` engine with two engines (`.cohere` and `.parakeet`), deletes Parakeet v3 and Nemotron leftovers, builds the deferred Cohere loop-guard split-and-re-decode, measures placeholder values, writes `results/overview.md`, and makes the app layer compile with the new engine cases (minimal, no Phase 9 features).

## Steps

1. **`SpeechEngine`**: replace `case fluid` with `case cohere, parakeet`. Add `public var isFluid: Bool`.
2. **`ModelComponent`**: replace `case fluid` with `case cohere, parakeet`.
3. **`Set<ModelComponent>.required(for:)`**: add `.cohere` and `.parakeet` branches.
4. **`TranscriptionMethod`**: delete `.parakeetUltraV1`, `.parakeetV3V1`, `.fluidCurrent`. Add `.parakeetUltraV2`. Keep `.cohereNanoV1`. Update `.engine` to return `.cohere` or `.parakeet` per family.
5. **`TranscriptionConfig`**: replace `.fluid()` with `.cohere()` and `.parakeet()`.
6. **`FluidModelCatalog`**: remove v3 entry and `parakeetUltraV1` entry. Add `parakeetUltraV2` entry (melChunkContext: true). Remove `.current`. Add `.parakeetUltra` and `.cohereNano` convenience accessors. Update `estimatedDownloadBytes` from HF API measurements.
7. **`MethodResolver`**: split `resolveFluid` into `resolveCohere` and `resolveParakeet` (or use `isFluid` to consolidate). Update engine returns.
8. **`InProcessTranscriptionEngine`**: update all `.fluid` to `.cohere`/`.parakeet` branches in `ensureModelsDownloaded`, `processAudio`, `deleteModels`, `componentPresent`, `checkDiskSpace`, and `downloadFluidIfNeeded` (split into two helpers).
9. **`XPCEngineAdapter`**: update `.fluid` case in `deleteModels`.
10. **CLI**: replace `--engine fluid` with engine names `cohere`/`parakeet`. Update help text and config builders.
11. **Cohere loop-guard split-and-re-decode**: extend `FluidSTT.transcribe` to split and re-decode when a loop is detected, and to re-decode capped windows as two halves. Unit-test with synthetic sequences.
12. **App layer (BiscottiKit)**: update exhaustive switches in `SpeechEngineManager`, `MeetingDetailViewModel`, `ModelRowState` to handle `.cohere`/`.parakeet` with stub returns. No Phase 9 features.
13. **STTLab**: update `ChallengerSource.fluidDisplayName` for new method ids. Keep `nemotron-probe` display name. Adapt tests.
14. **Delete Parakeet v3 and Nemotron leftovers**: remove from catalog, tests, and any v3-specific code.
15. **Write `results/overview.md`** with the pass/fail table (sttlab_fluid.md §8), measured placeholders.
16. **Update all tests** for the new engine cases, deleted methods, and loop-guard enhancements.

## Tests

- `FluidModelCatalogTests`: both locked models in catalog, engine derivation returns `.cohere`/`.parakeet`, no v3 or v1 entries
- `SpeechEngineTests`: `.cohere`/`.parakeet` engine cases, `required(for:)`, config factories, Codable round-trips
- `MethodResolutionTests`: `.parakeetUltraV2` and `.cohereNanoV1` resolve correctly
- `CLITests`: `--engine cohere` and `--engine parakeet` parsing
- `CohereLoopGuardTests`: split-and-re-decode on synthetic loops, capped-window re-decode choice
- `FluidAIModelTests`: iterates `FluidModelCatalog.all` (now two entries)
- STTLab tests: display names for new ids, legacy id display names still work
