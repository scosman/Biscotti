# FluidAudio v0.18.6: non-Parakeet, non-Cohere model families

Researched 2026-12-08 from a shallow clone of `FluidInference/FluidAudio` at tag **v0.18.6** (commit `c95fd7a2`,
2026-12-08) and a history clone (`git log`, fetched pull refs). The GitHub API was not available. Parakeet variants and
Cohere belong to their own subtopics, and this doc only touches them where a new family shares their code path.

## What changed since October (v0.17.7, about 2026-10-07)

There are 171 commits between v0.17.7 and v0.18.6. The new model families and variants they added:

| PR | Date | Addition | Relevant here? |
|---|---|---|---|
| #1054 | 2026-10-28 | Bark 3.0 / Bark 3.0 Clean (`AsrModelVersion.bark3`, `.bark3Clean`) | Parakeet subtopic |
| #1069 | 2026-10-28 | Nemotron 3.5 Transcribe **Lite** (`NemotronTranscribeLiteManager`) | yes |
| #1071 | 2026-10-28 | **Nemotron Unified ASR 0.6B** (`UnifiedConfig(family: .nemotronMultilingual(...))`) | **yes, the main finding** |
| #1076 | 2026-10-29 | LFM3-Audio-2B (`LFM3AudioManager`) | yes |
| #1075 | 2026-10-30 | Phonon-2.5 (`AsrModelVersion.phonon25`) | Parakeet subtopic |
| #1234 | 2026-12-07 | Cohere Transcribe 2.0 / Nano | Cohere subtopic |
| open #1240 | 2026-12-08 | "feat(asr/cohere): add host-side word timestamp aligner for Transcribe 2.0 (#1237)" | Cohere subtopic (one-line note) |

