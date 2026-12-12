# New entrants since October 2026: candidate verdicts

Researched 2026-12-08. One paragraph per candidate that meets the hard requirements or comes close. The hard
requirements are word start/end in absolute seconds, punctuation and casing, a 1-hour meeting in one job, a license
that allows free redistribution, and Apple Silicon / macOS 15+ in a hardened-runtime XPC. The baseline on Biscotti's
16 meetings is Whisper large-v3-turbo 9.3 % and Apple 9.9 % WER. Leaderboard numbers are in `leaderboard-changes.md`
and FluidAudio code facts are in `fluidaudio-families.md`.

## Runs in FluidAudio v0.18.6

### nvidia/nemotron-labs-unified-asr-0.6b: **shortlist** (benchmark before committing)

NVIDIA released it on 2026-10-27 under **OpenMDW-1.1**, a permissive Linux Foundation license whose only condition is
keeping the license and notices. It is a 0.6 B RNNT model whose encoder was initialized from parakeet-tdt-0.6b-v3. It
covers 25 European languages with punctuation and capitalization, and supports `target_lang=auto`.
[NVIDIA's card](https://huggingface.co/nvidia/nemotron-labs-unified-asr-0.6b) reports offline results of **AMI-C 7.91**
(v3 9.42, v2 9.09), Earnings22 6.96 (v3 5.85, v2 6.76), and a 7-set mean of 4.68 vs v3 at 4.93. My recomputation of v3
from leaderboard numbers matches NVIDIA's (4.94), so the harness is credible. The model is not on the leaderboard,
however, and all numbers are self-reported. FluidAudio added it in #1071 (2026-10-28) through `UnifiedAsrManager` with
`transcribeWithTimings`, so it has word timings today. **Caveats:** the timings are RNNT emission times with approximate
ends, not TDT durations; offline decoding uses fixed 15 s windows; the fp16 encoder download is about 1.1 GB (int8 about
570 MB loses accuracy on French); and there are no meeting-length or Mac meeting results. The only third-party meeting
data point is for its English sibling, Parakeet Unified EN, via FluidAudio on
[typeme.it](https://typeme.it/models) (11.32 % on 12 meeting tracks, vs 10.90 % for the same model under
transcribe.cpp). **Why shortlist:** among new models, it is the only one that FluidAudio runs today, gives word timings,
has a permissive license, and claims a large AMI gain over Parakeet v2/v3 (about 1.2 to 1.5 points). It should go
through Biscotti's 16-meeting harness alongside Parakeet and Cohere, and the word-end quality should be checked against
SpeakerKit splits.

### FluidVoice-Labs/fluid-speech-pro: **watch** (hand to the Parakeet subtopic)

This is a Parakeet v3/Ultra fine-tune with one extra block, licensed CC-BY-4.0. The Core ML repo is
`FluidVoice-Labs/fluid-speech-pro-coreml` (652 MB, int8). It loads in upstream FluidAudio through
`AsrModels.loadLocal(...version: .v3)`. A dedicated `.fluidParakeetPro` case exists only in the altic-dev fork, not
upstream. It is on the leaderboard (added 13-11) at **AMI-C 7.55**, Earnings22 5.42 and 7-pub 5.43 with beam 4 decoding.
FluidAudio's default is greedy, so the gain may be smaller there. It is a TDT model, so it keeps the TDT word durations.
On the other hand, [typeme.it](https://typeme.it/models) measured it slightly **worse** than Parakeet Ultra on 12 meeting
tracks (12.98 % vs 12.65 %). This is a Parakeet-family decision.

### freetranscribe/parakeet-ft-v1: **watch** (hand to the Parakeet subtopic)

A Parakeet v3 fine-tune, CC-BY-4.0, aimed at long recordings. Its
[card](https://huggingface.co/freetranscribe/parakeet-ft-v1) reports that skipped passages fell from 87 to 3 and that
long-form WER is **9.81** vs v3 at 12.54 to 12.60. As of 2026-10-26 it was "first among models with open weights" on
the long-form tab. The card also says it is worse than v3 on short meeting clips. There is no Core ML build, but it has
the same architecture as v3, so FluidAudio's conversion path should apply. This matters to Biscotti only if long-meeting
dropouts show up in the Parakeet evaluation.

### Orukeet: **exclude**

A Parakeet v3 adaptation that FluidAudio documents (`Documentation/Orukeet.md`) as local-only: the user compiles it and
loads it with `loadLocal(... .v3)`. The final adaptation step used **LibriSpeech test-other**, which is test-set
contamination. There is no meeting data. The license is unclear: FluidAudio says "CC BY-SA 4.0" and oruk.ai says Apache-2.0.

### NVIDIA Nemotron 3.5 Transcribe 30B-A4B (and FluidAudio's "Lite"): **exclude**

Released 2026-10-28 under OpenMDW-1.1. On the leaderboard: AMI-C 7.78, 7-pub 5.51, long-form 10.98. Word timestamps
come from a CTC adapter. It is about 30 B total parameters (about 4 B active), so it cannot run on device. FluidAudio's
`NemotronTranscribeLiteManager` uses only the 600M encoder plus the CTC head. It scored **26.4 % WER** on a 49.5-minute
AMI meeting and gives word start times only.

### Other FluidAudio families: **exclude**

Canary-1b-v2 (no timestamps, AMI 13.03), SenseVoiceSmall (no timings, weaker English), LFM3-Audio-2B (text only;
revenue-threshold license; 2.5 GB plus a 5.3 GB cache), Nemotron streaming EN and multilingual (streaming models, weaker
overall), Paraformer (Chinese only). Qwen3-ASR was not re-added: typeme.it measured Qwen3-ASR 0.6B on FluidAudio 0.15.2
at 40.67 % on meetings before it was removed, and its timestamps need a separate aligner anyway. See
`fluidaudio-families.md`.

## Strong models that run only outside FluidAudio (one line each)

- **Reson8 Rumble-2-Flash** (0.5 B, Apache-2.0, Qwen3-ASR architecture, 7-pub 6.08): an MLX port exists, no native word timestamps. Exclude.
- **Banafo Kroko-ASR-XL-EN-Offline** (148 M Zipformer RNN-T, AMI-C 7.68 self-run, sherpa-onnx / audio.cpp): the Kroko Community License 2.1 is free only below US$1 M group revenue, gated, and needs in-app acceptance. Exclude on license.
- **oruk/oruk-fourier-2b** (AMI-C 6.73): CC BY-NC 4.0. Exclude.
- **oruk/orukqwen-asr-1.7b-v2** (Apache-2.0, AMI-C 7.68 self-run): Qwen3 architecture, needs a separate aligner. Exclude.
- **Musci-ASR** (2 B Qwen-based, AMI-C 6.53): no runtime for Mac apps, no native timestamps. Exclude.
- **IBM granite-speech-4.1-2b-plus**: updated 2026-10-21 with LLM-generated word timestamps (AAS 98.54). Not in FluidAudio, no PR. Watch only if FluidAudio picks it up.
- **Mistral Voxtral Mini/Small Transcribe 3** (on the board from 01-12): I found API listings only, no open weights. Exclude.
- **ishiki-asr-1.0**: a 13 B ensemble. Exclude.
- **Phonon ASR / Phonon-2.5** (Infatoshi / FermionResearch, CC-BY-SA, Parakeet LoRA) and **Bark 3.0 Pro/Plus**: both in FluidAudio as Parakeet versions, and both worse on meetings on typeme.it. Parakeet subtopic.

## Checked, nothing new

- **Kyutai:** no STT release after the 2025 `stt-1b-en_fr` / `stt-2.6b-en` models; not in FluidAudio.
- **Moonshine:** the latest is v2 (Feb 2026), which has no word timestamps; not in FluidAudio.
- **NVIDIA:** besides Nemotron 3.5 Transcribe (30 B) and Nemotron Unified 0.6 B (plus the English Parakeet Unified,
  Parakeet subtopic), I found no new open ASR release since October.

## Sources

- [nvidia/nemotron-labs-unified-asr-0.6b](https://huggingface.co/nvidia/nemotron-labs-unified-asr-0.6b), 2026-10-27.
- [FluidInference/nemotron-labs-unified-asr-0.6b-coreml](https://huggingface.co/FluidInference/nemotron-labs-unified-asr-0.6b-coreml).
- [FluidVoice-Labs/fluid-speech-pro](https://huggingface.co/FluidVoice-Labs/fluid-speech-pro), Nov 2026.
- [freetranscribe/parakeet-ft-v1](https://huggingface.co/freetranscribe/parakeet-ft-v1), Oct 2026.
- [nvidia/NVIDIA-Nemotron-3.5-Transcribe-30B-A4B](https://huggingface.co/nvidia/NVIDIA-Nemotron-3.5-Transcribe-30B-A4B), 2026-10-28.
- [Banafo/Kroko-ASR-XL-EN-Offline](https://huggingface.co/Banafo/Kroko-ASR-XL-EN-Offline), [oruk/oruk-fourier-2b](https://huggingface.co/oruk/oruk-fourier-2b), [oruk/orukqwen-asr-1.7b-v2](https://huggingface.co/oruk/orukqwen-asr-1.7b-v2), Nov 2026.
- [typeme.it/models](https://typeme.it/models), updated 2026-11-30: 12 meeting tracks plus 50 dictations on an M4. These are ad hoc evaluations written with AI tools, a single source, and only indicative.
- FluidAudio v0.18.6 source and history (see `fluidaudio-families.md`).
