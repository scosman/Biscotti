# Research Summary: Wider model landscape (Dec 2026)

Researched 2026-12-08. Scope: open STT models that are new or improved since the 21-10-2026 leaderboard snapshot, that
FluidAudio v0.18.6 runs today (or has announced), and that could beat Parakeet or Cohere Transcribe 2.0 for English-first
meeting transcription with word timestamps. Parakeet variants and Cohere are covered in their own subtopics.

## Bottom Line

Only one new model passes every hard requirement and might beat Parakeet on meetings: **NVIDIA
nemotron-labs-unified-asr-0.6b**, which ships in FluidAudio v0.18.6 (#1071). It has a permissive OpenMDW-1.1 license, a
1.1 GB fp16 Core ML build and token timings. NVIDIA self-reports AMI-C 7.91 vs Parakeet v3 9.42 and v2 9.09.
**Shortlist it for Biscotti's 16-meeting harness.** Its word end times are RNNT emission estimates rather than TDT
durations, and nobody has published meeting results for it on a Mac. Every other new model is either a Parakeet
derivative (handed to that subtopic), lacks word timestamps in FluidAudio, fails the license test, or is too large.

## Key Findings

- **Leaderboard changes since 21-10:** the current version is "07-12-2026" v1.18.1. LibriSpeech was dropped from the
  default average on 02-11, and long-form was re-run on H200 with a new normalizer on 26-10, so October long-form numbers
  are not comparable to today's ([init.py](https://huggingface.co/spaces/hf-audio/open_asr_leaderboard/raw/main/init.py)).
  On long-form, Parakeet v3 now reads **12.60** and Whisper turbo 12.82 (secondary sources). → `leaderboard-changes.md`
- **New open entries that beat Parakeet v2/v3 on AMI-C (9.09/9.42):** Cohere 2.0 6.52, Musci-ASR 6.53,
  oruk-fourier-2b 6.73 (NC license), Fluid Speech Pro 7.55, Kroko XL 7.68 (revenue-capped license), orukqwen 7.68,
  Nemotron 3.5 Transcribe 30B 7.78, and (not on the board, self-reported) Nemotron Unified 7.91.
- **FluidAudio additions since v0.17.7:** Nemotron Unified (#1071), Nemotron 3.5 Transcribe Lite (#1069), LFM3-Audio
  (#1076), Bark 3.0 (#1054), Phonon-2.5 (#1075), Cohere 2.0/Nano (#1234). An open PR #1240 (2026-12-08) adds a host-side
  word-timestamp aligner for Cohere 2.0 (Cohere subtopic). → `fluidaudio-families.md`
- **Qwen3-ASR has not been re-added.** It was removed on 2026-06-09 (#676), and there is no branch or PR for it. There is
  also nothing for Granite, Kroko, Moonshine, Voxtral or Kyutai.
- **Timestamps decide most verdicts.** Canary (`String` only; "emits no per-frame timestamps"), SenseVoice, and
  LFM3-Audio give no timings. Nemotron Transcribe Lite gives start times only and scored 26.4 % WER on an AMI meeting.
  `UnifiedAsrManager` gives start and end, but the end is "emission times rather than forced-alignment boundaries".
- **Verdicts:** → `new-entrants.md`

  | Candidate | Verdict |
  |---|---|
  | nemotron-labs-unified-asr-0.6b (FluidAudio `UnifiedAsrManager`) | **shortlist** |
  | Fluid Speech Pro (Parakeet fine-tune, CC-BY-4.0, AMI 7.55 beam 4) | watch → Parakeet subtopic |
  | parakeet-ft-v1 (v3 fine-tune, long-form 9.81, fixes long-recording skips; no Core ML yet) | watch → Parakeet subtopic |
  | Orukeet | exclude (test-set contamination, license unclear, local-only) |
  | Nemotron 3.5 Transcribe 30B / Lite | exclude (too large / 26.4 % WER, start-only) |
  | Canary-1b-v2, SenseVoice, LFM3-Audio, Nemotron streaming EN/multilingual, Paraformer, Qwen3-ASR | exclude |
  | Off-FluidAudio: Rumble-2-Flash, Kroko XL, oruk-fourier, orukqwen, Musci, Voxtral 3, ishiki | exclude (no runtime, license, or timestamps) |
  | Granite 4.1-2b-plus (LLM timestamps) | watch only if FluidAudio adds it |

- **No new releases** from Kyutai (still the 2025 models) or Moonshine (v2, Feb 2026, no word timestamps). NVIDIA's only
  new open ASR models are Nemotron 3.5 Transcribe and the Unified 0.6B models.

## Details

- `leaderboard-changes.md`: methodology changes by version, new and removed entries, per-set numbers with sources,
  the cross-check of NVIDIA's numbers, and the long-form tab after the re-run.
- `fluidaudio-families.md`: what FluidAudio v0.18.6 added since October, the timing output of each manager, the
  `UnifiedAsrManager` window and timing internals and what they mean for SpeakerKit splits, and the Qwen3 removal.
- `new-entrants.md`: one paragraph per candidate with its verdict, one-liners for models outside FluidAudio, and the
  Kyutai/Moonshine/NVIDIA checks.

## Open Questions / Gaps

- **The leaderboard result CSVs are gated** (HTTP 401 at the pinned revisions), so numbers for new entries come from
  model cards and articles, not from the board's data files. Long-form numbers for Parakeet v2, Granite and Qwen3 after
  the re-run were not found. VoiceCodeBench values (added 26-11) could not be read.
- **Nemotron Unified is not on the leaderboard.** Its AMI 7.91 is NVIDIA's own number; my cross-check only shows the
  harness reproduces v3.
- **No Mac meeting data for Nemotron Unified.** Its accuracy under FluidAudio's fixed 15 s windows, its speed on 1-hour
  audio, and whether its approximate word ends hurt SpeakerKit alignment and the 0.15 s gap split are all unknown. The
  16-meeting harness needs to answer these.
- **typeme.it** is the only independent meeting-WER source (12 tracks, AI-written ad hoc evaluations). Treat it as
  indicative only.
- Voxtral Transcribe 3: no open weights found, but I did not confirm they don't exist.

## Sources

- [Open ASR Leaderboard `init.py`](https://huggingface.co/spaces/hf-audio/open_asr_leaderboard/raw/main/init.py): version changelog up to v1.18.1 (07-12-2026). Primary.
- FluidAudio v0.18.6 source and git history (tag `c95fd7a2`, 2026-12-08), incl. `Documentation/Models.md`, `Documentation/ASR/*.md`, `UnifiedAsrManager.swift`, `CanaryKeywordBooster.swift`. Primary.
- [FluidAudio issue #49](https://github.com/FluidInference/FluidAudio/issues/49): model-request policy.
- [nvidia/nemotron-labs-unified-asr-0.6b](https://huggingface.co/nvidia/nemotron-labs-unified-asr-0.6b) (2026-10-27) and its [Core ML build](https://huggingface.co/FluidInference/nemotron-labs-unified-asr-0.6b-coreml).
- [FluidVoice-Labs/fluid-speech-pro](https://huggingface.co/FluidVoice-Labs/fluid-speech-pro) (Nov 2026): includes a per-set leaderboard table.
- [freetranscribe/parakeet-ft-v1](https://huggingface.co/freetranscribe/parakeet-ft-v1) (Oct 2026).
- [nvidia/NVIDIA-Nemotron-3.5-Transcribe-30B-A4B](https://huggingface.co/nvidia/NVIDIA-Nemotron-3.5-Transcribe-30B-A4B) (2026-10-28).
- [Cohere Transcribe 2 blog](https://cohere.com/blog/transcribe-2) (2026-12-07).
- [Metarix](https://metarix.io/cohere-transcribe-2-benchmarks), [Voice AI Space](https://www.voiceaispace.com/articles/cohere-transcribe-2-open-weight-speech-to-text), [claudegpt.si](https://claudegpt.si/news/cohere-transcribe-vs-whisper-parakeet): secondary reads of the board, around 2026-12-07.
- [typeme.it/models](https://typeme.it/models) (updated 2026-11-30): independent on-device meeting WER.
- Model cards for Kroko-ASR-XL-EN-Offline, oruk-fourier-2b and orukqwen-asr-1.7b-v2 (Nov 2026).
