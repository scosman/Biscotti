# Interim Results: All Candidates vs MAI-Transcribe 2.5

**Decision (2026-12-09): both models locked.** Cohere Transcribe 2.0 Nano and Parakeet TDT Ultra (with `melChunkContext` on), both user-selectable. Cohere recommended for 16 GB+ Macs; Ultra recommended for less than 16 GB. See `functional_spec.md` §8.6.

Phase 5 interim write-up. Run date: 2026-12-09. The model lock is Phase 6 (the user's decision).

## Setup

| Item | Value |
|---|---|
| Mac | Apple M4 Pro, 48 GB, macOS 15.6.1 (24G90) |
| Meetings | 16 (m01--m16), 13.4 h total, 29--154 min each; all 16 are English (m15 is labelled `fr` in `selection.json`, but the audio is English) |
| Whisper | WhisperKit `openai_whisper-large-v3-v20240930_626MB`, argmax-oss-swift 1.1.0 (production settings) |
| Reference | MAI-Transcribe 2.5 (`home/reference`); the earlier MAI-Transcribe 2 is in `home/reference-mai2` |
| Diarization | SpeakerKit (production settings), run once; all engines share the same diarization |
| FluidAudio | Runs used FluidInference `main` at revision `4f2da07`. Now pinned to fork `scosman/FluidAudio` at `f037511` (strided-copy fix -- speed only, output byte-identical). See `fluidaudio_cohere_alignment_slow_path.md` |
| Segment tuning | 3.0 / 8.0 / 30.0 s (kept the placeholder values). See `segmenting.md` |
| LLM judge | Claude Sonnet (region judging). Judged runs: Ultra mcc-on, Parakeet v3, Cohere Nano. Unjudged runs: Ultra default, Nemotron probe, Apple Speech |

## Judged comparison (vs MAI-Transcribe 2.5)

All three judged engines beat Whisper on WER, word timing and LLM-judged quality. The judge compared disagreement regions between each engine and Whisper, then rated each region Low / Medium / High severity.

| Metric                        | Whisper       | Parakeet v3        | Ultra mcc-on       | Cohere Nano            |
| ----------------------------- | ------------- | ------------------ | ------------------ | ---------------------- |
| **WER vs reference**          | 10.35%        | 7.88%              | 7.72%              | **5.63%**              |
| **Start error med / p90**     | 0.06 / 0.26 s | 0.09 / 0.22 s      | 0.07 / 0.19 s      | **0.01 / 0.04 s**      |
| Engine wins L / M / H         | --            | 2053 / 788 / 89    | 1931 / 834 / 110   | 1906 / 831 / 95        |
| Whisper wins L / M / H        | --            | 1064 / 694 / 76    | 904 / 625 / 60     | 559 / 481 / 52         |
| Med+high win ratio            | --            | 877 vs 770 = 1.14x | 944 vs 685 = 1.38x | **926 vs 533 = 1.74x** |
| High-severity win ratio       | --            | 89 vs 76 = 1.2x    | 110 vs 60 = 1.8x   | **95 vs 52 = 1.8x**    |
| Speaker word agreement vs ref | 98.24%        | 99.50%             | 99.55%             | 99.20%                 |
| **Speed (median RTFx)**       | 15x           | **253x**           | **268x**           | 80.6x (see note)       |
| Stability                     | 16/16         | 16/16              | 16/16              | 16/16                  |

**Ranking: Cohere Nano > Ultra mcc-on > Parakeet v3 > Whisper.** Cohere leads on accuracy and word timing by a wide margin. The Parakeet family leads on speed.

### How to read the table

- **WER vs reference:** pooled word error rate across all 16 meetings, against the MAI-Transcribe 2.5 cloud reference. Lower is better.
- **Start error:** median and 90th-percentile absolute difference in word-start times against the reference. Lower is better.
- **Engine wins / Whisper wins:** disagreement regions (passages where engine and Whisper differ) judged by Claude Sonnet, grouped by severity (Low / Medium / High). "Engine wins L / M / H" = regions where the judge preferred the engine's text. "Whisper wins" = regions where the judge preferred Whisper's text.
- **Med+high win ratio:** the engine's medium + high wins divided by Whisper's medium + high wins. Above 1.0 means the engine makes fewer important mistakes than Whisper. Higher is better.
- **High-severity win ratio:** same, but only for high-severity regions.
- **Speaker word agreement vs ref:** share of reference words where the engine's speaker label matches the reference speaker. All engines share the same SpeakerKit diarization; the word texts differ, so agreement differs.
- **Speed:** median real-time factor (audio duration / decode time). Higher is faster. Cohere's measured speed was 11--14x because of a strided-copy bug in FluidAudio (see below). The fix was verified at 69.6--74.3x with word timestamps on (78.7x without). 80.6x is the agreed comparison figure for the table (user decision).

### Shared weakness

All three engines struggle with recurring technical terms and proper names. The judge summaries show these account for the largest share of medium- and high-severity regions. Phase 8 (vocabulary boosting) can address this for Parakeet models. Cohere has no vocabulary-boosting support. The head-to-head section below quantifies how term errors split between the two leading engines.

### Ultra vs Cohere

Ultra mcc-on and Cohere Nano have 4,772 disagreement regions between them and 6.55% WER against each other. These regions are now judged head-to-head; see "Head-to-head: Ultra mcc-on vs Cohere Nano (judged)" below.

### Cohere Nano vs Ultra mcc-on (for the Phase 6 decision)

Both engines pass the functional spec section 8.4 criteria. This section summarises their differences to inform the model lock.

**Accuracy.** Cohere has lower WER on all 16 meetings (by 1.4--2.9 pp per meeting). Pooled: 5.63% vs 7.72% (27% fewer errors over 128,472 reference words). Error types: substitutions 2,853 vs 4,102 (30% fewer for Cohere); deletions 3,052 vs 4,288; insertions 1,328 vs 1,523. Substitutions are the cleanest signal of wrong words; filler and style differences mostly show as insertions and deletions.

**LLM-judged quality (both vs Whisper).** Medium+high wins are about equal (Cohere 926 vs Ultra 944; high only: Cohere 95 vs Ultra 110). Medium+high losses are 533 vs 685 (22% fewer for Cohere). Cohere makes fewer important mistakes when it disagrees with Whisper.

**Speaker agreement.** Ultra is very slightly ahead: 99.55% vs 99.20% word agreement with the reference.

**Speed and memory.** Ultra is about 3.3x faster: about 268x vs about 75x (a 1 h meeting takes about 13 s vs about 50 s; Whisper takes about 4 min). Ultra uses about 200 MB; Cohere uses about 500 MB.

**Limit.** Both engines were judged against Whisper, not against each other. The 4,772 Cohere-vs-Ultra disagreement regions are now judged head-to-head; see the next section.

**Summary.** Cohere leads on transcription quality by a clear but moderate margin. Ultra leads on speed and memory and is very slightly ahead on speaker agreement. The lock is the user's decision. The head-to-head below quantifies the margin and the role of jargon.

### Head-to-head: Ultra mcc-on vs Cohere Nano (judged)

**Method.** Word-aligned the two engines' transcripts on all 16 meetings. After removing filler words (um, uh, mm-hmm), case and punctuation: 4,530 disagreement regions. 585 trivial variants dropped (okay/ok, gonna/going to, two/2, yeah/yes, split compounds). 3,945 regions judged by 10 Sonnet judges (about 400 each), every region read, with the MAI 2.5 reference text as a guide. Each region rated "does it matter to a reader": none / low / medium / high. A manual spot-check of 30 medium/high decisions agreed with the judge's engine choice in all 30 (judges slightly under-rate meaning reversals as medium instead of high). Private notes with examples exist outside the repo (git-ignored `results/private/`).

**WER gap is not driven by fillers.** STTLab WER already drops fillers and expands contractions. Approximate breakdown of the 1.78 pp gap (Ultra 7.76% vs Cohere 5.98%): filler variants 0.01, backchannels (yeah/ok/right) 0.06, repeated words 0.41, short function/discourse words 0.27, other words 1.03.

**Results (better engine x severity):**

| Better engine | None | Low | Medium | High | Total |
|---|---|---|---|---|---|
| Cohere | 1,254 | 325 | 342 | 214 | 2,135 |
| Ultra | 865 | 199 | 211 | 115 | 1,390 |
| Both acceptable | 141 | 7 | 0 | 0 | 148 |
| Both wrong | 25 | 28 | 61 | 22 | 136 |
| Unclear | 121 | 13 | 2 | 0 | 136 |

**Findings.** About 3 of 4 disagreements do not matter (none or low). Medium+high: Cohere better 556, Ultra better 326 (1.7x). High only: 214 vs 115. Cohere wins medium+high on 15 of 16 meetings (Ultra wins only on m01). By category (medium+high, Cohere / Ultra): names and terms 397/219, meaning change 120/77, missing content 15/12, invented content 14/10, numbers/dates 10/7, other 0/1.

**Term concentration (View 1: how concentrated are Ultra's meaningful errors).** Ultra has 556 medium+high errors where Cohere is correct. 376 (68%) are on terms (names, product names, jargon, acronyms); 180 (32%) are general (ordinary words, meaning changes, missing content) that vocabulary cannot fix. The term errors span 117 distinct terms; 78 occur once.

| Ultra's top terms | Share of Ultra's medium+high errors | Share of its term errors |
|---|---|---|
| Top 1 | 27% | 40% |
| Top 3 | 31% | 45% |
| Top 5 | 34% | -- |
| Top 6 | 35% | 52% |
| Top 10 | 40% | 59% |
| Top 20 | 46% | 68% |

**View 2: how much of the gap custom vocabulary could close (best case, every instance fixed).**

| If vocabulary fixes Ultra's... | Ultra vs Cohere errors | Ratio |
|---|---|---|
| Nothing | 556 vs 326 | 1.71x |
| Top 1 term | 407 vs 326 | 1.25x |
| Top 3 terms | 386 vs 326 | 1.18x |
| Top 5 terms | 368 vs 326 | 1.13x |
| Top 6 terms | 359 vs 326 | 1.10x |
| Top 10 terms | 335 vs 326 | 1.03x |
| Top 20 terms | 302 vs 326 | 0.93x |

One term alone closes about 65% of the gap (149 of 230 extra errors). On general (non-term) errors Cohere still leads, 145 vs 180. Cohere's own losses are also concentrated (its top term is 14% of its 326 losses; top 6 are 29%). 83 medium+high regions are wrong in both engines; one term accounts for 59% of those -- vocabulary would fix those for Ultra only.

**Caveats.** Best case assumes a perfect fix. FluidAudio vocabulary boosting is unmeasured on meeting audio. The user must enter the terms. Terms are specific to these meetings (one user's domain). Boosting is English only.

#### Decision rule: jargon and custom vocabulary

User decision (2026-12-09). A worse rate on jargon is acceptable only if the user could fix it with a few key terms they use often. No user enters 20 terms. Few enter 5. So mostly favour the better model. The exception: if "enter your top 5 terms" could close the gap and swing the result, discuss before locking.

**Applying the rule.** With a perfect fix of the top 5 terms, Ultra is still behind (1.13x). Cohere also leads on ordinary words. The rule favours Cohere. This is evidence for Phase 6. The lock is still the user's decision.

## Unjudged runs

These runs were analyzed but not LLM-judged. WER, timing and speed are from `metrics.json`.

| Metric | Ultra default | Nemotron probe | Apple Speech |
|---|---|---|---|
| WER vs MAI 2.5 | 7.90% | 10.54% | 10.76% |
| Start error med / p90 | 0.09 / 0.22 s | 0.25 / 0.33 s | 0.08 / 0.36 s |
| Speaker word agreement vs ref | 99.45% | 98.86% | 99.30% |
| Speed (median RTFx) | 256x | 193x | 65x |
| Stability | 16/16 | 16/16 | 16/16 |

### Nemotron probe verdict

Functional spec section 8.3 requires Nemotron to "clearly beat the best production candidate on accuracy and speaker alignment" to earn a production adapter. Nemotron's WER (10.54%) is higher than Whisper's (10.35%) and far higher than the best candidate's (Cohere Nano, 5.63%). Its speaker word agreement (98.86%) is the lowest of all engines, though still above Whisper's (98.24%). Its word timing is the worst (median start error 0.25 s, because word ends are estimated). **Nemotron does not pass the probe threshold.** No production adapter is built.

## melChunkContext effect (Ultra A/B)

| Setting | WER vs MAI 2.5 | Speed (median RTFx) | Start error med / p90 |
|---|---|---|---|
| Ultra default (mcc off) | 7.90% | 256x | 0.09 / 0.22 s |
| Ultra mcc-on | 7.72% | 268x | 0.07 / 0.19 s |

`melChunkContext: on` improves WER by 0.18 percentage points, speed by about 5%, and word timing. mcc-on improved every measured metric in this run, by small margins. All judged Ultra results in the main table use mcc-on.

## Cohere speed and the strided-copy bug

Cohere Nano ran at 11--14x real time during Phase 5 (m09: 706.7 s decode for 154 min audio). The root cause is a per-element `MLMultiArray` subscript loop in FluidAudio's `CoherePipeline.copyLeadingRows`, which takes about 85% of the per-window time. With word timestamps off, Cohere runs at about 81x.

A local fix (branch `cohere-strided-copy`, commit `f037511`) replaces the per-element loop with a strided pointer copy. The fix brings word-timestamp-on speed from about 13x to about 72x. Output is byte-identical. See `fluidaudio_cohere_alignment_slow_path.md` for the full write-up.

The repo now pins the fork `scosman/FluidAudio` at `f037511`. Phase 6 re-pins to upstream when the fix (or an equivalent) ships. The fix was verified at 69.6--74.3x with word timestamps on, and 78.7x without. The 80.6x comparison figure in the main table is from the pre-fix `--no-word-timestamps` benchmark on this Mac (user decision: use this as the representative speed, since the bug is in the copy path only and does not affect output).

## Load times (cold compile and warm)

| Model | Cold compile | Warm (new process) |
|---|---|---|
| Parakeet Ultra | 31.8 s | 0.12 s |
| Parakeet v3 | 35.6 s | 0.13 s |
| Cohere Nano | 41.3 s | 0.19 s |

Cold compile happens once per model, on first use. Warm loads are under 0.2 s, so the compile cache survives across processes. The app warm-up after download (architecture A6) handles this.

## Peak memory

| Engine | Average | Maximum |
|---|---|---|
| Parakeet Ultra (default) | 198 MB | 781 MB |
| Parakeet Ultra (mcc-on) | 169 MB | 781 MB |
| Parakeet v3 | 189 MB | 777 MB |
| Cohere Nano | 495 MB | 998 MB |
| Nemotron probe | 16 MB | 20 MB |

Nemotron ran as a child process (the CLI); its memory is only the probe harness. Cohere uses about 2.5x the memory of Parakeet. All are below Whisper's 298--868 MB range from run 1 (Whisper's peak includes the model in memory; these numbers include the engine process peak footprint).

## Stability and flags

All five engines completed 16 of 16 meetings. No `repeatedRun` flags (loop guard) and no `emptyResult` flags on any engine.

**Dropped-stretch flags** (a gap of 30 s or more with no transcription on one side): these flag long silences or stretches where one engine transcribed and the other did not. Counts per engine (flags where the engine is the one that dropped content):

| Engine | Challenger dropped | Whisper dropped | Reference dropped |
|---|---|---|---|
| Apple Speech | 6 | 3 | 0 |
| Ultra default | 4 | 5 | 2 |
| Ultra mcc-on | 6 | 4 | 1 |
| Parakeet v3 | 10 | 2 | 2 |
| Cohere Nano | 6 | 4 | 0 |
| Nemotron probe | 32 | 2 | 0 |

Nemotron has 32 challenger-dropped flags, which is consistent with its high WER (10.54%) and high deletion count. The Cohere, Ultra and Apple flag counts are comparable.

Cohere also triggered 2 WER-ratio flags (meetings where WER was notably lopsided between challenger and Whisper, in Cohere's favour).

## MAI-Transcribe 2.5 reference

The original run 1 reference was MAI-Transcribe 2.0. For Phase 5, the reference was upgraded to MAI-Transcribe 2.5 (re-transcribed all 16 meetings). The upgrade raised every engine's WER vs reference but did not change the ranking:

| Engine | WER vs MAI 2.0 | WER vs MAI 2.5 | Delta |
|---|---|---|---|
| Cohere Nano | 5.36% | 5.63% | +0.27 pp |
| Ultra mcc-on | 7.59% | 7.72% | +0.13 pp |
| Parakeet v3 | 7.63% | 7.88% | +0.25 pp |
| Ultra default | 7.68% | 7.90% | +0.22 pp |
| Whisper | 9.33% | 10.35% | +1.02 pp |
| Nemotron | 9.64% | 10.54% | +0.90 pp |

Whisper's WER rose the most (+1.02 pp). The ranking is unchanged: Cohere > Ultra mcc-on > v3 > Ultra default > Whisper > Nemotron.

## Open items

- **No non-English meeting in the test set.** All 16 meetings are English. Non-English quality is untested.
- **Phase 6: re-pin to upstream FluidAudio.** The fork pin (`scosman/FluidAudio` at `f037511`) is temporary. When the strided-copy fix (or equivalent) ships in an upstream release, re-pin to `FluidInference/FluidAudio`.
- **Backlog B1: Cohere verbatim vs clean.** Cohere ran in verbatim mode (the FluidAudio default). Clean mode removes fillers and stutters but was reported to drop real clauses. A comparison on these meetings is on the backlog. See `backlog.md`. *(2026-12-11: app default switched to clean; no dropped clauses; a deeper word-level check found 39 substitutions (6 high, 10 medium severity), mostly in noisy audio; some favour clean. See `specs/projects/parakeet_vocab/cohere_transcript_mode.md`.)*
- **Phase 6: model lock.** The user decides which model to lock. The head-to-head confirms Cohere leads on transcription quality; Ultra leads on speed (253--268x vs about 80x). The decision rule says a jargon gap is acceptable only if a few key terms could close it; with the top 5 terms fixed, Ultra is still behind (1.13x). The lock is the user's call.
