---
status: complete
---

# Phase 2: Fluid Transcription Pipeline

## Overview

Implement the Fluid transcription pipeline end to end: the ParakeetTDTAdapter that calls FluidAudio, FluidSTT orchestration (download, load, decode, unload), FluidWordBuilder (token-to-word assembly with punctuation-end rule), FluidSegmenter (pause/sentence/cap splitting), FluidResultBridge (WhisperKit type conversion), and the FluidAIModelTests. Also fix the deferred CLI components bug (phase 1 review).

## Steps

1. **Implement `FluidWordBuilder.words(from:)`** -- full algorithm per `fluid_engine.md` section 5: skip special tokens, boundary marker splitting, punctuation-only append, speech-end rule, confidence aggregation, monotonic time enforcement.

2. **Implement `FluidSegmenter.segments(_:_:)`** -- full algorithm per `fluid_engine.md` section 6: pause split, sentence-end split, max-cap split with best-boundary (last sentence end, else largest gap, else before current word). No empty segments; single long word is its own segment.

3. **Implement `FluidResultBridge.results(from:parameters:)`** -- per `fluid_engine.md` section 7: segment words via FluidSegmenter, build WhisperKit `TranscriptionResult` with leading-space `WordTiming`s, segment text joined with leading spaces, spaceless-script handling for zh/ja/th. One `TranscriptionResult` wrapping all segments.

4. **Create `ParakeetTDTAdapter.swift`** -- actor conforming to `FluidFamilyAdapter` protocol. `load` creates `AsrModels`, `AsrManager` with `ASRConfig(melChunkContext:)`, `transcribe` runs `manager.transcribe` and maps `tokenTimings` to `[FluidToken]`, `unload` calls `cleanup`. Protocol defined alongside.

5. **Implement `FluidSTT.transcribe(samples:model:status:)`** -- full orchestration: ensure downloaded, pick adapter by family, load (timed), transcribe (timed), unload (always, including on error/cancellation), word building, language labelling. Silence detection (empty tokens on non-silent audio). Update `warmUp` to pass `melChunkContext` through `ASRConfig`.

6. **Fix CLI components** (deferred from phase 1): change `TranscribeCLI.swift` so components are `[.speakerID]`, plus `.fluid` only when the method is `fluidCurrent`; other models download inside `FluidSTT`.

7. **Write unit tests**: `FluidWordBuilderTests`, `FluidSegmenterTests`, `FluidResultBridgeTests`.

8. **Write `FluidAIModelTests`** -- gated by `BISCOTTI_RUN_AI_TESTS`, each catalog model end to end on the 3-speaker fixture through `InProcessTranscriptionEngine`. Check: non-empty words with timings, speakers assigned, language label is "en".

9. **Manual test staleness**: verify `tx_*` steps are already `not-run` (they are from phase 1).

## Tests

- `FluidWordBuilderTests`: boundary marker variants (`▁`, space); multi-piece words; punctuation inside words (`don't`, `U.S.`, `3.5`); trailing punctuation not extending end (0.32s and 3.3s late cases); leading pure-punctuation token; missing confidences default 1.0; confidence clamping to [0.01, 1.0]; non-monotonic input correction; empty input returns empty.
- `FluidSegmenterTests`: pause split fires at gap >= threshold; sentence-end split after min duration; no split before min duration; max-cap with best boundary (last sentence end); max-cap with largest gap; max-cap just-before-word fallback; single word longer than cap; empty input.
- `FluidResultBridgeTests`: leading spaces on words; segment text joined with spaces; probability passthrough; segment start/end from first/last word; language passthrough; spaceless scripts (zh, ja, th) join without spaces; empty transcript produces empty results.
- `FluidAIModelTests` (gated): each catalog model end-to-end; non-empty words with timings; speakers assigned; language "en"; no hallucination past audio duration.
