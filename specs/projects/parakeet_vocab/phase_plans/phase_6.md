---
status: complete
---

# Phase 6: Backlog

## Overview

Close out all backlog items. B1 (Cohere transcript mode comparison) requires code: add a `--transcript-mode` override to `sttlab fluid run`, plumb it into `CohereAdapter`, run Cohere clean vs verbatim on 3 meetings, analyse the differences with LLM sub-agents, and write a counts-only results note. B2–B5 are dismissed with recorded reasons.

## Steps

### B1 — Code

1. `FluidModel.swift`: add `cohereTranscriptMode: String?` property (nil = verbatim default). Add SPI `with(cohereTranscriptMode:)` method. Update `with(melChunkContext:)` to pass through the new field. Update both catalog entries (nil).
2. `CohereAdapter.swift`: store the transcript mode from the model during `load()`. Use the stored value in `transcribe()` instead of hardcoded `.verbatim`. Map `"clean"` to `CohereAsrConfig.TranscriptMode.clean`.
3. `FluidSTT.swift`: no parameter change — the adapter reads the mode from the model. Verify retry helpers propagate correctly (they create fresh adapters with the same model).
4. `FluidCommand.swift`: add `--transcript-mode verbatim|clean` option to `FluidRunCommand`, pass to `FluidRunner.run()`.
5. `FluidRunner.swift`: accept `cohereTranscriptMode` parameter. Apply via `model.with(cohereTranscriptMode:)`. Include in run tag (suffix `+clean` or `+verbatim` when overridden). Include in settings dict.

### B1 — Tests

- `FluidModelTests`: `with(cohereTranscriptMode:)` preserves other fields and sets the new one; `with(melChunkContext:)` preserves cohereTranscriptMode.
- `FluidRunnerTests` (or inline): `runTag` includes transcript mode suffix.

### B1 — Runs and analysis

6. Run Cohere clean on 3 meetings (m01, m03, m09: 2-speaker short, 3-speaker technical, 10-speaker long). Reuse the existing `cohere-nano-v1` verbatim run as baseline.
7. For each meeting, extract both transcripts and send them to Sonnet sub-agents with the analysis prompt (what clean removes/changes vs verbatim).
8. Write a counts-only results note at `specs/projects/parakeet_vocab/cohere_transcript_mode.md`.
9. Record the outcome in `backlog.md` B1 Status line.

### Dismissed items

10. Tick B2–B5 as dismissed in `backlog.md` with the decided reasons.
11. Verify every item is closed or dismissed.
12. Tick Phase 6 checkbox in `implementation_plan.md`.