**Qwen3-ASR has not come back.** It was added in Feb 2026 (#281) and removed by
`chore(asr): remove experimental Qwen3 ASR backend (#676)` on 2026-06-09. There is no later commit, branch or pull ref
that re-adds it. `Documentation/Models.md` lists `Qwen3-ForcedAligner` under "Evaluated, not supported".

I found no PRs, branches or doc mentions for Granite, Kroko, Moonshine, Voxtral or Kyutai.

**Model-request policy (issue #49):** "We don't plan on supporting language models in the near term", and requested
models should be under 1 B parameters with more than 1,000 monthly downloads. In practice two 2 B models (LFM3-Audio,
Cohere 2.0) were added anyway, so the policy is loose.

## Per-family timestamp support and verdict

Biscotti's hard requirement is word start **and end** in absolute seconds (SpeakerKit alignment plus the 0.15 s
word-gap split). FluidAudio's output types decide most verdicts:

| Family / manager | English model | Output | Word timing | Verdict |
|---|---|---|---|---|
| `UnifiedAsrManager` with `.nemotronMultilingual(.en / .auto)` | nemotron-labs-unified-asr-0.6b | `TranscriptionWithTimings(text:tokenTimings:)` | token start/end; **end is approximate** (see below) | **shortlist** (see `new-entrants.md`) |
| `UnifiedAsrManager` with the Parakeet Unified EN family | parakeet-unified-en-0.6b | same | same | Parakeet subtopic |
| `StreamingNemotronAsrManager` | nemotron-speech-streaming-en-0.6b | `finishWithTokenTimings` | token timings | exclude (streaming model; weaker on Earnings than v2/v3) |
| `StreamingNemotronMultilingualAsrManager` | Nemotron 3.5 ASR streaming multilingual | `finishWithTokenTimings` | token timings | exclude (AMI 13.43; punctuation thins at small chunks, #687) |
| `NemotronTranscribeLiteManager` | 600M encoder + CTC head taken from Nemotron 3.5 Transcribe 30B | `NemotronTranscribeLiteWord { text, start, speaker }` | **start only**, 40 ms grid | exclude (26.4 % WER on AMI EN2002c) |
| `CanaryManager` (beta) | canary-1b-v2 | `String` | **none**: "Canary decodes autoregressively and emits no per-frame timestamps" (`CanaryKeywordBooster.swift`) | exclude |
| `SenseVoiceManager` | SenseVoiceSmall | text | none exposed | exclude |
| `LFM3AudioManager` | LFM3-Audio-2B | text | none | exclude |
| `ParaformerManager` | Paraformer | text + token timestamps | yes | exclude (Chinese only) |
| (removed) | Qwen3-ASR | — | — | exclude (not in v0.18.6) |

### `UnifiedAsrManager` details (applies to Nemotron Unified)

From `Sources/FluidAudio/ASR/Parakeet/Unified/UnifiedAsrManager.swift`:

- Offline decoding uses **fixed 15 s windows with 2 s overlap**. A code comment says silence-aligned window starts were
  tried and cost about 1 WER point on Earnings-22 long-form, so fixed windows were kept.
- `transcribeWithTimings(_:)` returns `[TokenTiming]`. The timing builder says: "RNNT tokens have no intrinsic duration
  — back-fill the previous token's end to this token's start", and "These are emission times rather than
  forced-alignment boundaries". Each token gets a provisional one-frame (80 ms) end, clamped to the next token's start.
  - **Effect on Biscotti:** start times are usable. End times are close to the next token's start, so words run into
    each other and the gap before a pause is attributed to the previous word's end only up to 80 ms. The 0.15 s word-gap
    split would see the pause, but at the next word's start rather than at the real end of the previous word. Splits at
    speaker changes could land slightly late. This is better than start-only output (Nemotron Lite), but it is not the
    TDT duration head that Parakeet TDT v2/v3 provide.
- `configureVocabularyBoosting` is available (decode-time bias), which is relevant to Biscotti's custom vocabulary.
- `Unified/benchmark.md`: Parakeet Unified batch gets 2.16 % average WER on LibriSpeech-clean vs TDT v3 at 2.6 %
  (FluidAudio's own run). There is no Nemotron Unified meeting benchmark in the repo.

### Nemotron Unified packaging (from PR #1071 and the Core ML repo card)

- Core ML repo: `FluidInference/nemotron-labs-unified-asr-0.6b-coreml`. Offline encoder fp16 about **1.1 GB**, int8
  about **570 MB**. **fp16 is the default** because int8 lost +1.7 WER points on French.
- The card says: "Use from Swift: FluidAudio (#1071): `UnifiedAsrManager` / `StreamingUnifiedAsrManager` with
  `UnifiedConfig(family: .nemotronMultilingual(.de))`". Language prompt IDs include `en` = 0 and `auto` = 127.
- Parity: 27/30 offline transcripts match NeMo.
- The #1071 commit message says streaming had not been run end to end for this family and that the model was requested
  by the Hedy team.
- `Documentation/ASR/NemotronMultilingual.md` still describes local-path-only loading, while `Models.md` lists the HF
  repo. The doc is behind the code.

### Other families, briefly

- **Nemotron 3.5 Transcribe Lite** (`Documentation/ASR/NemotronTranscribeLite.md`): on a 49.5-minute AMI meeting
  (EN2002c), 26.4 % WER and 28.7 % cpWER, 5.5 s on an M5 Pro. It is fast but not accurate enough, and it has no word ends.
- **LFM3-Audio-2B** (`Documentation/ASR/LFM3Audio.md`): text only; download about 2.5 GB; the first load builds a 5.3 GB
  cache and needs about 30 GB free disk; one pass up to 40 s, otherwise 30 s segments; LibriSpeech-clean 1.32 %. The
  LFM Open License v1.0 requires a commercial license at US$10 M or more revenue.
- **SenseVoiceSmall** (`Documentation/ASR/SenseVoice.md`): CTC; LibriSpeech-clean 3.22 %; the FP16 encoder works only on
  the ANE; length buckets up to 1800 LFR frames. No timings in the output.
- **Canary-1b-v2**: beta, text only, AMI-C 13.03 on the leaderboard (October, unchanged).
- **Nemotron EN streaming 0.6B** (`Documentation/ASR/Nemotron.md`): int8, LibriSpeech-clean 2.28 to 2.46 %. Leaderboard
  AMI 8.84 but Earnings22 9.45 and 7-pub mean 6.89, worse than v2/v3 overall. NVIDIA Open Model License.
- **Orukeet** (`Documentation/Orukeet.md`): a Parakeet v3 adaptation loaded with
  `AsrModels.loadLocal(from:version: .v3)`; local only, so the user compiles it. See `new-entrants.md`.

## Sources

- FluidAudio v0.18.6 source: `Documentation/Models.md`, `Documentation/ASR/{NemotronTranscribeLite,LFM3Audio,NemotronMultilingual,Nemotron,SenseVoice}.md`, `Documentation/Orukeet.md`, `Sources/FluidAudio/ASR/Parakeet/Unified/UnifiedAsrManager.swift`, `Sources/FluidAudio/ASR/Parakeet/Unified/benchmark.md`, `Sources/FluidAudio/ASR/Canary/CanaryKeywordBooster.swift`, `Sources/FluidAudio/ASR/Parakeet/SlidingWindow/TDT/AsrModels.swift`. Tag dated 2026-12-08.
- FluidAudio git history: commits for #281, #676, #1054, #1069, #1071, #1075, #1076, #1234; open pull ref #1240 (2026-12-08).
- [FluidAudio issue #49](https://github.com/FluidInference/FluidAudio/issues/49): model request thread and policy.
- [FluidInference/nemotron-labs-unified-asr-0.6b-coreml card](https://huggingface.co/FluidInference/nemotron-labs-unified-asr-0.6b-coreml), read 2026-12-08.
