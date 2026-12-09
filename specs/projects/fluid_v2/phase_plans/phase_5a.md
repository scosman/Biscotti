---
status: complete
---

# Phase 5a: Cohere Adapter Build

## Overview

Build the Cohere adapter and supporting code (Phase 5's build items), ahead of Phase 4, against FluidAudio pinned to `main` revision `4f2da07` (which includes PR #1240's host-side word timestamp aligner and the #1243 fp16 pow fix). The hardware runs (Parakeet-leader re-run after the pin bump, Cohere STTLab run/analyze/judge) are deferred to a Mac run step.

User decision: pin to `main` now instead of waiting for a release. If Cohere shows timing issues in testing, wait for #1237 (native `alignment_head` timestamps) before locking. Record this decision in `implementation_plan.md`.

## Steps

1. **Bump FluidAudio pin** in `Packages/Transcription/Package.swift`: change `exact: "0.18.6"` to `revision: "4f2da071b5c4d2fd948676163fb55a4a78e5de3c"` with `traits: []`. Verify build passes.

2. **Update `build_fluidaudiocli.sh`**: change from `FLUID_TAG="0.18.6"` / `--branch` clone to a revision-based clone at the same SHA, so the Nemotron probe uses the same FluidAudio.

3. **Add Cohere catalog entry** to `FluidModelCatalog` in `FluidModel.swift`: `cohereNanoV1` with the `FluidInference/cohere-transcribe-2.0-nano-coreml` repo, `cohere-transcribe-2.0-nano` folder, Cohere's 14 languages, `~600 MB` estimated download, and a placeholder revision SHA (recorded once a human verifies the HF repo).

4. **Implement `CohereAdapter`** (`CohereAdapter.swift`): actor conforming to `FluidFamilyAdapter`. Load via `CoherePipeline.loadModels` with model `.transcribe2Nano`, transcribe via `transcribeLong` with `.pauseAligned(maxSeconds: 20)`, verbatim mode, `language: nil`. Map `result.tokenTimings` to `[FluidToken]` (or `result.wordTimings` to `[FluidWord]` if the aligner gives words directly). Handle `cappedWindows` by logging.

5. **Implement `CohereChunker`** (`CohereChunker.swift`): pure, pause-aligned chunking of audio samples into at most 20 s non-overlapping chunks at quiet points. Uses frame-level RMS over 30 ms frames. This is used by the loop guard's re-decode logic (the main chunking is handled by FluidAudio's `transcribeLong`).

6. **Implement `CohereLoopGuard`** (`CohereLoopGuard.swift`): pure, detects runs of >= 8 words repeated >= 3 times in a word list. Reuses the `repeatedRun` detector from Phase 3 STTLab. The guard is applied post-transcription on the word list.

7. **Update `FluidModelStore`**: add Cohere presence check (check for encoder, decoder, vocab files) and download via `CoherePipeline.loadModels`'s automatic model download, or by manually calling the `Repo` download.

8. **Update `FluidSTT`**: wire the `CohereAdapter` case into the family switch. Handle the Cohere transcript assembly (the adapter returns `[FluidToken]`; word building, language labelling, and segmenting proceed as for Parakeet).

9. **Update `FluidResultBridge`**: the spaceless-script rule is already implemented (`zh`, `ja`, `th`). Confirm it works with Cohere's language detection.

10. **Write Cohere API addendum** to `components/fluid_engine.md` section 10, documenting the actual API shapes at the pinned revision.

11. **Update `implementation_plan.md`**: split Phase 5 into 5a (build, this phase) and a Mac run step.

## Tests

- `CohereChunkerTests`: chunk placement on synthetic energy curves; edge cases (all silence, all loud, exact boundary)
- `CohereLoopGuardTests`: exact 8-word run repeated 3 times detected; 7-word run not flagged; near-boundary; multiple loops
- `FluidModelCatalogTests` (extended): Cohere entry resolves to `.fluid`, id is unique, languages non-empty
- `FluidAIModelTests` (extended): Cohere model runs in the existing parameterized suite (skipped if not on disk)
- Existing Parakeet tests still pass against the new pin
