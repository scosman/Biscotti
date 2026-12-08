# Word Timestamps: Upstream Heads, FluidAudio #1237, Accuracy

Researched 2026-12-08, against FluidAudio tag `v0.18.6` (commit `c95fd7a`, which is #1239). Word timings are the hard gate for Biscotti: SpeakerKit aligns words to speakers and needs word start/end times in absolute seconds.

## 1. What FluidAudio v0.18.6 returns today: no timings at all

`CoherePipeline.TranscriptionResult` in v0.18.6 (`Sources/FluidAudio/ASR/Cohere/CoherePipeline.swift:672`) has only these fields:

```swift
public struct TranscriptionResult: Sendable {
    public let text: String
    public let tokenIds: [Int]
    public let encoderSeconds: Double
    public let decoderSeconds: Double
    public let totalSeconds: Double
    public let cappedWindows: Int
}
```

It has no token or word times, no per-window offsets and no language. The docs say so directly: "Word timestamps (the 2.0 alignment heads) are not exported yet" (`Documentation/ASR/Cohere.md`). PR #1234 also lists it in its checklist: "Word timestamps (2.0 alignment heads) — not exported yet" ([PR #1234](https://github.com/FluidInference/FluidAudio/pull/1234)).

The published Core ML contract cannot support timings without a re-export. The FluidInference encoder exposes only the final `hidden_states` `[1, 438, 1024]` (fp16), and it ships no alignment-head model ([Nano Core ML card](https://huggingface.co/FluidInference/cohere-transcribe-2.0-nano-coreml), [2.0 Core ML card](https://huggingface.co/FluidInference/cohere-transcribe-2.0-coreml)). Both repos hold only `cohere_encoder`, `cohere_decoder_cache_external_v3` and `vocab.json`. There is no `ctc_vocab.json` and no alignment tokenizer (HF API file listings fetched 2026-12-08).

**So with FluidAudio as shipped, neither Cohere 2.0 model meets Biscotti's hard requirement.** Spreading words evenly over a window is not a substitute for SpeakerKit alignment (see §4).

## 2. What upstream produces (Cohere card + `transformers` source)

From the model cards ([2.0](https://huggingface.co/CohereLabs/cohere-transcribe-2.0), [Nano](https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano)):

> "The model times the words at a 10 ms resolution, from the same encoder pass it transcribes with. Pass `return_alignment_logits=True` to `generate`, then align the transcripts with `align_word_timestamps`"

> "With `return_word_timestamp_logits=True` instead, you get timestamps at an 80 ms resolution, as the vLLM integration serves them. Chinese and Japanese are timed token by token, and the other languages word by word. Word timestamps need greedy or sampled decoding with one sequence per input."

> "Word timing has been evaluated on English, French, and Dutch only."

How it works, from `transformers` `main` (`models/cohere_asr_v2/modeling_cohere_asr_v2.py` and `processing_cohere_asr_v2.py`, fetched 2026-12-08):

- **Two heads read intermediate encoder blocks, before the final norm.** The CTC "word timestamp" head (a `Conv1d`, kernel 1) reads block `word_timestamp_layer` (default 8). The "word boundary" head reads block `word_boundary_layer`: 24 by default, 18 for Nano per issue #1237. It also takes the **log-mel features** through `mel_projection` (`Conv1d`, kernel 5) plus per-subframe embeddings, so it works at 10 ms spectrogram frames. Its output is start/end logits per frame.
- **The heads are kept in fp32:** `_keep_in_fp32_modules_strict = ["alignment_head"]`.
- **The alignment is a host-side algorithm, not a model output.** `align_word_timestamps` (marked `@requires(backends=("torchaudio",))`) runs CTC forced alignment of the decoded words onto the 80 ms CTC frames. It then moves each word's start and end to the boundary head's best frame within `word_boundary_window_frames` = 48 frames (480 ms), with `word_boundary_penalty` 0.05 per frame and `word_boundary_min_duration_frames` 6 (values from the Nano `processor_config.json`). A Swift port needs a CTC Viterbi aligner, the boundary-placement dynamic program and the alignment tokenizer (NFKC plus case folding, then the 14,965-token CTC vocab).
- **Words that can't be aligned are reported, not invented:** they go to `unaligned_words` with an `alignment_error`.
- **Long audio:** the per-chunk word times are shifted by each chunk's start (`_audio_outputs`). With upstream's non-overlapping chunks, this is a simple offset (see `long-form-and-modes.md`).

## 3. Issue #1237: status, people, proposed contract, timeline

[Issue #1237](https://github.com/FluidInference/FluidAudio/issues/1237), "feat(asr/cohere): support Cohere Transcribe 2.0 native word-level timestamps (alignment_head) and cross-KV precompute". It is **open**. LachyGroom (contributor) opened it on 2026-12-07/08. It has no assignee, labels, milestone or linked PR. The only "Development" link is the maintainer commit below.

| Who | What they said / did |
|---|---|
| **LachyGroom** (opener) | Describes the heads (layers 8 and 24/18, 14,965-token `ctc_vocab.json`). Says a timing export needs "either exporting those two intermediate tensors from `cohere_encoder.mlmodelc` (plus a small separate `alignment_head` model) or fusing them into the encoder". Warns that "the 2B CTC logits can exceed FP16 range (~77k reported elsewhere), so keeping the timing head in FP32 is worth verifying". Points to the third-party `FluidVoice-Labs/cohere-transcribe-2.0*-coreml-8bit` 4-model split (`CohereEncoder`, `CohereCrossKV`, `CohereDecoderStep`, `CohereTimingHeads`). Offers to contribute "Swift host alignment / Viterbi support". |
| **kmedved** | Benchmarks on an M5 Max (detail in §4). Also reports the 256-slot cap and the IOSurface/cancellation problem. |
| **Alex-Wengg** (maintainer) | **Did not comment.** Pushed commit `c95fd7a` (#1239), "drain IOSurface outputs per decode step and honour cancellation (#1237)". It fixes kmedved's pipeline notes, documents the 256-slot cap and recommends `.pauseAligned(maxSeconds: 20)`. **It does not touch timestamps.** This commit is the v0.18.6 tag. |
| **kiranjd** (contributor) | Asks for `tokenTimings: [TokenTiming]?` on `CoherePipeline.TranscriptionResult` "word-level, on the same clock as `audioSamples`, with `transcribeLong` window offsets applied". Also asks for a word-timing overload on `VocabularyBoostingSession.rescore`. Reports that feeding Cohere 2.0 word timings into `VocabularyBoostingSession` "rescued 7/7 phonetic brand / proper-noun misses" with 0 false positives (M3 Pro). Also: "Enabling Cohere 2.0's `alignment_head` in `transcribe.cpp` (Metal) adds only `+4.2%` on 2B Q8_0 … and `+6.2%` on Nano Q8_0". |
| **mameli** (Takku, a macOS meeting app) | "word-level timestamps are the one remaining blocker before we can ship Cohere 2.0 Nano alongside Parakeet." Offers to write the Swift side ("CTC Viterbi forced alignment + 10 ms boundary refinement + window-offset `tokenTimings` on `TranscriptionResult`, plus parity tests against `transformers`"). Asks @Alex-Wengg which contract he prefers: "exposing encoder layer 8 and layer 18/24 as extra outputs on `cohere_encoder.mlmodelc` + a separate FP32 `cohere_alignment_head.mlmodelc`, or fusing the head into the encoder". **Unanswered at fetch time.** |

**Proposed Core ML contract.** Nothing is agreed yet. Both community proposals have the same shape:
1. A re-exported encoder with extra outputs: the block-8 hidden state, and the block-24 (2.0) or block-18 (Nano) hidden state.
2. A separate fp32 `cohere_alignment_head.mlmodelc` (CPU) that takes those states plus the log-mel `input_features` and returns CTC logits (80 ms) and boundary logits (10 ms).
3. Swift host alignment that returns `tokenTimings` with window offsets applied.

FluidVoice-Labs' working build already uses this split (`CohereTimingHeads.mlmodelc`, "timing heads stay fp32 on the CPU"). ([FluidVoice-Labs 2.0 8-bit](https://huggingface.co/FluidVoice-Labs/cohere-transcribe-2.0-coreml-8bit), [Nano 8-bit](https://huggingface.co/FluidVoice-Labs/cohere-transcribe-2.0-nano-coreml-8bit))

**Timeline signals (my inference, not a commitment from anyone):**
- *For:* FluidAudio shipped 2.0 support on release day (PR #1234 merged 2026-12-07). The maintainer acted on #1237's side issues within hours (#1239). Two outside contributors have offered to write the Swift side. Demand is strong: at least four Mac apps asked in a day.
- *Against:* The maintainer has said nothing on timestamps. The change needs a **new Core ML export** of both encoders in Alex-Wengg's `model-lab`, which only the maintainers publish to `FluidInference/*`. The fp16 RMSNorm workaround already shows how fragile the 2.0 encoder export is. Adding fp32 intermediate outputs is not trivial. Nothing gives a date.
- **Bottom line:** it could land within days to weeks, but it is unscheduled. Biscotti should not plan the live test around it without a check-in. An alternative path exists today: FluidVoice-Labs' Core ML builds plus a Swift host aligner, as Pipit did (§4). But that means leaving FluidAudio's `CoherePipeline` for this model.

## 4. How accurate are the timings?

### The `CohereTimingHeads` benchmark in #1237 (kmedved, M5 Max): no ms error is reported

The issue's community benchmark **does not report timing error in ms**. It reports speaker attribution after diarization on 2-speaker conversations:

> "Pairing FluidAudio's `OfflineDiarizerManager` with Silero VAD pause-chunking (regions merged up to 20 s or 30 s) on 2-speaker conversations collapsed speaker attribution to **51.8%–52.7%** (1/6–2/6 turns) at 0.7 s turn gaps and **53.8%** (1/8 turns) at 0.15 s turn gaps because greedy VAD merges span multiple speakers. Using `CohereTimingHeads` (FP32 CPU) with CTC Viterbi + 10 ms boundary refinement brought speaker attribution back to **100.0%** (6/6 turns) and **98.8%** (8/8 turns), matching Parakeet's word-level timestamps, at ~31 ms overhead per 30 s window."

Read this carefully. It is a tiny synthetic test (6–8 turns). "Matching Parakeet" refers to attribution, not to ms error. Its lesson: chunk-level times (VAD regions) are useless for speaker alignment, and word timings fix that. The overhead is small (~31 ms per 30 s window, and 4–6% in transcribe.cpp per kiranjd).

### Independent timing-accuracy numbers

| Source | Setting | Cohere 2.0 | Cohere 2.0 Nano | Parakeet TDT | Whisper |
|---|---|---|---|---|---|
| [FA-Bench leaderboard](https://www.olewave.com/en/leaderboard/fa-bench) (Olewave, updated 2026-12-08), "ASR with timestamps", TIMIT + Buckeye, clean + noisy | word MAE | **19.5 ms** (F1@20 ms 0.683) | **19.0 ms** (F1 0.685) | 79.4 ms (F1 0.164) | large-v3 136.4 ms |
| Same, forced alignment | word MAE | 20.9 ms | 20.8 ms | – | – |
| [Pipit benchmark record](https://github.com/Neeeser/Pipit/tree/main/Benchmarks/results/2026-12-07-cohere-transcribe-2) (M5 Max, 11 meeting-style tracks incl. AMI, ~10.4 k paired words) | **median word-start gap** vs reference | 0.115 s | 0.110 s | 0.173 s (v3) | turbo 0.164 s (7 tracks) |
| Same | within 0.25 s / 0.5 s | 62.3% / 77.4% | 62.5% / 77.7% | 61.5% / 80.1% | 59.9% / 78.0% |
| [FluidVoice 8-bit Core ML vs fp32 original](https://huggingface.co/FluidVoice-Labs/cohere-transcribe-2.0-nano-coreml-8bit) | quantization effect | 99.5% of word timestamps within 40 ms | 99.7% within 40 ms | | |

Notes:
- FA-Bench: "Olewave scored both Cohere models once, on November 30, 2026, from a pre-release version, and checked the public release against it." Cohere's training-data claims are "Stated by email, public source pending". FA-Bench's Parakeet row (79.4 ms) matches the ~80 ms figure in the October research.
- The Pipit numbers come from Pipit's own scorer (`score_timing.py`) on meeting audio (AMI + synthetic calls). Its absolute gaps are larger than FA-Bench's because the references and audio are harder. The relative order is the same: Cohere's starts are about 60 ms closer than Parakeet's in median. Its tail is no better: Parakeet has slightly more words within 0.5 s (80.1% vs ~77.5%).
- Cohere's own claim ([card](https://huggingface.co/CohereLabs/cohere-transcribe-2.0)): top places on FA-Bench and the Nyra Speech Timing Benchmark (F1@50 ms 80.1–80.4 timing own transcripts). FA-Bench independently confirms first place.

### End-to-end speaker attribution (the metric Biscotti cares about)

[Pipit PR #234](https://github.com/Neeeser/Pipit/pull/234) is from a macOS meeting app with its own diarizer pipeline. It ran FluidVoice's 8-bit Core ML builds with a Swift port of the timing heads on an M5 Max. On 30 simulated calls built from 5 AMI meetings:

| | Parakeet TDT v3 | Nano (Core ML) | 2B (Core ML) |
|---|---:|---:|---:|
| tcpWER mean | 28.1% | 25.6% | 24.9% |
| cases better than Parakeet | | 30 of 30 | 30 of 30 |
| words under the right speaker | 87.8% | 96.5% | 97.2% |
| DER | 29.0% | 23.9% | 22.9% |

([native record](https://github.com/Neeeser/Pipit/tree/main/Benchmarks/results/2026-12-07-cohere-transcribe-2-native)). These are single runs on one app's pipeline, not SpeakerKit. Still, it is the best evidence that **once timings exist**, Cohere 2.0 words align to speakers at least as well as Parakeet's, and probably better.

## 5. Implications for Biscotti

- **Today (v0.18.6): unusable.** There are no word timings, so SpeakerKit has nothing to align.
- **If #1237 lands in the shape proposed:** the timings would be the best open-model timings measured (FA-Bench ~19 ms MAE vs Parakeet ~79 ms, Whisper ~136 ms). That is well inside the 0.15 s word-gap rule. Things to check when it lands:
  1. Times are absolute, with window offsets applied (kiranjd's ask).
  2. Whether only the 80 ms CTC head is exported, or also the 10 ms boundary head. An 80 ms-only export would put Cohere on Parakeet's grid.
  3. Behaviour on sliding-window seams. Upstream times non-overlapping chunks. FluidAudio's default English path overlaps windows by 5 s and merges tokens, which makes it hard to map words back to one window's frames. `.pauseAligned` avoids this.
  4. Words that can't be aligned. Upstream drops them into `unaligned_words`; Pipit spreads them evenly. Biscotti needs a policy.
- **Glue:** the same token-to-word folding as for Parakeet, plus the leading-space word text and probability defaults from the October contract work. Cohere gives no per-word confidence upstream, so default it to 1.0.
