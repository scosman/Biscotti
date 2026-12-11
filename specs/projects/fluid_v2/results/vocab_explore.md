# Parakeet Custom Vocabulary: Re-investigation (2026-12-11)

Branch: `scosman/parakeet_vocab_explore`. Fast exploration, not a spec phase. Follows `vocabulary.md` (Phase 8 gate FAILED).

## 1. Verdict

1. **The Phase 8 gate did not measure FluidAudio boosting.** A bug in our splice put 95% of the replacements on the wrong words. The 1.2% precision is mostly our bug.
2. **After the fix, boosting is better but still net negative.** The best configuration fixes 119 missed term occurrences and makes 152 wrong replacements. No configuration and no score gate that we tested is safe to ship.
3. **We found a second bug that users can see now:** Parakeet transcripts join numbers to the previous word ("about5"). The fix is on this branch and is ready to merge.

## 2. Root cause of the Phase 8 failure: word index misalignment

`VocabularyRescorer.RescoringResult.wordRange` indexes FluidAudio's own word list (`buildWordTimings(from:)`). `FluidVocabularyBooster.splice` applied it to our `FluidWordBuilder` word list. The two lists are not the same:

- The Parakeet vocab uses `" "` (not `▁`) as the boundary. It has a bare `" "` token. Parakeet writes every number as `" "` and then digit pieces.
- FluidAudio starts a new word after a bare boundary token. Our builder dropped the token and joined the digits to the previous word.

Measured on the saved Phase 5 tokens (16 meetings):

| | Ultra | v3 |
|---|---|---|
| Extra FluidAudio words vs ours, per meeting | 6–75 | 3–51 |
| First mismatch, word index | 28–1,936 | 34–1,960 |
| Phase 8 replaced regions with a non-zero index offset | **494 / 519** | — |
| Median / max offset (words) | 22 / 71 | — |

The `vocabulary.md` §3 statement "the word-index alignment ... was verified" was not correct.

## 3. Bug that users can see: numbers joined to the previous word

The same builder bug affects every Parakeet transcript in the app, with or without vocabulary. Words with a letter followed by a digit in the saved output: Ultra 614 of 121,223 words, v3 376. (Cohere 86, which are real product-style tokens. Cohere does not use this token pattern.)

Fix: `FluidWordBuilder` now treats a bare boundary token as "the next piece starts a new word" (`pendingBoundary`). There is a new test: `bareBoundaryBeforeDigits`. After the fix, our word list is the same as FluidAudio's on m01 (0 span mismatches in raw-token mode). The Phase 5 Ultra/v3 WER numbers are slightly pessimistic because of this bug.

## 4. Results after the fix

Method: new `sttlab fluid boost` (offline, re-uses saved tokens, no decode). Vocabulary is `vocab_missed5.json` (same as Phase 8). Baseline is the same tokens with the fixed builder and no vocabulary.

Metric (automatic, count-only, against the MAI 2.5 reference): each changed region is **correct** if, within ±2 s, the reference has more occurrences of the term than the baseline and the boosted text has no more than the reference. All other changed regions are **wrong**. This is more lenient than the Phase 8 edit-distance rule: on the Phase 8 output it gives 12.7%, where Phase 8 reported 1.2%.

| Variant (Ultra unless noted) | Regions | Correct | Wrong | Precision |
|---|---|---|---|---|
| Phase 8 output (bugged splice) | 519 | 66 | 453 | 12.7% |
| Phase 8 strict output (bugged) | 240 | 21 | 219 | 8.8% |
| Fixed, whole audio, default thresholds | 506 | 155 | 351 | 30.6% |
| Fixed, 30 s windows, default | 588 | 202 | 386 | 34.4% |
| Fixed, 30 s windows, strict (cbw 0, minSim 0.7) | 158 | 51 | 107 | 32.3% |
| Fixed, 30 s windows, **CTC 0.6B** (default) | 283 | 119 | 164 | **42.0%** |
| v3, whole audio, default | 628 | 161 | 467 | 25.6% |
| v3, 30 s windows, default | 718 | 229 | 489 | 31.9% |
| v3, 30 s windows, strict | 189 | 63 | 126 | 33.3% |
| `vocab_top10` (terms Ultra already gets right), 30 s, default | 341 | 25 | 316 | 7.3% |

Recall and net effect (Ultra, terms ≥ 3 characters; 473 missed occurrences in the baseline):

| Variant | Fixed | Recall | Wrong | Net |
|---|---|---|---|---|
| 30 s, default | 199 | 42% | 370 | −171 |
| 30 s, strict | 50 | 11% | 102 | −52 |
| 30 s, CTC 0.6B | 119 | 25% | 152 | −33 |

### 4.1 Findings

