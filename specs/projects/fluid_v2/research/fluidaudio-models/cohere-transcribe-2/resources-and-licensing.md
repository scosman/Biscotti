# Speed, Memory, Download Size, Licensing and Gating

Fetched 2026-12-08.

## 1. Speed and memory (FluidAudio v0.18.6 and model cards)

From `Documentation/ASR/Cohere.md`, the FluidInference cards ([Nano](https://huggingface.co/FluidInference/cohere-transcribe-2.0-nano-coreml), [2.0](https://huggingface.co/FluidInference/cohere-transcribe-2.0-coreml)) and [PR #1234](https://github.com/FluidInference/FluidAudio/pull/1234). All measured on an M5 Pro with macOS 27 unless noted.

| | 2.0 Nano (`q8`) | 2.0 (`f16`) | 03-2026 (`q8`, for scale) |
|---|---|---|---|
| Encoder per 35 s window (ANE) | 70–95 ms in the Swift CLI (41 ms in a Python Core ML harness) | ~1.3 s (Python harness) | ~1.2 s |
| Decoder per token (ANE) | ~2.5 ms (3.1 ms in the harness) | ~8.5 ms | — |
| Whole `transcribeLong` call, release CLI | 23.7 s clip 0.37–0.48 s (49–64x); **147 s English 1.7–2.3 s (63–85x)**; 107 s Japanese 1.6–1.8 s | 23.7 s 1.70 s (14x); **147 s English 6.6 s (22x)**; 107 s Japanese 10.4 s (10x) | 16.9 s clip ~1.5 s |
| Max RSS, release CLI, 3 calls (`/usr/bin/time -l`) | **80 MB** (footprint ~40–50 MB) | **4.2 GB** | 7.4 GB |
| First load | not published | 29 s (Python harness) | ANE cold compile ~3 min on M2 (up to ~6 min), once per process |

Extrapolation (inference, not measured): at those rates a 1-hour English meeting takes about **40–60 s with Nano** and **~2.5–3 min with full 2.0**, with no concurrency. For comparison, the October research had Parakeet at about 10 s for 1 h on an M5 Pro. Nobody has published a FluidAudio 1-hour run of either 2.0 model.

Other speed data points:
- kmedved (#1237, M5 Max, LibriSpeech long-form): FluidAudio's fixed-35 s path did Nano at **45–71x** and the FP16 2B on the ANE at **8.6–11.5x**. FluidVoice's split with cross-KV precompute and multi-window (5/15/35 s) encoders did 110–117x (Nano) and 29–33x (2B, 8-bit on GPU) with timing heads. The 2B GPU working set was "~4.3–5.3 GB unified RAM vs ~260 MB ANE". So FluidAudio's decoder recomputes cross-attention K/V every step, which leaves a 2–3x speedup on the table. #1237 also asks for that ("cross-KV precompute").
- Pipit native Core ML engine (M5 Max, 105 min of meetings, load included): Nano 159x, 2B 107x, Parakeet TDT v3 207x.
- The Nano mel filterbank is "now ~25–30% of a Nano call" (PR #1234 follow-ups). This is a known optimisation target.

**Memory note for Biscotti:** Nano's ~80 MB RSS on the ANE is tiny, comparable to Apple Speech's profile in our STTLab run. The full 2.0's 4.2 GB RSS (FP16 encoder) is heavy for 8–16 GB Macs running a meeting app beside Zoom. Keep the encoder off the GPU: for 03-2026 the GPU path cost "~10 GB more resident" ([#1045](https://github.com/FluidInference/FluidAudio/issues/1045)). The defaults are already `.cpuAndNeuralEngine`.

**Robustness fix in v0.18.6 (#1239):** each encoder and decoder prediction is now wrapped in `autoreleasepool`, and `Task.checkCancellation()` runs at every decode step and before each window. Before this, kmedved saw "Core ML E5RT eventually throws `Failed to allocate memory IOSurface object (3)` after ~8k decode steps". A 1-hour meeting is about 120 windows × ~150 tokens ≈ 18k steps, so **Biscotti needs v0.18.6 or later** for Cohere.

## 2. Download size

FluidAudio's required files are `cohere_encoder.mlmodelc`, `cohere_decoder_cache_external_v3.mlmodelc` and `vocab.json` (`ModelNames.CohereTranscribe.requiredModels`). Subfolder per `Repo`: `q8` for Nano and `f16` for 2.0.

| Model | Download (required files) | Repo also holds |
|---|---|---|
| 2.0 Nano `q8` | ~505 MB (345 MB encoder + 160 MB decoder) | `f16/`, `.mlpackage` sources (repo total 1.25 GB) |
| 2.0 `f16` | ~4.0 GB (3.7 GB encoder + 289 MB decoder) | `.mlpackage` sources (repo total 4.25 GB) |
| For scale: Parakeet v3 / ultra (Oct research) | ~480 / ~630 MB | |

Whether FluidAudio's downloader fetches only the `.mlmodelc` files or the whole subfolder (which includes `.mlpackage`) is a library-subtopic question; I did not verify it. The third-party FluidVoice-Labs 8-bit builds are 508 MB (Nano) and 2.1 GB (2B), with timing heads included.

## 3. Licensing and gating

| Repo | License | `gated` (HF API, 2026-12-08) |
|---|---|---|
| [CohereLabs/cohere-transcribe-2.0](https://huggingface.co/CohereLabs/cohere-transcribe-2.0) | Apache-2.0 | **false** |
| [CohereLabs/cohere-transcribe-2.0-nano](https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano) | Apache-2.0 | **false** |
| CohereLabs/cohere-transcribe-03-2026 (the March model) | Apache-2.0 | **"auto"** (still gated) |
| FluidInference/cohere-transcribe-2.0-nano-coreml | Apache-2.0 (`base_model: CohereLabs/cohere-transcribe-2.0-nano`) | **false** |
| FluidInference/cohere-transcribe-2.0-coreml | Apache-2.0 | **false** |
| FluidInference/cohere-transcribe-03-2026-coreml | Apache-2.0 | false |
| FluidVoice-Labs/cohere-transcribe-2.0-coreml-8bit (third party) | Apache-2.0, "Keep `LICENSE` and `NOTICE` with the files" | false |

(Read from `https://huggingface.co/api/models/<repo>` via Tavily extract. The direct HF fetch was blocked in this session.)

- **The March model's gating did not carry over to 2.0.** Both 2.0 checkpoints are ungated, and so are FluidInference's Core ML conversions (including the 03-2026 conversion, though the 03-2026 original is still gated). Anonymous runtime download into Biscotti's models folder works. The October research's flag ("Cohere is gated … complicates automatic in-app download") no longer applies to 2.0.
- **Apache-2.0 obligations:** keep the license and any NOTICE, and state changes. A Core ML conversion or quantization is a change. Apache also carries the patent-retaliation clause. This is lighter than CC-BY-4.0 attribution (Parakeet), and Biscotti already handles both kinds. The card's "Terms of Use" paragraph only restates Apache 2.0.
- **Cohere's card limitation relevant to Biscotti's custom vocabulary:** "No unstructured prompting … free-form text prompts and custom vocabulary lists are not supported." Cohere 2.0 therefore has no native vocabulary biasing, unlike Whisper's prompt tokens. A path via FluidAudio's `VocabularyBoostingSession` plus Cohere word timings was reported to work by kiranjd in #1237 (7/7 rescues). That depends on #1237 and belongs to the library/vocabulary subtopic.
