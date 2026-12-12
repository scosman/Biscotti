# Parakeet Variants in FluidAudio v0.18.6: Catalog

Researched 2026-12-08 against FluidAudio **v0.18.6** (tag commit `c95fd7a2`, 2026-12-08). I cloned the repo and read the source and `Documentation/` at that tag. This updates [the October catalog](../../../../../research/stt-engine-swap/fluidaudio/models-and-runtime.md) (v0.17.7). Accuracy evidence is in [accuracy-evidence.md](./accuracy-evidence.md). Seams are in [chunk-seams-status.md](./chunk-seams-status.md). Timings and punctuation are in [timings-and-output-quality.md](./timings-and-output-quality.md).

## 1. What changed in the model list since v0.17.7

The `AsrModelVersion` enum (`Sources/FluidAudio/ASR/Parakeet/SlidingWindow/TDT/AsrModels.swift`) gained three cases:

```swift
case phonon25   // "Phonon-2.5 multilingual: v3-family contract."
case bark3      // "Underdog Bark 3.0 (Conway Research): post-training of v3, English, verbatim."
case bark3Clean // "drops fillers, false starts and repeated words."
```

All three are `isV3Family`, so they share the v3 decode path, chunker and seam fixes. With the existing `.v2`, `.v3`, `.redux`, `.ultra`, `.phonon2`, `.tdtCtc110m` and `.tdtJa`, the enum now has 10 cases. Other changes:

- **`Orukeet`** (`Documentation/Orukeet.md`) is a new *documented* v3 adaptation (CC BY-SA 4.0). It has no enum case: you download and compile it by hand, then load it with `AsrModels.loadLocal(from:version: .v3)`. The doc says: "This integration does not establish an accuracy or speed advantage on your audio."
- **Nemotron Unified ASR 0.6B** (25 European languages) now runs on the Unified managers (`UnifiedConfig(family: .nemotronMultilingual(...))`, #1071). It is not a Parakeet model, so it is out of scope here (landscape subtopic).
- **Unified EN** gained `transcribeDetailed(_:) -> ASRResult`, which reports a mean confidence and vocabulary-rescoring details. v0.17.7 had only `transcribe` and `transcribeWithTimings`. Its timing code did not change (still emission-only; see the timings doc).
- **v3 encoder precision:** `ParakeetEncoderPrecision.int8V2` (`Encoder_v2.mlmodelc`, 568 MB) is an opt-in re-quantization. The source comment says it "Avoids token corruption the original 6-bit-LUT palettized `Encoder.mlmodelc` exhibits under specific right-context (issue #760). `.int8` remains the default".

Commit dates (from `git log v0.17.7..v0.18.6`): Bark 3.0 `6dac59a7` (#1054, in v0.18.0, 2026-10-28). Phonon-2.5 GPU `2d0ef4bc` (#1075, in v0.18.1). Phonon-2.5 on the ANE by default `12be90c4` (#1216, in v0.18.6).

## 2. Per-variant catalog

Sizes, OS floors and FluidAudio speed are from the v0.18.6 docs ([Models.md](https://github.com/FluidInference/FluidAudio/blob/v0.18.6/Documentation/Models.md), [Benchmarks.md](https://github.com/FluidInference/FluidAudio/blob/v0.18.6/Documentation/Benchmarks.md), and the per-model pages linked in each row). Licenses are from HF API metadata I fetched on 2026-12-08.

| Variant (`AsrModelVersion`) | Base / maker | Langs | License (weights) | Model dir | Min OS | 1-h Earnings-22 on M5 Pro (FluidAudio) | First-load ANE compile (Mac) |
|---|---|---|---|---|---|---|---|
| `.v2` | NVIDIA parakeet-tdt-0.6b-v2 | en | CC-BY-4.0 | not stated in docs | macOS 14 | not published | not published |
| `.v3` (library default) | NVIDIA parakeet-tdt-0.6b-v3 | 25 EU | CC-BY-4.0 | ~480 MB (6-bit LUT encoder 445 MB); `int8V2` encoder 568 MB opt-in | macOS 14 | 10.7 s, **335×**, **16.5 % WER** | not published (iPhone only) |
| `.ultra` | moondream post-train of v3 | 25 EU | CC-BY-4.0 | ~630 MB (int8 encoder 595 MB) | macOS 14 | 7.9 s, **457×**, **13.5 % WER** | not published |
| `.redux` | moondream ternary re-train of v3 | 25 EU | CC-BY-4.0 | ~220 MB | macOS 15 | not published | **~7 min** on an M-series Mac ("320–1585 s") |
| `.phonon2` | Fermion Research QAT of v3 | en | CC-BY-4.0 | ~360 MB | macOS 15 | 5.55 s, **649×**, **16.7 %** (ladder + pause-cut); 7.5 s, 480×, 17.2 % (single-shape) | **~55 s per function × 3 ≈ 3 min** (M5 Pro) |
| `.phonon25` | Fermion Research, multilingual v3-family | 25 EU | CC-BY-4.0 | ~358 MB | macOS 15 | not published | **~1 min** (M3 Max) |
| `.bark3` / `.bark3Clean` | Conway Research (Underdog) post-train of v3 via Ultra | en | **Upstream now CC BY-NC 4.0** (FluidInference conversion still says CC-BY-4.0) | 399 / 410 MB encoder | macOS 15 | 6.5 s (558×) / 7.0 s (514×), **no WER published** | "up to a minute" (FluidInference card) |
| Unified EN 0.6B (`UnifiedAsrManager`) | NVIDIA parakeet-unified-en-0.6b (RNNT) | en | **NVIDIA Open Model License** (upstream); FluidInference repo still labels CC-BY-4.0 | int8 encoder ~565 MB + decoder/joint | macOS 14 | not published (test-clean 123× only) | not published |
| Orukeet (no enum case) | v3 adaptation | (v3 vocab) | **CC BY-SA 4.0** | manual | macOS 14 | not published | manual compile step |

Notes on the table:

- **v2 model-dir size:** the v0.18.6 docs give none. I did not fetch it.
- **Phonon-2 compile:** [Phonon2.md](https://github.com/FluidInference/FluidAudio/blob/v0.18.6/Documentation/ASR/Phonon2.md) says: "Core ML compiles each function for the Neural Engine on first load (about 55 s each on an M5 Pro, cached afterwards), so the first launch takes roughly three minutes instead of one." The "instead of one" implies a single-shape v3-family encoder takes about a minute. That is an inference about v3/Ultra, not a measurement of them.
- **Redux compile:** from [ParakeetRedux.md](https://github.com/FluidInference/FluidAudio/blob/v0.18.6/Documentation/ASR/ParakeetRedux.md): "The first ANE load compiles the 2-bit weights for several minutes (~7 min on an M-series Mac)".
- **Phonon-2.5 compile:** from [Phonon25.md](https://github.com/FluidInference/FluidAudio/blob/v0.18.6/Documentation/ASR/Phonon25.md): "about a minute on an M3 Max; later loads take well under a second."
- **Proxy for Ultra compile and memory.** MimicScribe ships a fine-tune of Ultra (Ultra encoder with its top 4 layers in FP16, the rest int8). They report a "First-launch Neural Engine compile ~27 s (26.7 s)" on an M1 Max. Their whole app pipeline (ASR + diarization + echo cancellation) uses about 600 MB of active memory ([MimicScribe live-transcription results](https://github.com/MimicScribe/benchmarks/blob/main/live-transcription/results/RESULTS.md), 2026-11-25/26). This is a derivative model, not stock Ultra, so read it as an order of magnitude only.
- **Speed in context:** at 457× (Ultra), a 1-hour meeting is about 8 s of STT on an M5 Pro. Every v3-family variant is fast enough that speed should not decide the pick.
- **Ultra on the GPU is slower** on the 1-hour file (11.1 s / 326× vs 7.9 s / 457× on the ANE, [Phonon2.md](https://github.com/FluidInference/FluidAudio/blob/v0.18.6/Documentation/ASR/Phonon2.md) compute-unit table). Keep the ANE default.

### Memory

FluidAudio still publishes no peak-RAM figure for v3 or Ultra ASR. What the v0.18.6 docs do say ([LongTranscription.md](https://github.com/FluidInference/FluidAudio/blob/v0.18.6/Documentation/ASR/LongTranscription.md) "Streaming Threshold for Large Files"):

- With the disk-backed path, "the streaming path is the difference between a few hundred MiB of peak resident memory and a few hundred KiB" of audio buffer.
- On "the 24-hour Earnings-22 file with Phonon-2": "peak RSS 5.8 GB → 3.0 GB (the mapped wav itself)".
- "for the most memory-constrained environments setting `parallelChunkConcurrency = 1` and leaving streaming enabled is the lowest high-water-mark configuration."

Inference: model weights are about the download size (Ultra ~630 MB) plus 4 worker clones' short-lived buffers. Measure it in the STTLab run.

## 3. Variant-by-variant verdicts (for Biscotti: English-first meetings, word timings, PnC, free redistribution)

### Parakeet Ultra (`.ultra`): **recommended**

- **Best evidence of any variant on long-form and meeting audio:**
  - FluidAudio 1-hour file: 13.5 % vs v3 16.5 %.
  - Independent 18.8-hour AMI + Earnings-21 corpus (MimicScribe): fewer deletions than v3 on 22 of 27 files.
  - Independent "second voice in the room" test (TypeWhisper, through FluidAudio): **11.7 % vs v3's 45.2 %**.
  - Details in [accuracy-evidence.md](./accuracy-evidence.md).
- **Same contract as v3:** "Every v3 decode path applies unchanged (`isV3Family`); only the weights differ" ([ParakeetUltra.md](https://github.com/FluidInference/FluidAudio/blob/v0.18.6/Documentation/ASR/ParakeetUltra.md)). So every v3-family seam fix applies to it, including empty-window recovery (gated on `isV3Family` in `AsrManager+Pipeline.swift`).
- FluidAudio docs: "**Recommended** for new integrations".
- **License:** CC-BY-4.0 (HF metadata for `moondream/parakeet-ultra` and `FluidInference/parakeet-ultra-coreml`).
- **Cost:**
  - ~150 MB more download than v3.
  - Slightly lower sentence-end recall than v3 on meetings (MimicScribe).
  - Writes fewer filled pauses and expands "gonna" to "going to". A verbatim reference charges both.
- **Weights not touched since September:** HF commits to `FluidInference/parakeet-ultra-coreml` stop at `95eaa59a` (2026-09-24), a README refresh. The weights date from `5656a478` (2026-09-24).

### Parakeet TDT v3 (`.v3`): **runner-up / control**

- It is the library default, and most seam fixes were demonstrated on it first.
- Independently it is slightly worse than Ultra on meetings and much worse with a background talker.
- Its default 6-bit LUT encoder has a known token-corruption issue (#760). The fix is the opt-in `.int8V2` encoder, which MimicScribe measured at 0.38 points better on its corpus (all deletions).
- If v3 goes into the live test, use `encoderPrecision: .int8V2`.

### Parakeet TDT v2 (`.v2`): **exclude**

- Upstream short-form AMI is slightly better than v3's (9.09 vs 9.42 on the leaderboard).
- But in FluidAudio, v2 misses every v3-family-only long-form fix:
  - It keeps the zero-padded final window, because "v3 and tdtJa models get the end-aligned window; v2/tdtCtc110m keep the zero-padded layout".
  - It has no pending-token flush: "`TdtDecoderV2` has none".
  - It has no empty-window recovery and no leading-span repair.
- On independent long-form meeting audio, v2 through FluidAudio is **3.1 points worse than v3**, entirely from deletions (MimicScribe).

### Phonon-2 (`.phonon2`): **exclude for this test**

- English only.
- Fastest on the ANE (649× with its encoder ladder and pause-cut windows).
- Worst WER of the three on the 1-hour file (16.7–17.2 % vs Ultra 13.5 %). Its card's AMI (9.32) is about equal to v3's.
- About a 3-minute first-launch compile.
- The Open ASR Leaderboard removed FermionResearch/Phonon-2 on 20-11-2026 (leaderboard `init.py`, version "20-11-2026"). The changelog gives no reason.

### Phonon-2.5 (`.phonon25`): **exclude**

- English WER is about v3's (test-clean 2.08 vs 2.05 %).
- No long-form numbers.
- Weights hosted on a personal HF account (`ferdinandl007/phonon-2.5-ane-coreml`). This is the only variant FluidAudio pins to a revision (`a3de9984…`, `ModelNames.swift`).
- Its draw is size and multilingual coverage, not English meeting quality.

### Parakeet Redux (`.redux`): **exclude**

- FluidAudio's own verdict: "do not choose it for English accuracy or speed".
- Test-other 5.12 % vs v3 4.12 %.
- About a 7-minute first ANE compile.

### Underdog Bark 3.0 / 3.0 Clean (`.bark3`, `.bark3Clean`): **exclude**

Three independent reasons:

1. **License changed to non-commercial.** The upstream repo (now `LoyalAI/Underdog-Bark-3.0`, formerly `ConwayResearch/...`) has a commit titled "Switch the license to CC BY-NC 4.0" dated 2026-11-05 (`e7a641c0`). The card says: "Licence CC BY-NC 4.0 (see `LICENSE`; commercial use: license@conway.tech)". Bark 3.0 Clean has the same change.
   - FluidInference's Core ML repo (`FluidInference/bark-3.0-coreml`, created 2026-10-21, *before* the switch) still says `license: cc-by-4.0`, and FluidAudio's `Bark3.md` credits it as CC-BY-4.0.
   - Whether the earlier CC-BY grant still covers the October snapshot is a legal question for the user. Practically, the authors now say non-commercial.
2. **Punctuation and casing fail Biscotti's requirement.** TypeWhisper measured this through FluidAudio and the upstream runtimes ([PR #7](https://github.com/TypeWhisper/typewhisper-benchmark/pull/7)):
   - "one clip in seven has no capitals and no punctuation" on real Common Voice speakers.
   - Digits are glued to words ("On August15,1940 ,").
   - Numbers are written as words.
   - Formatted WER is 6.6 points worse than Ultra.
3. **Its AMI win partly reflects style.** The Bark card claims AMI 7.82 vs v3 9.42, and TypeWhisper's 400-clip sample agrees (5.8 vs 7.3–7.7). But "about half of Bark Pro's lead on AMI comes from copying AMI's transcription style ("x. m. l." instead of "XML")" ([TypeWhisper PR #6](https://github.com/TypeWhisper/typewhisper-benchmark/pull/6)).

### Parakeet Unified EN 0.6B (`UnifiedAsrManager`): **exclude**

Four blockers for Biscotti:

1. **Word timings are emission-only.** Each token's end is its start plus one 80 ms frame, back-filled only when the next token shares a frame. See [timings-and-output-quality.md](./timings-and-output-quality.md).
2. **Punctuation is sparse on meetings.** Independently: 9.5 sentence-ending marks per 1,000 words on AMI, against 99.0 for v3 through FluidAudio. "its punctuation is too sparse to split speakers on" (MimicScribe).
3. **License** is the NVIDIA Open Model License upstream (`license: other`, card last modified 2026-06-09). FluidInference's Core ML repo still says `cc-by-4.0`, which is very likely a mislabel.
4. **Weaker long-form API:** `[Float]`/`AVAudioPCMBuffer` input only, no progress stream, windows decoded sequentially. Unchanged since v0.17.7.

On accuracy, MimicScribe's offline control on 2 files was within 0.6 points of Unified streaming, which pooled 19.15 % vs v3 batch 16.37 %.

Its one advantage: CTC vocabulary boosting on the batch path (`configureVocabularyBoosting`). The library subtopic covers that.

### Orukeet: **exclude**

- CC BY-SA 4.0 (share-alike).
- Manual download and compile, labelled a "preview" that "is qualified on a limited Apple Silicon sample".
- No accuracy claim.

## Sources

- FluidAudio v0.18.6 source: `AsrModels.swift`, `ModelNames.swift`, `AsrManager+Pipeline.swift`, `AsrTypes.swift`, `Unified/UnifiedAsrManager.swift`; docs `Models.md`, `Benchmarks.md`, `Orukeet.md`, `ASR/{ParakeetUltra,ParakeetRedux,Phonon2,Phonon25,Bark3,LongTranscription}.md`. Cloned 2026-12-08 at tag `v0.18.6` (`c95fd7a2`). Git history `v0.17.7..v0.18.6` (171 commits).
- HF API metadata, fetched 2026-12-08: [moondream/parakeet-ultra](https://huggingface.co/moondream/parakeet-ultra) (cc-by-4.0); [FermionResearch/Phonon-2](https://huggingface.co/FermionResearch/Phonon-2) (cc-by-4.0); [FermionResearch/Phonon-2.5](https://huggingface.co/FermionResearch/Phonon-2.5) (cc-by-4.0); [LoyalAI/Underdog-Bark-3.0](https://huggingface.co/LoyalAI/Underdog-Bark-3.0) and its [commit list](https://huggingface.co/api/models/LoyalAI/Underdog-Bark-3.0/commits/main) (cc-by-nc-4.0 since 2026-11-05); [FluidInference/bark-3.0-coreml](https://huggingface.co/FluidInference/bark-3.0-coreml) (cc-by-4.0, 2026-10-21); [nvidia/parakeet-unified-en-0.6b](https://huggingface.co/nvidia/parakeet-unified-en-0.6b) (license: other); [FluidInference/parakeet-unified-en-0.6b-coreml](https://huggingface.co/FluidInference/parakeet-unified-en-0.6b-coreml) (cc-by-4.0); [FluidInference/parakeet-ultra-coreml commits](https://huggingface.co/api/models/FluidInference/parakeet-ultra-coreml/commits/main); [FluidInference/parakeet-tdt-0.6b-v3-coreml commits](https://huggingface.co/api/models/FluidInference/parakeet-tdt-0.6b-v3-coreml/commits/main) (`Encoder_v2` added 2026-08-19).
- [Open ASR Leaderboard space `init.py`](https://huggingface.co/spaces/hf-audio/open_asr_leaderboard): version changelog (Phonon-2 removed 20-11-2026; moondream/parakeet-ultra added 26-11-2026).
- [TypeWhisper benchmark PR #6](https://github.com/TypeWhisper/typewhisper-benchmark/pull/6) and [PR #7](https://github.com/TypeWhisper/typewhisper-benchmark/pull/7) (2026-10-21, FluidAudio 0.17.5).
- [MimicScribe ASR bake-off](https://github.com/MimicScribe/benchmarks/blob/main/asr-bakeoff/RESULTS.md) (2026-09 to 11) and [live-transcription results](https://github.com/MimicScribe/benchmarks/blob/main/live-transcription/results/RESULTS.md) (2026-11-30).
