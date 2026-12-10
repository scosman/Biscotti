---
status: draft
---

# Phase 11: Docs and Manual-Test Steps

## Overview

Adds the `tx_fluid_*` manual-test steps to the Transcription script (covering both Cohere Nano and Parakeet Ultra: download, XPC first-load check, transcription on hardware, delete), marks all `tx_*` steps `not-run` in the results JSON, and updates repo-level documentation (CLAUDE.md, `specs/research/README.md`, STTLab NOTES Fluid runbook).

The human hardware pass and the Phase 11 implementation_plan checkbox are **not** part of this agent run.

## Steps

### 1. Manual-test steps (ManualTestKit)

1. Add new steps to `Packages/BiscottiKit/Sources/ManualTestKit/Scripts/TranscriptionScript.swift`:
   - `tx_fluid_cohere_download` — `.action`: download Cohere Nano model via XPC (`ensureModelsDownloaded(.required(for: .cohere))`).
   - `tx_fluid_cohere_first_load` — `.humanQuestion`: after download, did the XPC service compile the model (warm-up status "Preparing speech-to-text model") without error? (architecture A6, §8 `tx_fluid_first_load`)
   - `tx_fluid_cohere_transcribe` — `.action`: transcribe the 3-speaker fixture with `.cohere()` config via XPC.
   - `tx_fluid_cohere_output_ok` — `.humanQuestion`: is the Cohere transcript readable with plausible speaker turns?
   - `tx_fluid_parakeet_download` — `.action`: download Parakeet Ultra model.
   - `tx_fluid_parakeet_first_load` — `.humanQuestion`: same warm-up / first-load check for Parakeet.
   - `tx_fluid_parakeet_transcribe` — `.action`: transcribe the 3-speaker fixture with `.parakeet()` config via XPC.
   - `tx_fluid_parakeet_output_ok` — `.humanQuestion`: is the Parakeet transcript readable?
   - `tx_fluid_cohere_delete` — `.action`: delete Cohere model files via XPC.
   - `tx_fluid_parakeet_delete` — `.action`: delete Parakeet model files via XPC.

2. Wire the new action steps in `ManualTestApp/Sources/WiredScripts.swift` with real `Transcriber` calls (same pattern as the existing Whisper and Apple steps).

3. Add all new recordable step IDs to `ManualTestApp/Results/manual_test_results.json` as `"status": "not-run"`. Mark all existing `tx_*` steps `not-run` as well (staleness rule — Packages/Transcription changed in every earlier phase).

### 2. CLAUDE.md updates

1. Update the "Current stage" paragraph to mention Stage A foundations + fluid_v2 Fluid engines.
2. Add a `specs/projects/fluid_v2/` entry to the spec-project list with a summary paragraph.
3. Update the "SpeakerKit uses the public argmax-oss-swift release" bullet if needed.
4. Add a FluidAudio note to Conventions (the pinned upstream revision with the re-pin TODO).

### 3. Research docs updates

1. Update `specs/research/README.md` recommendations table to mention the two Fluid engines alongside Whisper.
2. Update `experiments/STTLab/NOTES.md` Fluid section with the final locked method IDs (`parakeet-ultra-v2`, `cohere-nano-v1`) and the vocabulary boosting outcome.

## Tests

- No new automated tests (this phase is docs + manual-test-step definitions).
- Build verification via `hooks-mcp` (lint, build, build-app) to confirm the new steps compile.
- `make manual-tests-check` expected to fail (steps are `not-run`) — file format validity confirmed by a clean JSON parse.
