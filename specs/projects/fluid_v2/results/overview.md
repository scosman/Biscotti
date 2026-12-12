# Results Overview — Fluid v2 Model Test

**Lock decision (2026-12-09):** both models locked. See `functional_spec.md` §8.6.

- **Cohere Transcribe 2.0 Nano** (`cohere-nano-v1`): recommended for 16 GB+ Macs.
- **Parakeet TDT Ultra** (`parakeet-ultra-v2`, melChunkContext on): recommended for <16 GB Macs.
- **Parakeet v3** and **Nemotron Unified**: not locked. Leftovers deleted.
- **Whisper**: never recommended for new users. Becomes the long-tail language choice.

## Setup

| Item | Value |
|---|---|
| Mac | Apple M4 Pro, 48 GB, macOS 15.6.1 (24G90) |
| Meetings | 16 (m01--m16), 13.4 h total, all English |
| Reference | MAI-Transcribe 2.5 |
| FluidAudio | Pinned upstream `21da845` (Cohere strided-copy fix merged) |
| Segment tuning | 3.0 / 8.0 / 30.0 s (kept) |

## Pass/fail table (functional spec §8.4)

| Criterion | Cohere Nano | Parakeet Ultra | Parakeet v3 |
|---|---|---|---|
| **1. Accuracy** (WER and LLM-judged ≥ Whisper) | PASS | PASS | PASS |
| **2. Speaker alignment** (≥ Whisper) | PASS | PASS | PASS |
| **3. Stability** (16/16, no hangs/drops/loops) | PASS | PASS | PASS |
| **4. Language support** (English + major European) | PASS (14 langs incl. CJK+Arabic) | PASS (25 European) | PASS (25 European) |
| **Overall** | **PASS** | **PASS** | **PASS** |

Nemotron Unified did not pass the probe threshold (§8.3): WER 10.54% is higher than Whisper's 10.35%.

## Summary table

| Metric | Whisper | Cohere Nano | Parakeet Ultra (mcc-on) | Parakeet v3 |
|---|---|---|---|---|
| WER vs MAI 2.5 | 10.35% | **5.63%** | 7.72% | 7.88% |
| Start error med / p90 | 0.06 / 0.26 s | **0.01 / 0.04 s** | 0.07 / 0.19 s | 0.09 / 0.22 s |
| Med+high win ratio vs Whisper | -- | **1.74x** | 1.38x | 1.14x |
| High-severity win ratio vs Whisper | -- | **1.8x** | 1.8x | 1.2x |
| Speaker word agreement vs ref | 98.24% | 99.20% | **99.55%** | 99.50% |
| Speed (median RTFx) | 15x | 80.6x | **268x** | 253x |
| Peak memory (avg / max) | 298--868 MB | 495 / 998 MB | **169 / 781 MB** | 189 / 777 MB |
| Cold compile | -- | 41.3 s | 31.8 s | 35.6 s |
| Warm load (new process) | -- | 0.19 s | 0.12 s | 0.13 s |
| Stability | 16/16 | 16/16 | 16/16 | 16/16 |
| Language label | en (all 16) | en (all 16) | en (all 16) | en (all 16) |

## Measured placeholder values

| Placeholder | Cohere Nano | Parakeet Ultra |
|---|---|---|
| `{Size}` (download, rounded to 10 MB) | 590 MB | 630 MB |
| `{N}` (speed vs Whisper, rounded) | 5x | 18x |
| `{LangCount}` | 14 | 25 |

**{Size} derivation:** Cohere Nano download: 585 MB required files on HF (rounded to 590 MB). Parakeet Ultra download: 632 MB on HF (rounded to 630 MB). These are the total download sizes of the model component; they do not include SpeakerKit (~33 MB, shared).

**{N} derivation:** Cohere median RTFx 80.6x / Whisper 15x ≈ 5.4x, rounded to 5x. Parakeet median RTFx 268x / 15x ≈ 17.9x, rounded to 18x.

**Real-meeting Cohere speed (31 m 40 s meeting):** about 44× at concurrency 1, 48× at concurrency 2 (8 % faster, byte-identical output). The UI label is "Fast – 50×" (conservative vs the 80.6× STTLab median, which uses shorter clips).

**{LangCount}:** Cohere: 14 languages (en, fr, de, es, it, pt, nl, pl, el, ar, ja, zh, vi, ko). Parakeet: 25 European languages (bg, hr, cs, da, nl, en, et, fi, fr, de, el, hu, it, lv, lt, mt, pl, pt, ro, sk, sl, es, sv, ru, uk).

## Head-to-head: Cohere Nano vs Parakeet Ultra

4,530 non-trivial disagreement regions, judged by 10 Sonnet judges. Medium+high: Cohere better 556, Ultra better 326 (1.7x). High only: 214 vs 115. Cohere wins medium+high on 15 of 16 meetings.

Custom vocabulary could narrow the gap (Ultra's top 5 terms close it to 1.13x), but Cohere still leads on general (non-term) errors 145 vs 180. See `parakeet.md` for the full analysis.

## Lock rationale

Both models pass §8.4 and beat Whisper on all criteria. They serve different user segments:

- **Cohere Nano:** most accurate overall, strong word timing, moderate speed (5x Whisper), moderate memory (~500 MB). Best for users with enough RAM who want the highest transcription quality. No custom vocabulary support.
- **Parakeet Ultra:** very accurate, extremely fast (18x Whisper), low memory (~170 MB avg). Best for lower-RAM Macs and users who value speed. Supports vocabulary boosting (Phase 8).

Recommendation policy: Cohere for 16 GB+, Parakeet for <16 GB. Whisper becomes the long-tail language choice (99 languages). Apple Speech is never recommended.
