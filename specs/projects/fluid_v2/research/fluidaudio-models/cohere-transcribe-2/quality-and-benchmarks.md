# Quality: Cohere's Claims vs Independent Results vs FluidAudio's Port

Researched 2026-12-08. Both models were released 2026-12-07, so independent data is one day old and thin.

## 1. Cohere's claims (model cards + blog, 2026-12-07)

From the [2.0 card](https://huggingface.co/CohereLabs/cohere-transcribe-2.0), the [Nano card](https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano) and the [blog](https://cohere.com/blog/transcribe-2). These are Cohere's own runs unless they cite a leaderboard. Cohere's runs use language auto-detection and verbatim mode, scored with Cohere's normaliser.

| English WER (%) | 2.0 (2B) | 2.0 Nano (450M) | 03-2026 (2B) |
|---|---:|---:|---:|
| Open ASR Leaderboard, 9 sets (v1.18.0, 2026-12-04) | 4.97 | 5.77 | 6.72 |
| Open ASR Leaderboard, 7 public sets | 4.39 | 5.22 | 6.26 |
| **AMI** (leaderboard column) | **6.52** | **7.70** | 7.02 |
| Earnings-22 (leaderboard column) | 4.27 | 5.05 | 7.88 |
| Long-form, 6 sets (Cohere's runs: Earnings-21/22, CORAAL, AppTek call-center, Rev16, TED-LIUM 3) | 7.77 | 8.20 | 14.07 |
| CHiME-6 (far-field conversations) | 13.26 | 14.92 | 16.02 |
| Far-field ASR Leaderboard | 8.13 | 12.95 | 15.03 |
| HushBench (clips with any output on non-speech) | 0.00% | 0.61% | 48.71% |

For reference, the same leaderboard table (v1.18.0) gives `parakeet-ultra` AMI 8.42 / avg9 6.56 and `parakeet-tdt-0.6b-v3` AMI 9.01 / avg9 6.95. In Cohere's long-form runs, Parakeet TDT v3 scores 10.13 against Nano's 8.20 (blog Figure 10).

Caveats on these claims:
- The leaderboard now has 9 sets (it added URGENT24, Voice Arena Monsoon and two hidden sets). Its numbers **are not comparable** with the 21-10-2026 snapshot in `specs/research/stt-engine-swap/stt-models-and-paywall/model-landscape.md` (Parakeet v3 AMI was 9.42 there and is 9.01 here).
- The "Long-form, 6 sets" figure is **Cohere's own run**, using upstream's energy-split chunking. It is not the Open ASR Leaderboard long-form tab.
- The 03-2026 → 2.0 long-form jump (14.07 → 7.77) is large. Cohere says the 03-2026 numbers are "now generated via the `transformers` implementation". That differs from the 9.73 the leaderboard long-form tab gave 03-2026 in October, so the methods differ.

## 2. Independent results

**Open ASR Leaderboard long-form tab.** The `hf-audio/leaderboard_longform` dataset (fetched 2026-12-08 via Exa) still has **no Cohere 2.0 or Nano row**. It lists `cohere-transcribe-03-2026` at 9.73, Parakeet v3 at 10.72 and Whisper-turbo at 11.01, unchanged since October. Either the tab has not been updated for 2.0 yet, or the fetch was a cached copy. **No independent long-form leaderboard number exists for 2.0 yet.** The short-form AMI numbers above come from the leaderboard's own evaluation, as Cohere's card quotes it. I could not open the live leaderboard space (the fetch failed).

**Pipit (macOS meeting app, M5 Max, one run per config)** — [record](https://github.com/Neeeser/Pipit/tree/main/Benchmarks/results/2026-12-07-cohere-transcribe-2). This is the closest thing to an independent meeting test. It covers 11 tracks (105 min), scored with a normaliser that drops hesitations:

| Engine | AMI call audio | AMI local mic | Synthetic call | Synthetic local mic | Synthetic in person |
|---|---:|---:|---:|---:|---:|
| Cohere 2B, verbatim | 24.8% | 11.1% | 6.8% | 2.0% | 8.7% |
| Cohere Nano, verbatim | 25.0% | 10.2% | 7.8% | 2.9% | 8.9% |
| Qwen3-ASR 1.7B 8-bit | 25.4% | 9.2% | 6.7% | 1.8% | 8.3% |
| Parakeet TDT v3 | 28.8% | 14.2% | 8.8% | 2.8% | 10.3% |
| Whisper Large v3 Turbo | 32.0% | 18.6% | 11.8% | 9.0% | 12.6% |

Through the whole pipeline (tcpWER, diarization included):
- `deciding` suite, 14 real meetings: Parakeet 47.7%, Nano 46.0–46.9%, 2B 45.4%. The 2B model beat Parakeet on 14/14 cases; Nano beat it on 11–13/14.
- `calls` suite, 30 cases: Parakeet 28.1%, Nano 25.6%, 2B 24.6–24.9%. Both beat Parakeet on 30/30.

**This supports Cohere's direction.** Both Cohere models beat Parakeet v3 on meeting audio, by about 1.5–4 points WER, and both beat Whisper turbo by more. Nano and 2B are close on English meetings. The 2B model's lead is mainly far-field, code-switching and non-English (card).

**FluidVoice-Labs 8-bit vs fp32 original** (a third-party Core ML build, not FluidAudio's): English, 990 clips across 8 sets, mean WER Nano 4.531 → 4.526 and 2B 3.825 → 3.839. AMI subset: Nano 7.72, 2B 7.40. Long recordings (11 files, 1–15 min): "equal or lower error than the original on all 11" ([Nano](https://huggingface.co/FluidVoice-Labs/cohere-transcribe-2.0-nano-coreml-8bit), [2B](https://huggingface.co/FluidVoice-Labs/cohere-transcribe-2.0-coreml-8bit)).

**kmedved in #1237** (M5 Max, LibriSpeech): FluidAudio Nano 1.91% vs the FluidVoice split 1.90% (test-clean short). 2B: 2.71% vs 2.71% (test-other short); 2.43% (FluidAudio FP16) vs 2.12% (FluidVoice 8-bit) on test-other long ([#1237](https://github.com/FluidInference/FluidAudio/issues/1237)).

**Not found:** any independent 1-hour real-meeting WER, any punctuation-quality measure, or any third-party test of FluidAudio's own 2.0 port on long-form.

## 3. FluidAudio's Core ML port: precision and parity

From `Documentation/ASR/Cohere.md` (v0.18.6), the FluidInference model cards and [PR #1234](https://github.com/FluidInference/FluidAudio/pull/1234):

| | 2.0 Nano | 2.0 |
|---|---|---|
| Shipped precision | `q8/`: INT8 per-channel encoder (345 MB) + FP16 decoder (160 MB). Also `f16/` encoder (685 MB) | `f16/` only: FP16 encoder (3.7 GB) + FP16 decoder (289 MB) |
| Parity vs `transformers` 5.27.0 fp32 greedy, 28 FLEURS clips (2 per language, language given) | 26/28 token-identical for both q8 and f16 | **28/28** token-identical |
| The diffs | "Both drop a trailing period on one English clip; the FP16 encoder also writes `τον` for `το` once in a 177-token Greek clip, the INT8 encoder instead ends one French clip two words early." | none |
| Why this precision | "the Nano's weights tolerate per-channel INT8" | "INT8 weights, per-channel or blockwise, change where those activations form and the output collapses (per-frame cosine against fp32 down to 0 even with fp32 compute)". Massive-activation channels near 7,000 from layer 8 on. The export rewrites every RMSNorm so fp16 doesn't overflow |

FluidAudio has **not published WER for 2.0 or Nano** beyond these 28 parity clips. The PR checklist ticks "FLEURS WER runs with `cohere-benchmark --model 2.0-nano`", but no numbers appear in the docs. The 03-2026 FLEURS and LibriSpeech tables in Cohere.md are for the old model and must not be read as 2.0 results.

INT8 quality loss for Nano is therefore "token-identical on 26/28, same as FP16" on short clips. Independent 8-bit builds (FluidVoice's LUT quantization, Pipit's MLX 8-bit) also show no measurable loss. Note the contrast: FluidVoice's 2B is 8-bit at 2.1 GB, while FluidAudio's is FP16 at 3.7 GB. FluidVoice used 8-bit palettization (lookup tables per 16 rows) rather than linear INT8, and that worked for the 2B model where FluidAudio's linear INT8 failed.

## 4. Verdict on quality

- On English meeting audio, **both 2.0 models are a real step up from Parakeet v3 and from Whisper turbo**. Cohere's leaderboard AMI numbers and Pipit's independent meeting runs agree on this. The gap to Biscotti's baseline should be checked on our 16 meetings. Biscotti ships Whisper large-v3-turbo, and both Whisper turbo and Parakeet trail Cohere 2.0 in Pipit.
- **Nano vs 2B on English meetings:** close (Pipit 25.0 vs 24.8 on AMI call audio; Nano even better on AMI local mic). The 2B model's wins are far-field (Far-field LB 8.13 vs 12.95), code-switching (7.05 vs 14.91) and the Nano loop issue (see `long-form-and-modes.md`).
- The **long-form claims are not independently confirmed**. They were also measured with upstream's chunking, which FluidAudio's default English path does not reproduce.
