# FluidAudio bug: Cohere word timestamps use a per-element copy (about 6× slowdown)

Found 2026-12-09 during the Phase 5 Mac runs. Status: **fixed upstream** (merged as PR #1248; pinned at `21da845be254c736aa7f02e68e0b5e129f8deb6f`).

## Summary

With word timestamps on (our setting), Cohere Transcribe 2.0 Nano runs at about **13× real time** on our Mac. With word timestamps off, it runs at about **81× real time**. That is in the range FluidAudio publishes for an M5 Pro (49–85×). About 85% of the time per window goes into `CoherePipeline.copyLeadingRows`. This function copies the alignment-head outputs into a `[Float]`. On this machine, it does not take the `memcpy` path. It takes the fallback loop, which reads each value through an `MLMultiArray` subscript (`array[[0, r, c] as [NSNumber]]`). The CTC logits have about (frames × vocabulary) values per window, so this costs about 1.3 s per 20 s window. FluidAudio's docs give about 20 ms on an M5 Pro.

**Decision for the comparison (user, 2026-12-09):** we assume that this bug can be fixed, and we use **80.6×** as Cohere Nano's speed in the model comparison. The measured 11–14× from the Phase 5 runs is recorded as "before the fix". The bug does not change the quality results: the timestamps are correct, and only the speed is affected.

## Environment

- FluidAudio `main` at revision `4f2da071b5c4d2fd948676163fb55a4a78e5de3c` (our pin).
- Model: Cohere Transcribe 2.0 Nano, `cohere-transcribe-2.0-nano/q8` (HF rev `98f452ae43451bd13c66d9a9ef697f439c5e8a61`), with `cohere_encoder_v3`, `cohere_decoder_cache_external_v4` and `cohere_alignment_head`.
- Mac: Apple M4 Pro, 48 GB, macOS 15.6.1 (24G90).
- `CoherePipeline.loadModels(... wordTimestamps: true)` with the default `alignmentComputeUnits: .cpuAndGPU` (`CoherePipeline.swift:528`). Encoder and decoder are on their defaults (`.cpuAndNeuralEngine`).

## Code location (FluidAudio, `Sources/FluidAudio/ASR/Cohere/CoherePipeline.swift`)

- `alignWords(...)` (line 1703) calls:
  - `copyLeadingRows(ctc, rows: numFrames, columns: alignment.vocabSize)` (line 1743)
  - `copyLeadingRows(boundary, rows: melFrames, columns: 2)` (line 1744)
- `copyLeadingRows(_:rows:columns:)` (line 1765) uses `memcpy` / `Float16Conversion` only when
  `strides.count == 3 && strides[2] == 1 && strides[1] == columns`. In all other cases it uses the per-element loop (line 1784):
  ```swift
  out[r * columns + c] = array[[0, r, c] as [NSNumber]].floatValue
  ```

## Evidence

### 1. Warm per-call timing, 150 s English meeting clip

Release `fluidaudiocli cohere-transcribe --model 2.0-nano --language en --chunking pause:20`. The time per call is `(T(--repeat 3) − T(--repeat 1)) / 2`, so model load and compile are not included.

| Setting | Time per call | RTFx |
|---|---|---|
| Default (word timestamps on) | 11.65 s | 12.9× |
| `--no-word-timestamps` | **1.86 s** | **80.6×** |
| `--compute-units cpu-only` (all models) | 10.57 s | 14.2× |
| `--decoder-compute-units all` | 11.07 s | 13.5× |
| `--decoder-compute-units cpu-gpu` | 10.88 s | 13.8× |
| `--encoder-compute-units cpu-only` | 12.96 s | 11.6× |
| `--concurrency 3` | 5.15 s | 29.1× |

The encoder and decoder placement has almost no effect. Turning off word timestamps removes about 84% of the time.

### 2. CPU stack sample (`sample`, 12 s, during warm calls)

Of the samples in `decodeWindows`:
- **about 2,940 (about 82%)** are in `alignWords` → `copyLeadingRows`.
- **about 260** are in `runEncoder`.
- **about 280** are in `decodeCacheExternal`.

The top-of-stack frames are `objc_msgSend`, `nanov2_malloc/free`, `CFNumberCreate`, `CFNumberGetValue`, `-[NSPlaceholderNumber initWithInteger:]`, and `-[MLMultiArray offsetForKeyedSubscript:]`. This is the signature of the per-element `NSNumber` subscript loop.

### 3. Run-level numbers (Phase 5, 16 meetings, 13.4 h)

Cohere Nano ran at 11–14× (m09: 706.7 s). Parakeet ran at about 200–290×. The word counts and the WER results are normal, so the slow path changes only the speed.

## Probable cause (not yet confirmed)

The alignment-head outputs (`ctc` and/or `boundary`) come back with a stride layout that does not match the fast-path check. The most probable layout is a padded row stride (`strides[1] > columns`), which is common for GPU-backed outputs. Another possible cause is Float16 storage with a non-matching layout. On the M5 Pro / macOS 26–27 machines where FluidAudio measured about 20 ms, the layout must match, so the fast path is used there.

**To confirm:** log `array.dataType`, `array.shape` and `array.strides` for both arrays inside `copyLeadingRows` on this Mac.

## Suggested fix

Replace the per-element fallback with a strided pointer copy. For the common case `strides[2] == 1` (padded rows), copy each row with `memcpy` (Float32) or `Float16Conversion.toFloat32` (Float16) from `dataPointer + r * strides[1]`. For a fully general layout, index the raw pointer with `r * strides[1] + c * strides[2]`. Do not use `MLMultiArray` subscripts. This keeps the output the same and makes the cost about 20 ms per window.

A possible workaround on our side, if an upstream fix is slow to come: pass a different `alignmentComputeUnits` (for example `.cpuOnly`) from `CohereAdapter` so that the outputs come back packed. This is **not tested**.

## Verification after the fix

1. On this Mac, repeat the 150 s clip test above. The default run must be close to the `--no-word-timestamps` time (about 1.9–2.0 s per call, about 75–80×).
2. The `wordTimings` output must be the same before and after the fix (same words, same start and end times).
3. Run `sttlab fluid run --method cohere-nano-v1` again on a few meetings, and check that the decode time drops by about 6×.

## Fix verified (2026-12-09)

Local branch `cohere-strided-copy` at `f037511` ("copy alignment-head outputs through their strides, not the NSNumber subscript"). This branch also includes upstream #1247 (autorelease pools for Core ML output reads), which our pin `4f2da07` does not have. Same Mac, same 150 s clip and settings as above. The two builds ran one after the other, twice each:

| Build | Time per call | RTFx |
|---|---|---|
| Pin `4f2da07`, word timestamps on | 11.52 / 11.69 s | 13.0× / 12.8× |
| Fix `f037511`, word timestamps on | 2.02 / 2.16 s | 74.3× / 69.6× |
| Fix `f037511`, `--no-word-timestamps` | 1.91 s | 78.7× |

The output with `--timestamps` (transcript plus every word's start and end time) is byte-identical between the two builds. The word timestamps now cost about 0.1–0.25 s per call, instead of about 9.7 s.

## Follow-ups

- ~~Report upstream (issue and/or PR to FluidInference/FluidAudio). This needs the user's OK first, because it is outward-facing.~~ Done — merged as PR #1248.
- ~~When the fix lands, bump the pin~~ Done — pinned at upstream `21da845`.
- Record the new Cohere speed in the Phase 6 results (`results/overview.md`).
- Re-pin to a tagged FluidInference/FluidAudio release (one that contains `21da845` or later) when one ships.
