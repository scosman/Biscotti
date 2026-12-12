# Parakeet Family: Word Timings, Punctuation and Casing

Researched 2026-12-08 against FluidAudio v0.18.6 source and docs, plus independent measurements. This covers two of Biscotti's hard requirements: word-level start and end times, and punctuation with casing.

## 1. TDT family (v2, v3, Ultra, Phonon, Bark): timing contract

**Unchanged since v0.17.7** except for one thing: `<unk>` tokens are now dropped. Source: `AsrManager+TokenProcessing.swift`. `git diff v0.17.7 v0.18.6` shows only the new `droppingUnknownTokens`.

- Start = emission frame × 80 ms. End = start + max(duration-head duration, 1 frame), or the next start, with a minimum 1 ms span. See the code at lines 73–101 of that file.
- The duration head gives TDT models real word ends, not just emission instants. In a comparison against onnxruntime-web on the same model (issue [#971](https://github.com/FluidInference/FluidAudio/issues/971), v0.15.6), FluidAudio and ORT "agree closely on where words **begin**" (median start difference 0.000 s). FluidAudio's ends run later (mean +0.162 s; 44 % of words end > 0.1 s later).
- **Position in the 15 s window matters** ([LongTranscription.md "Seam Timing"](https://github.com/FluidInference/FluidAudio/blob/v0.18.6/Documentation/ASR/LongTranscription.md)):

  | Position in a 14.88 s window | Start bias | End bias | Words off by > 160 ms |
  |---|---|---|---|
  | 0.5 s – 13 s | within ±20 ms | within ±20 ms | 0–2 % |
  | 13 s – 14 s | ≈ −50 ms | ≈ −100 ms | 5–7 % |
  | last ≈ 0.9 s | ≈ −190 ms | ≈ −300 ms | ≈ 55 % |

- **Fixed in v0.18.0 (#975):** the merge used to keep the left window's (tail) timing for seam tokens. It now takes the copy decoded farther from a window edge. Measured "on this branch (v0.17.7 base)", seam-tail words with end off by > 160 ms:

  | Recording | Path | Before | After | Interior words |
  |---|---|---:|---:|---:|
  | English interview, 304 s, 23 seams | v3 default (no mel) | 16 % | 10 % | 6 % |
  | | `--mel-context` | 33 % | 10 % | 5 % |
  | English read speech, 85 s | v3 default | 50 % | 15 % | 3 % |

  This mattered for Biscotti. Issue #971's symptom was a 0.72 s fake gap inside a word ("actually" ended 0.48 s early). Under SpeakerKit's 0.15 s gap split, that splits a sub-segment mid-phrase. **Require ≥ v0.18.0.** "Gaps that open *inside* a window are a different failure and are not addressed here."

- **The Unified path gets the same seam rule** (`UnifiedConfig.seamTimingRealignment = true`), but "the bias there has not been measured separately".

### Late sentence-final punctuation: a mapping trap for Biscotti

From the #1110 write-up in LongTranscription.md: "The TDT model emits a sentence-final mark late: not with the word it closes but at the next speech onset … the mark sits a median 0.32 s after its word and up to 3.3 s after it". After #1111, "The flushed mark carries the window's last frame as its timestamp … so the closing word's span runs to the window end."

Consequence: October's contract mapping attached punctuation pieces to the previous word. If that word's end is taken from the punctuation token, the word's end time stretches across the pause, often into the next speaker's first word. That breaks the 0.15 s gap rule and can mis-assign speakers at turn changes. FluidAudio hit the same bug in its own streaming merge (#1195, fixed in `e51d0274`). The fix "now ends the previous word at its last non-punctuation piece."

**Recommendation for the engine glue:** when grouping tokens into words, take the word's end from its last *non-punctuation* piece, and let the punctuation contribute text only. Inference: this applies to every TDT variant, because it is the model's emission behaviour. It is not a library bug.

### `<unk>` tokens

Ultra and Bark emit SentencePiece `<unk>` for characters missing from the v3 vocabulary. Bark: quotation marks, 295 times on LibriSpeech test-clean with Clean ([Bark3.md](https://github.com/FluidInference/FluidAudio/blob/v0.18.6/Documentation/ASR/Bark3.md)). Ultra: "quotes, parentheses, dashes, "&"" (MimicScribe). Since #1054 (v0.18.0), `AsrManager` "drops `<unk>` from `ASRResult.text`, the token timings and the long-form window text" for any model whose vocabulary has the token. So the characters are lost silently. MimicScribe restores "&" and paired brackets in post-processing. Low impact for meetings.

## 2. Parakeet Unified: timing contract (unchanged; still a blocker)

Source: `UnifiedAsrManager.tokenTimings(from:secondsPerFrame:vocabulary:clipDuration:)`, v0.18.6. Verbatim doc comment:

> "RNNT tokens are emitted *at* a frame and have no intrinsic duration, so every token gets a provisional one-frame end that is clamped back only when it would overrun its successor. The spans are therefore not contiguous: a real pause stays visible as a gap between one token's end and the next one's start. … These are emission times rather than forced-alignment boundaries: the decoder emits once it has heard enough context, so a token's start can sit slightly after the word's true onset."

So a word's end = its last token's emission frame + 80 ms. Any word longer than its last piece's 80 ms window leaves a gap to the next word's start. Inference: in fluent speech, many inter-word gaps would exceed 0.15 s, so SpeakerKit's `.subsegment` would fragment heavily. October's research flagged this. Nothing in v0.17.7..v0.18.6 changed it (the commits to Unified are performance, vocabulary and Nemotron-multilingual).

## 3. Punctuation and casing by variant

October settled that v3, v2 and Ultra *emit* punctuation and casing. FluidAudio's "no punctuation" label for v3 in `Benchmarks.md` and `Unified/benchmark.md` is **still uncorrected** in v0.18.6 ("Parakeet TDT v3 = 2.6% Avg WER / 110x RTFx (multilingual, no punctuation)"). New this round is independent **quality** data:

| Model | Evidence | Result |
|---|---|---|
| v3 (FluidAudio batch) | MimicScribe, 16 full AMI meetings | 99.0 sentence-ending marks per 1,000 words (AMI); 48.1 (Earnings-21) |
| Ultra vs v3 (same MimicScribe pipeline, AMI) | [asr-bakeoff](https://github.com/MimicScribe/benchmarks/blob/main/asr-bakeoff/RESULTS.md) | Sentence-end precision 77.0 % vs 74.7 %, **recall 82.8 % vs 88.1 %**, sentence ends at a speaker change 86.0 % vs 90.0 % |
| Ultra (MimicScribe pipeline, Earnings-21) | [live-transcription](https://github.com/MimicScribe/benchmarks/blob/main/live-transcription/results/RESULTS.md) | Sentence-end precision 88.8 %, recall 81.1 %; sentence-start capitalization 82.3 %; capitalization precision 89.2 % |
| Ultra / v3 / v2 (FluidAudio 0.17.5) | [TypeWhisper PR #7](https://github.com/TypeWhisper/typewhisper-benchmark/pull/7), 400 Common Voice speakers | Formatted WER 8.76 / 9.21 / 9.38 %; 0 % of clips without caps and punctuation for all three |
| Ultra / v3 / v2 (TTS suites) | TypeWhisper PR #6 | Punctuation score 53 / 50 / 52 % (whisper.cpp turbo 62 %) |
| **Unified** | MimicScribe | **9.5 sentence ends per 1,000 words on AMI** (vs 99.0 for v3). "in back-and-forth conversation long stretches go unpunctuated"; "its punctuation is too sparse to split speakers on" |
| **Bark 3.0** | TypeWhisper PR #7 | "one clip in seven has no capitals and no punctuation"; digits glued to words; numbers as words |

Reading:

- Ultra punctuates a little **less densely** than v3 on meetings, with higher precision and lower recall. For Biscotti's LLM summarizer this is probably neutral. For SpeakerKit segmentation it does not matter, because Biscotti splits on word gaps, not punctuation.
- **Unified and Bark fail the punctuation requirement on meeting audio.** This alone excludes them, apart from timings and license.

### Numbers (inverse text normalization)

October left open whether v3 writes digits. Independent data now settles it: Parakeet TDT writes digits for most numbers. On FLEURS-en clips with digits in the reference, "Output has digits": Ultra 73/76, v2 74/76, v3 66/76 (TypeWhisper PR #7). MimicScribe fine-tuned Ultra specifically to write numbers *as spoken*, which implies stock Ultra writes digits. Ultra keeps slightly fewer number values intact than v3 on earnings calls (96.4 % vs 96.8 %, MimicScribe).

## Sources

- FluidAudio v0.18.6: `AsrManager+TokenProcessing.swift`, `Unified/UnifiedAsrManager.swift`, `Documentation/ASR/LongTranscription.md`, `Documentation/ASR/Bark3.md`, `Documentation/Benchmarks.md`. Commits `def9e7d1` (#975), `e000dfde` (#1111), `e51d0274` (#1202), `6dac59a7` (#1054).
- [FluidAudio issue #971](https://github.com/FluidInference/FluidAudio/issues/971): word end truncated about 0.5 s at seams (v0.15.6, closed 2026-10-09).
- [MimicScribe asr-bakeoff](https://github.com/MimicScribe/benchmarks/blob/main/asr-bakeoff/RESULTS.md) and [live-transcription results](https://github.com/MimicScribe/benchmarks/blob/main/live-transcription/results/RESULTS.md).
- [TypeWhisper PR #6](https://github.com/TypeWhisper/typewhisper-benchmark/pull/6), [PR #7](https://github.com/TypeWhisper/typewhisper-benchmark/pull/7).
