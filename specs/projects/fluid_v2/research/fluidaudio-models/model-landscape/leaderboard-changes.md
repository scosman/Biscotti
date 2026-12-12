# Open ASR Leaderboard: changes since the 21-10-2026 snapshot

Researched 2026-12-08. The baseline is the "21-10-2026" (v1.12.3) snapshot in
`specs/research/stt-engine-swap/stt-models-and-paywall/model-landscape.md`.

## How this was sourced, and its limits

- **Version registry (primary, read directly):** the leaderboard Space's
  [`init.py`](https://huggingface.co/spaces/hf-audio/open_asr_leaderboard/raw/main/init.py)
  (fetched through Exa; `huggingface.co` is blocked for direct fetches in this session). It lists every version label,
  its changelog line and the pinned dataset revisions. The current version is
  **"07-12-2026" = v1.18.1**: "Add Cohere Transcribe 2.0 and Cohere Transcribe 2.0 Nano to English short-form,
  multilingual, and long-form." It pins `english_short_latest.csv` @ `d63c0f49…` and `longform_latest.csv` @ `0514dbfb…`.
- **Result CSVs: not readable.** Both `hf-audio/open-asr-leaderboard-results` and `hf-audio/leaderboard_longform` now
  return HTTP 401 at the pinned revisions and through the datasets-server API (Exa, Tavily). They were readable in
  October, so the datasets seem to be gated now. The only copy I could read is a stale cached `main` (the October file).
- **What that means:** I could not re-derive a full "Mean8"-style table as the October doc did. The per-set numbers for
  **new** entries below come from model cards that quote the leaderboard and from articles that read the live board.
  Each number says where it came from. Numbers for models already in the October table (Parakeet v2/v3, Whisper, Canary,
  Granite, Qwen3-ASR, etc.) have not changed on the short-form tab, because their eval runs were not redone. Fluid
  Speech Pro's card repeats v2 = 6.43 / AMI 9.09 and v3 = 6.51 / AMI 9.42, which match October.

## Methodology changes since 21-10 (from the changelog in `init.py`)

| Version | Date | Change that affects comparisons |
|---|---|---|
| 1.13.0 | 26-10-2026 | "Update longform for H200 and new normalizer". **Long-form numbers from October cannot be compared with today's.** Parakeet v3's long-form average went from 10.72 (October doc) to **12.60** (see below). |
| 1.14.0 | 02-11-2026 | "Remove Librispeech Clean and Other from default datasets." The default average is now 7 public sets (AMI-Cleaned, Earnings22-Cleaned-AA-chunked, Gigaspeech-Cleaned, SPGISpeech, URGENT24, Voice Arena Monsoon, Voxpopuli-AA-Cleaned) plus 2 private sets (scripted, conversational). |
| 1.15.0 | 06-11-2026 | New accent data (Egyptian, Nigerian English). "Normalizer fix: better logic for removing speech/sound tags." |
| 1.16.1 | 18-11-2026 | Open models above 10 % average WER removed. |
| 1.16.3 | 25-11-2026 | "Show ensemble models" toggle (ishiki-asr-1.0 is a 13 B ensemble). |
| 1.17.0 | 26-11-2026 | **VoiceCodeBench** added (WER plus an *Entity Match* metric) for models run so far. This is relevant to Biscotti's technical-term errors, but I could not read the per-model values. |

The October doc's "Mean8" (my 8 public sets including LibriSpeech) no longer matches what the board shows. Use the
per-set columns, especially **AMI-Cleaned**, for meeting comparisons.

## New open-weight entries since 21-10 (English short-form)

From the changelog: Nemotron-3.5-Transcribe-30B-A4B (28-10), Luciole-8B-Audio, fonada/kapture-v3 (30-10),
Musci-ASR-qwen-1019-hf, reson8/rumble-2 (10-11), FluidVoice-Labs/fluid-speech-pro, yoob-asr-pro-v1,
SOV-Transcribe-1, FermionResearch/Phonon-2.5 (13-11), oruk/orukqwen-asr-1.7b, qvac/TranscribePsy-250M-EU-sub,
Reson8/Rumble-2-Flash, opusclip/steno-v1-preview (18-11), OmniASR v2 (CTC/LLM 300M–7B) and
Banafo/Kroko-ASR-XL-EN-Offline (20-11), oruk/oruk-fourier-2b, ishiki-asr-1.0, SpeedASR-v1-65M, udgamlabs/Shruti (25-11),
moondream/parakeet-ultra and Sonaflow/bessel-consensus3-r1 (26-11), Lokutor Conv 2.0, Nur-V1, Gabsy Ear, Voxtral
Mini/Small Transcribe 3 (01-12; these are API models), Hojo-ASR V1.5 (03-12), KrokoMusci (04-12), Cohere Transcribe 2.0
and 2.0 Nano (07-12).

**Removed:** FermionResearch/Phonon-2 and distil-large-v3.5 (20-11); bosonai/higgs-audio-v3-stt, Edge0/ARK-ASR-3B and
HojoAI/Hojo-ASR-V1 (25-11).

**Not on the board:** `nvidia/nemotron-labs-unified-asr-0.6b` and `nvidia/parakeet-unified-en-0.6b` (no changelog entry).
Their numbers are self-reported only.

### Per-set numbers I could source for the new and relevant entries

WER %, lower is better. "7-pub" = mean of the current 7 public default sets.

| Model | License | Size | AMI-C | Earn22-C | 7-pub | Source |
|---|---|---|---|---|---|---|
| CohereLabs/cohere-transcribe-2.0 | Apache-2.0 | 2 B | 6.52 | — | 4.39 | Cohere blog (7-pub); AMI from a secondary article reading the board ([claudegpt.si](https://claudegpt.si/news/cohere-transcribe-vs-whisper-parakeet)). *Cohere subtopic.* |
| Musci-ASR (qwen-1019) | Apache-2.0 | 2 B | 6.53 | 5.83 | 5.15 | Fluid Speech Pro card's leaderboard table |
| oruk/oruk-fourier-2b | **CC BY-NC 4.0** | 2.04 B | 6.73 | 5.61 | 4.95 | [card](https://huggingface.co/oruk/oruk-fourier-2b) (maintainer-reproduced) |
| ibm-granite/granite-speech-5.0-2b | Apache-2.0 | 2 B | 6.96 | 6.22 | 6.05 | unchanged from October |
| **FluidVoice-Labs/fluid-speech-pro** | CC-BY-4.0 | 0.63 B | **7.55** | **5.42** | **5.43** | [card](https://huggingface.co/FluidVoice-Labs/fluid-speech-pro) (beam 4; clean mode on SPGI) |
| Banafo/Kroko-ASR-XL-EN-Offline | **Kroko Community 2.1** (revenue cap) | 0.15 B | 7.68 | 6.45 | 5.97 | [card](https://huggingface.co/Banafo/Kroko-ASR-XL-EN-Offline) (own run, beam 6) |
| oruk/orukqwen-asr-1.7b-v2 | Apache-2.0 | 2.04 B | 7.68 | 5.89 | 5.42 | [card](https://huggingface.co/oruk/orukqwen-asr-1.7b-v2) (own run, official harness) |
| nvidia/NVIDIA-Nemotron-3.5-Transcribe-30B-A4B | OpenMDW-1.1 | 30 B (≈4.3 B active) | 7.78 | 5.25 | 5.51 | Fluid Speech Pro card's leaderboard table |
| Reson8/Rumble-2-Flash | Apache-2.0 | 0.5 B | — | — | 6.08 | Cohere blog table |
| nvidia/parakeet-tdt-0.6b-v2 | CC-BY-4.0 | 0.6 B | 9.09 | 6.76 | 6.43 | unchanged |
| nvidia/parakeet-tdt-0.6b-v3 | CC-BY-4.0 | 0.6 B | 9.42 | 5.85 | 6.51 | unchanged |
| *nemotron-labs-unified-asr-0.6b* (not on board) | OpenMDW-1.1 | 0.6 B | *7.91* | *6.96* | — | [NVIDIA card](https://huggingface.co/nvidia/nemotron-labs-unified-asr-0.6b), offline, self-reported on the same cleaned sets |

**Cross-check of the Nemotron Unified self-report (my arithmetic):** NVIDIA's card gives a 7-set English mean of
**4.68** (AMI, Earnings22, GigaSpeech, LS-clean, LS-other, SPGI, VoxPopuli) and lists parakeet-tdt-0.6b-v3 at 4.93 on
the same sets. Recomputing v3 from the leaderboard's own per-set numbers on those 7 sets gives
(9.42+5.85+7.99+1.52+3.13+3.63+3.05)/7 = **4.94**. The NVIDIA harness reproduces the leaderboard for v3, which makes the
Unified numbers credible. They are still unverified by the maintainers. On the same 7 sets, v2 is
(9.09+6.76+8.15+1.28+2.73+1.94+3.78)/7 = **4.82**.

## Long-form tab (v1.18.1, Earnings21 + Earnings22 + CORAAL)

The CSV is gated (401), so these come from cards and articles that read the board after the 26-10 normalizer and H200
re-run:

| Model | Long-form avg | Source |
|---|---|---|
| OtterAI speech-v3.1 (proprietary) | 8.19 | [Metarix](https://metarix.io/cohere-transcribe-2-benchmarks) |
| ElevenLabs Scribe v2 (proprietary) | 8.45 | Metarix; [parakeet-ft-v1 card](https://huggingface.co/freetranscribe/parakeet-ft-v1) gives 8.44 |
| Cohere Transcribe 2.0 | 9.00 | Metarix; [Voice AI Space](https://www.voiceaispace.com/articles/cohere-transcribe-2-open-weight-speech-to-text) |
| Cohere Transcribe 2.0 Nano | 9.48 | Voice AI Space |
| Reson8 resonant-1 (proprietary) | 9.74 | parakeet-ft-v1 card (as of 26-10) |
| **freetranscribe/parakeet-ft-v1** (Parakeet v3 fine-tune) | **9.81** | its card: "ranks third of 13 … first among models with open weights" as of 2026-10-26 |
| NVIDIA Nemotron 3.5 Transcribe 30B | 10.98 | [NVIDIA card](https://huggingface.co/nvidia/NVIDIA-Nemotron-3.5-Transcribe-30B-A4B) |
| nvidia/parakeet-tdt-0.6b-v3 | 12.60 | claudegpt.si (secondary); parakeet-ft-v1 card measures 12.54 with the leaderboard script and says "the leaderboard's own run of v3 is … 12.60". The Nemotron card quotes 13.37 for v3, which suggests an older run. |
| openai/whisper-large-v3-turbo | 12.82 | claudegpt.si (secondary) |
| openai/whisper-large-v3 | 13.10 | claudegpt.si (secondary) |

**Reading:** after the re-run, Parakeet v3 and Whisper turbo are still about level on long-form (12.6 vs 12.8). The open
models that clearly beat them on long-form are Cohere 2.0 and Nano (Cohere subtopic) and **parakeet-ft-v1**, a v3
fine-tune that targets the "skipped passages" failure in long recordings (see `new-entrants.md`). Parakeet v2,
Granite and Qwen3-ASR long-form numbers after the re-run: not found.

## Sources

- [Leaderboard Space `init.py` (version registry and changelog)](https://huggingface.co/spaces/hf-audio/open_asr_leaderboard/raw/main/init.py): primary; versions 1.12.3 to 1.18.1. Read 2026-12-08.
- [Cohere Transcribe 2 blog](https://cohere.com/blog/transcribe-2), 2026-12-07: 7-pub averages for Cohere and other models under 1 B; Cohere's own 6-set long-form.
- [Fluid Speech Pro card](https://huggingface.co/FluidVoice-Labs/fluid-speech-pro), Nov 2026: per-set leaderboard table for 9 open models.
- [nemotron-labs-unified-asr-0.6b card](https://huggingface.co/nvidia/nemotron-labs-unified-asr-0.6b), released 2026-10-27.
- [parakeet-ft-v1 card](https://huggingface.co/freetranscribe/parakeet-ft-v1): long-form rank and v3 re-run numbers.
- [Metarix](https://metarix.io/cohere-transcribe-2-benchmarks), [Voice AI Space](https://www.voiceaispace.com/articles/cohere-transcribe-2-open-weight-speech-to-text), [claudegpt.si](https://claudegpt.si/news/cohere-transcribe-vs-whisper-parakeet): secondary reads of the live board around 2026-12-07; treat their numbers as unverified.