- **Windowing:** rescoring in 30 s windows (cut at word gaps, segment-local timings, as FluidAudio's own sliding-window manager does) gives +4 pp. CTC chunk-join drift on long audio is not the main cause.
- **Thresholds:** strict thresholds remove about 3/4 of the replacements, but precision does not change.
- **Parakeet v3 vs Ultra:** v3 is not better. The test terms were chosen from Ultra's misses, so this comparison favours Ultra a little.
- **CTC 0.6B** (`CtcModelVariant.ctc06b`, 2.2 GB download, about 3× slower rescore) is the best model: 42% precision. It mostly suppresses the worst short-term false positives.
- **Terms the model already gets right are damaged.** With `vocab_top10`, 316 of 341 changes are wrong. A user who adds the names they use every day would see new errors.
- **The test vocabulary is weak:** 160 `top10` terms include only 18 with 3+ characters. About half of the `missed5` terms are 2-character items, and FluidAudio ignores terms shorter than 3 characters. In practice, only about 2 terms per meeting were tested.
- **Term length:** 3-character terms over-fire badly. One 3-character term made 100 wrong replacements in the 154-minute meeting (FluidAudio #702: the per-token-average score favours short terms). 4- and 5-character terms are about 42–54% precise.

### 4.2 Score gates (on the 30 s default and CTC 0.6B runs)

Per-replacement features that we logged: TDT word probability, rescorer original and replacement scores, term length, and whether the original words are in `common_words_en.txt`. No single gate or simple combination goes above about 60% precision with useful recall:

- TDT min probability < 0.7: 48% (110M), 61% (0.6B, 59 kept).
- Score margin > 3: 45% (110M).
- Original span has a non-common word and term ≥ 4 characters: 53% (110M), 57% (0.6B).
- Original span is all common words: 25–36%.

## 5. Web research (FluidAudio issues)

- [#967](https://github.com/FluidInference/FluidAudio/issues/967) and [#1151](https://github.com/FluidInference/FluidAudio/issues/1151) (open, active Nov 2026) report the same failure in dictation use: common words are replaced by terms, and strict thresholds still make wrong swaps. The maintainer fixes cases one at a time.
- [#702](https://github.com/FluidInference/FluidAudio/issues/702) and [#724](https://github.com/FluidInference/FluidAudio/issues/724): the CTC DP score is a per-token average with free-start alignment, so short terms score too high. This is structural.
- [#1100](https://github.com/FluidInference/FluidAudio/issues/1100) added a confident-word gate (TDT confidence ≥ 0.99). It does not fix near-homophones.
- FluidAudio's docs say that the defaults favour recall. The published benchmarks (Earnings22-KWS) use short chunks, each with its own term list. They do not use long meetings.
- Our pin (`21da845`) already has every boosting fix. No newer boosting commits exist (2026-12-11).
- Other approaches (NeMo GPU-PB, sherpa-onnx hotwords) bias during decoding and are not available for CoreML/FluidAudio. The #967 reporter's conclusion: the spotter proposes candidates, and a separate context model decides.

## 6. Recommendations

1. **Merge now:** the `FluidWordBuilder` digit fix (§3). It is a user-visible Parakeet bug. It touches `Packages/Transcription`, so the `tx_*` steps must be marked not-run. They are already not-run.
2. **Keep the splice fix** (word-mode tokens) in `FluidVocabularyBooster` if boosting comes back. Raw-token mode is safe only while the two builders agree.
3. **Do not ship CTC boosting for Parakeet yet.** The best measured configuration is still net negative, and it damages terms that are already correct.
4. **If we want Parakeet custom vocabulary, the most promising next step** is to use the spotter as a proposer and a verifier to decide. For example, the local LLM checks each proposal in its sentence context. Proposals are rare (about 20 per meeting), so this is cheap. Before we build it, run a judge pass on the CTC 0.6B proposals to measure the upper limit.
5. **Before any re-gate, build a realistic test vocabulary:** names, products and company terms of 4+ characters, as users enter them. Include terms the model already gets right. The `missed5` and `top10` sets are not representative.
6. Optional: report our long-meeting data to FluidAudio #1151 (counts only).

### 6.1 Caveats

- The metric is automatic against MAI 2.5. That reference also makes errors with rare terms. A judge pass could move precision up, but probably not above 60–70%.
- One run per configuration.

## 7. Code on this branch and how to reproduce

- `FluidWordBuilder`: bare-boundary fix plus a test (product fix).
- `FluidVocabularyBooster.boostExperiment` (SPI): `TokenMode.raw|word`, optional windowing, CTC variant, thresholds, count-only diagnostics, and per-replacement score events.
- `sttlab fluid boost --from <tag> --tag-suffix <s> --vocab-json <f> [--mode raw|word] [--window 30] [--ctc 110m|06b] [--vocab-cbw x] [--vocab-min-similarity y]`. The output goes to `home/fluid/<tag><s>/`, with `<mid>.boost.json` diagnostics.
- Run outputs: `~/STTLabData/run1/home/fluid/parakeet-{ultra-v2,v3-v1}+x-*` (private).
- FluidAudio prints rescorer replacements (transcript words) at debug level to stdout. Filter the output to the `mNN: windows=` lines.
