# Parakeet Family: Accuracy on Meetings and Long-Form Audio

Researched 2026-12-08. Every number is labelled with its source, runtime and date. **Numbers from different sources are not comparable to each other.** They use different references, normalizers and segmentations. Compare rows only *within* one table.

Summary of the evidence: on meeting-style and long-form audio, **Ultra beats v3 everywhere it has been measured**. The margins are small on clean audio (0.3–1 point) and large with a competing talker. v2 loses to v3 on long-form audio in FluidAudio, even though it wins slightly on short-form AMI. Unified and Bark fail on output quality (punctuation), not on WER.

---

## 1. Open ASR Leaderboard (short-form, segmented utterances, GPU, PyTorch runtimes)

**Source:** `english_short_latest.csv` from [hf-audio/open-asr-leaderboard-results](https://huggingface.co/datasets/hf-audio/open-asr-leaderboard-results), fetched 2026-12-08 via the `main` raw URL.

**Caveat:** this copy still lists FermionResearch/Phonon-2, which the leaderboard's changelog says was removed on 20-11-2026. It does not list moondream/parakeet-ultra, which was added on 26-11-2026. So the copy I got predates 20-11-2026, probably a cache. I could not fetch the pinned current revision (`d63c0f49…`, version "07-12-2026"): HF dataset downloads return 401 to the fetch tools, and huggingface.co is blocked from the shell in this session.

WER ignores punctuation and casing.

| Model | AMI-Cleaned | Earnings22-Cleaned-AA-chunked | LS clean | LS other | AMI (raw) |
|---|---:|---:|---:|---:|---:|
| nvidia/parakeet-tdt-0.6b-v2 | **9.09** | 6.76 | 1.28 | 2.73 | 10.40 |
| nvidia/parakeet-tdt-0.6b-v3 | 9.42 | **5.85** | 1.52 | 3.13 | 10.58 |
| FermionResearch/Phonon-2 | 9.32 | 6.96 | 1.73 | 3.92 | — |
| openai/whisper-large-v3-turbo (Biscotti's current model) | 13.88 | 8.09 | 2.13 | 3.71 | 15.16 |

- Unchanged from the October snapshot for v2 and v3 (9.09 / 9.42).
- Not on the leaderboard in this copy: Ultra (added 26-11-2026, row not retrieved), Unified, Bark, Phonon-2.5, Redux.
- **Long-form tab:** I could not fetch `longform_latest.csv` (401). The October snapshot had v3 avg 10.72 and v2 11.18 ([model-landscape.md](../../../../../research/stt-engine-swap/stt-models-and-paywall/model-landscape.md)). The `init.py` changelog shows the long-form file was updated since (Cohere 2.0 added 07-12-2026). I found no sign that Ultra was added to the long-form tab.

## 2. Self-reported model cards (Open ASR pipeline, GPU)

**Ultra** ([moondream/parakeet-ultra card](https://huggingface.co/moondream/parakeet-ultra), 2026-09-22). This is the card's own run of both models through the leaderboard's scoring code. Note the card's AMI is the *uncleaned* set, so it does not match the table above.

| Set | v3 | Ultra |
|---|---:|---:|
| AMI | 10.86 | **9.77** |
| Earnings-22 | 10.75 | **9.76** |
| AMI (cleaned, AA style) | 9.52 | **8.48** |
| Earnings-22, 30 s chunks joined per call | 5.90 | **5.78** |
| Background noise, 9 MUSAN conditions (avg) | 6.72 | **5.82** |
| TED-LIUM 3, 11 full talks of 10–20 min (long-form) | 2.71 | **1.94** |
| 7 English sets avg | 6.26 | **5.80** |

Caveat: Ultra's long-form number comes from moondream's Photon runtime, which "cut[s] recordings at pauses into segments of at most 30 seconds" using a VAD head built into the weights. FluidAudio does not use that head: its Core ML export is a fixed 15 s window with its own energy-based chunker. So the TED-LIUM gain does not transfer directly.

**Phonon-2** (as quoted in the Bark 3.0 card's comparison table, "The leaderboard's published row, as of 9 October 2026"): AMI 9.32, Earnings-22 6.96. [Phonon2.md](https://github.com/FluidInference/FluidAudio/blob/v0.18.6/Documentation/ASR/Phonon2.md) says the card "wins against v3 on AMI meetings and VoxPopuli, which we have not measured".

**Bark 3.0** ([card](https://huggingface.co/LoyalAI/Underdog-Bark-3.0)): AMI 7.82, Earnings-22 7.05. The Bark rows "use [the leaderboard's] scoring code and are not on the leaderboard yet". See §4 for why this flatters Bark.

**Unified EN** ([nvidia card](https://huggingface.co/nvidia/parakeet-unified-en-0.6b) model-index): AMI (ihm) 10.14, Earnings-22 11.16 offline. Not on the leaderboard.

## 3. FluidAudio's own long-form numbers (Core ML on the ANE, M5 Pro)

### 3a. 1-hour Earnings-22 concatenation (`earnings22_top4_1h.wav`, four calls)

The reference is "the concatenated Earnings-22 chunk transcripts". The table is unchanged in [Benchmarks.md](https://github.com/FluidInference/FluidAudio/blob/v0.18.6/Documentation/Benchmarks.md) v0.18.6.

| Model | WER | RTFx |
|---|---:|---:|
| v3 | 16.5 % | 335× |
| **Ultra** | **13.5 %** | 457× |
| Phonon-2 (single-shape encoder) | 17.2 % | 480× |
| Phonon-2 (ladder + pause-cut, v0.18.0+) | 16.68 % | 649× |
| Bark 3.0 / Clean | not published | 558× / 514× |

These rows were **not re-measured after the v0.18.x seam fixes** (#1056, #1061, #1111). The only post-fix 1-hour number is Phonon-2's: #1061's commit text says "1-hour file: 5.53 s vs 5.79 s, WER 16.68 vs 16.59 %" for the short-window probe change. So the v3 and Ultra figures may be slightly stale in either direction.

### 3b. New since October: Earnings-22 "subset10" (10 calls, 11.1 h, Rev verbatim references)

From [LongTranscription.md](https://github.com/FluidInference/FluidAudio/blob/v0.18.6/Documentation/ASR/LongTranscription.md) "Choosing between mel-context and v3 no-mel", "Measured on 2026-11-01 (`main` b20d2098, v3 defaults otherwise, macOS 27)". v3 only:

| Audio | v3 no-mel (default) | v3 `--mel-context` |
|---|---:|---:|
| Earnings-22 subset10: 10 English calls, 11.1 h | 13.09 % | **12.72 %** |
| FLEURS long-form, 25 languages pooled | **16.35 %** | 17.45 % |

The doc adds: "For English conversational or interview recordings (calls, meetings, talks), set `ASRConfig(melChunkContext: true)` or pass `--mel-context`." This is a v3 measurement. Nobody has published the same A/B for Ultra. Inference: Ultra has the same architecture and chunker, so the same direction is plausible but unverified. The STTLab run should try both settings, since it is one config flag.

FluidAudio still publishes **no ASR WER on AMI** or any other meeting corpus. AMI appears only in its diarization benchmarks.

## 4. Independent measurements

### 4a. MimicScribe ASR bake-off: full-length meetings, the closest match to Biscotti's use

Source: [MimicScribe/benchmarks asr-bakeoff/RESULTS.md](https://github.com/MimicScribe/benchmarks/blob/main/asr-bakeoff/RESULTS.md), measured 2026-09-01 to 2026-09-28, with later updates.

- **Corpus:** 16 **full AMI meetings** (headset mixdown, one channel) plus 11 full Earnings-21 calls. 27 files, 18.8 h, 178,703 reference words.
- **Runtime:** "FluidAudio batch" rows are FluidAudio's batch runner. The Nemotron section says the other Swift arms pin "the v0.15.6-based fork". So they **predate** most of the seam work in v0.16–v0.18.
- **Reading the levels:** the authors warn: "These error rates are comparisons, not scores … the *differences* between the arms below are meaningful and the *levels* are not". Crosstalk in AMI interleaves words.

Verbatim basis, 27 files pooled:

| Arm | Error rate | Deletions | AMI | Earnings-21 |
|---|---:|---:|---:|---:|
| Parakeet v3 int8-v2, FluidAudio batch | 16.37 % | 15,671 | 25.57 % | 8.71 % |
| Parakeet v3 stock int8, FluidAudio batch | 16.75 % | 16,621 | — | — |
| Parakeet v3, NVIDIA NeMo | 16.93 % | 18,260 | 24.74 % | 10.43 % |
| **Parakeet v2, FluidAudio batch** | **19.50 %** | 23,224 | 27.63 % | 12.72 % |
| Parakeet v2, NVIDIA NeMo | 20.22 % | 25,895 | 28.49 % | 13.33 % |
| **Parakeet Unified 0.6B, streaming (FluidAudio)** | **19.15 %** | 25,052 | 25.69 % | 13.71 % |

Quotes:

- On v2: "**v2 is worse than v3 by 3.29 points through NVIDIA's own runtime and by 3.12 points through FluidAudio** … both runtimes attribute the whole of it to deletion". They name a confound: FluidAudio chunks v2 differently (fixed stride and mel context, vs v3's silence-aligned starts), and "Both asymmetries bias against v2". But two runtimes agree on the direction.
- On FluidAudio vs NeMo: "FluidAudio is slightly better than NeMo for both versions — v3 by 0.56 points, v2 by 0.72".
- On the int8-v2 encoder: "The rebuilt encoder is worth 0.38 points over the stock file, again all deletions."
- On Unified: "Streaming is not what costs it." An offline control on 2 files landed "within 0.6 points of the stream". Also: "Like Cohere, it writes a tidier transcript than was spoken: filled pauses, repeated words and false starts are left out, and in back-and-forth conversation long stretches go unpunctuated."

**Ultra vs v3, same MimicScribe pipeline, content basis** (fillers and casual forms folded, numbers excluded). Note that the Ultra row is their production pipeline, not FluidAudio batch:

| Arm | Error rate | Deletions | AMI | Earnings-21 |
|---|---:|---:|---:|---:|
| **Parakeet Ultra, pipeline** | **13.63 %** | **10,262** | **20.68 %** | **7.65 %** |
| Parakeet v3 int8-v2, pipeline (same build) | 14.14 % | 11,148 | 21.72 % | 7.72 % |
| Parakeet v3 stock int8, FluidAudio batch | 15.54 % | 14,260 | 24.48 % | 7.97 % |
| Parakeet v2, FluidAudio batch | 16.48 % | 17,201 | 24.26 % | 9.89 % |
| Parakeet Unified, streaming | 16.77 % | 19,698 | 23.85 % | 10.77 % |

- "Ultra is better than v3 through the same pipeline on 22 of the 27 files, worse on 4 and level on 1, and the gain is deletions: 886 fewer reference words dropped".
- On the verbatim basis the two are level (15.58 % Ultra vs 15.36 % v3), because "Ultra writes fewer filled pauses … it leaves out 728 more "uh"s than v3" and expands casual forms.
- **Costs measured for Ultra:** sentence-end "precision 77.0% against 74.7%, recall 82.8% against 88.1%, and sentence ends at a speaker change 86.0% against 90.0% for v3 on the same build". Also 0.4 points fewer intact numbers.
- **Verdict:** "Verdict: the replacement." MimicScribe moved its product from v3 to Ultra on 2026-09-27, and later to its own Ultra fine-tune.

Deletions on overlapped speech, from their live page (Ultra-based pipeline): "Deletion rate within overlapped speech 39.0%" vs "3.2%" on clean speech, with about 30 % of AMI words overlapped. Their Nemotron section gives the FluidAudio v3 batch comparator at "5.0%" clean / "45.1%" overlapped deletion, and Unified at "6.3% and 53.8%".

### 4b. TypeWhisper benchmark: FluidAudio 0.17.5 runtime, short clips, plus a "second voice" test

Sources: [TypeWhisper PR #6](https://github.com/TypeWhisper/typewhisper-benchmark/pull/6) and [PR #7](https://github.com/TypeWhisper/typewhisper-benchmark/pull/7), 2026-10-21, M5 Pro. Setup: `ASRConfig(melChunkContext: true)`, no language hint. These are mostly single-window clips, so they say little about seams.

400 random clips from each Open ASR English set (run outside the repo, same FluidAudio worker):

| Model | AMI | Earnings-22 | 7-set avg | "Second voice" (FLEURS-en + a LibriSpeech talker 5 dB quieter) |
|---|---:|---:|---:|---:|
| **Parakeet Ultra** | 7.57 | **8.91** | 5.37 | **11.7 %** |
| Parakeet TDT v2 | 7.48 | 10.37 | 5.52 | not run |
| Parakeet TDT v3 | 7.72 | 9.38 | 5.64 | **45.2 %** |
| Fluid Speech Mini (FluidVoice-Labs, v3 fine-tune; not an `AsrModelVersion`) | 7.33 | 8.85 | 5.23 | 11.0 % |
| Bark 3.0 (Core ML) | 5.86 | 9.54 | 5.46 | 18.6 % |

- "With a second speaker in the background, Parakeet v3, TypeWhisper's default, scores above 50% WER on 164 of 400 clips. In the clips I checked, it was transcribing the other voice. Ultra … holds up as well as the new models." This matters for meetings with side talk or a quieter remote participant.
- Formatted WER (case and punctuation kept) on 400 real Common Voice speakers: Ultra 8.76 %, v3 9.21 %, v2 9.38 %, Bark 13.48–15.31 %. Clips with "No capitals, no punctuation": 0 % for all Parakeet models, 6.0–13.8 % for Bark.
- After this benchmark, TypeWhisper's PR #1675 is titled "Make Parakeet Ultra the default Parakeet model" (referenced on PR #6's timeline).

### 4c. Other third-party data points (weaker)

- **presspeech** [PR #59](https://github.com/rcourtman/presspeech/pull/59), via search summary only: FluidAudio 0.17.7, Ultra vs v3 on long-form clips. German 12 clips: 4.00 % vs 5.30 %. English 4 clips: 2.56 % both. Too small to weigh much. I did not read the PR body directly.

## 5. What this means for the pick

- **Meeting audio (AMI, independent):** Ultra beats v3 on full meetings in the MimicScribe pipeline (−1.0 point on AMI, content basis) and on 400 AMI clips through FluidAudio (7.57 vs 7.72). Short-form, v2 is level with or slightly better than both. On full-length audio in FluidAudio, v2 is clearly worse.
- **Long-form (FluidAudio's own):** Ultra 13.5 % vs v3 16.5 % on the 1-hour file. That is the largest Ultra lead anywhere. It is also the only long-form number for Ultra in FluidAudio.
- **Crosstalk:** the background-voice result (11.7 % vs 45.2 %) is the strongest single reason to prefer Ultra over v3 for meetings.
- **The gap is in deletions, the error class Biscotti's users notice.** In every source, Ultra's edge over v3 is fewer dropped words.

No independent source has measured Ultra through **FluidAudio v0.18.x's** batch path on full-length meetings. That is the STTLab run's job.
