# Vocabulary Boosting Results (Phase 8)

**Date:** 2026-12-10
**Gate verdict:** FAILED. Parakeet Ultra ships without custom vocabulary.

## 1. Method

### 1.1 Vocabulary assembly

Two vocabulary variants were tested, both assembled from the 16-meeting reference corpus:

- **top5-freq:** Per meeting, the 5 most common uncommon terms (not in the bundled `common_words_en.txt`, appearing >= 2 times in the reference), sorted by frequency descending.
- **top5-missed:** Per meeting, the 5 uncommon terms that baseline Ultra gets wrong most often, ranked by miss count (miss_count = reference_occurrence_count - ultra_occurrence_count).

The common-word list is the same list used by the production `Vocabulary` module. Terms were extracted from the LLM-judged reference transcripts at `~/STTLabData/run1/home/reference/`.

### 1.2 Runs

All runs used `sttlab fluid run` with the production `Packages/Transcription` Fluid engine:

| Variant | Run tag | Vocabulary | Thresholds |
|---|---|---|---|
| Baseline | `parakeet-ultra-v2+mcc-on` (from Phase 5) | None | N/A |
| top5-freq | `parakeet-ultra-v2+mcc-on+top5freq` | top5-freq | FluidAudio default |
| missed5 | `parakeet-ultra-v2+mcc-on+missed5` | top5-missed | FluidAudio default |
| missed5-strict | `parakeet-ultra-v2+mcc-on+missed5-strict` | top5-missed | cbw=0, minSimilarity=0.7 |

### 1.3 Analysis pipeline

1. **WER:** `sttlab analyze prep --challenger "fluid:<tag>"` then `sttlab analyze final` per variant. Reports saved to `~/STTLabData/run1/report-ultra-v1-baseline/`, `report-ultra-v2-top5freq/`, `report-ultra-v2-missed5/`, `report-ultra-v2-missed5-strict/`.
2. **Edit-distance classification:** Per disagreement region between baseline and boosted transcripts, word-level Levenshtein distance to the reference. Categories: correct fix (booster moved closer), wrong replacement (booster moved away), tie (same distance), no reference.
3. **LLM judging:** 2 Sonnet judges over all 505 missed5 disagreement regions. Labels: `better` (baseline/boosted/both_ok/unclear/both_wrong), `matters` (high/medium/low), `change_kind` (term_correct/term_wrong/collateral/other). Decisions at `~/STTLabData/run1/h2h-vocab-boost/decisions/judge_A.json` and `judge_B.json`.

## 2. Results

### 2.1 WER (STTLab analyze)

| Variant | WER | Sub | Ins | Del | Delta vs baseline |
|---|---|---|---|---|---|
| Baseline | 7.72% | 4102 | 1523 | 4288 | — |
| top5-freq | 7.72% | 4102 | 1523 | 4288 | +0.00pp |
| missed5 (default thresholds) | 8.13% | 4507 | 1559 | 4374 | +0.41pp |
| missed5-strict (cbw=0, minSim=0.7) | (see §4) | — | — | — | +0.13pp (edit-distance estimate) |

STTLab WER was not completed for the strict variant (the LLM judging phase is too slow for a one-off experiment). The edit-distance estimate uses full-text word-level Levenshtein against the reference corpus; it overestimates absolute WER but the relative delta is directionally valid. All 14 boosted meetings are worse; none improved.

### 2.2 Replacement counts

| Variant | Meetings with vocabularyApplied=True | Notes |
|---|---|---|
| top5-freq | 0/16 | All 80 terms already correct in baseline |
| missed5 | 16/16 | — |
| missed5-strict | 14/16 | m03 and m13 detected as non-English; boosting skipped |

### 2.3 Edit-distance classification (missed5, default thresholds)

| Category | Count |
|---|---|
| Correct fixes (booster closer to ref) | 5 |
| Wrong replacements (booster farther from ref) | 406 |
| Ties (same distance) | 93 |
| No reference | 1 |
| **Total** | **505** |
| **Precision** | **5/411 = 1.2%** |

### 2.4 LLM judge verdict (missed5, default thresholds)

2 Sonnet judges, all 505 regions:

| Label | Count |
|---|---|
| better=baseline | 470 |
| better=boosted | 14 |
| better=both_ok | 12 |
| better=unclear | 7 |
| better=both_wrong | 2 |

Medium+high impact: baseline 394, boosted 3.

| change_kind | Count |
|---|---|
| term_wrong | 410 |
| collateral | 73 |
| term_correct | 17 |
| other | 5 |

### 2.5 Disagreement regions per meeting (missed5)

| Meeting | Regions |
|---|---|
| m01 | 15 |
| m02 | 12 |
| m03 | 6 |
| m04 | 19 |
| m05 | 10 |
| m06 | 32 |
| m07 | 34 |
| m08 | 18 |
| m09 | 73 |
| m10 | 64 |
| m11 | 29 |
| m12 | 29 |
| m13 | 2 |
| m14 | 31 |
| m15 | 72 |
| m16 | 59 |

## 3. Splice check

Examined all 73 `collateral` regions (regions where the LLM judges flagged non-vocabulary words changed, dropped or shifted):

- 66/73: boosted transcript has fewer words than baseline (multi-word span replaced by single-term).
- 7/73: same word count, different text.
- 0/73: boosted transcript has more words.

The collateral damage is from FluidAudio's replacement spans, not a splice bug. The `VocabularyRescorer` replaces multi-word spans (2+ words) with a single vocabulary term. Our `FluidVocabularyBooster.splice` faithfully maps `wordRange` from the rescorer's output. The word-index alignment between our `FluidWordBuilder` and FluidAudio's `buildWordTimings` was verified: both use the same boundary detection (`▁` or space prefix) and produce the same word list for Parakeet TDT output.

## 4. Threshold tuning

FluidAudio's `VocabularyBoostingSession.Thresholds` exposes:
- `cbw` (context biasing weight): default from vocab-size config (~4.5).
- `minSimilarity`: default 0.50-0.60 by vocab size.
- `marginSeconds`: default 0.5.

FluidAudio's documentation recommends `cbw: 0, minSimilarity: 0.7` for dictation ("replaces far fewer correctly heard words").

**Strict variant (cbw=0, minSimilarity=0.7):**

Run completed on 16 meetings (14 with boosting, 2 skipped — non-English detection). Edit-distance comparison against the reference corpus:

| Meeting | Base edit-dist | Strict edit-dist | Delta |
|---|---|---|---|
| m01 | 3646 | 3651 | +5 |
| m02 | 4585 | 4586 | +1 |
| m03 | 5446 | 5446 | 0 (skipped) |
| m04 | 5124 | 5128 | +4 |
| m05 | 3891 | 3893 | +2 |
| m06 | 4596 | 4602 | +6 |
| m07 | 4498 | 4505 | +7 |
| m08 | 4600 | 4602 | +2 |
| m09 | 9864 | 9886 | +22 |
| m10 | 5502 | 5524 | +22 |
| m11 | 3730 | 3743 | +13 |
| m12 | 5835 | 5845 | +10 |
| m13 | 733 | 733 | 0 (skipped) |
| m14 | 5531 | 5547 | +16 |
| m15 | 5050 | 5082 | +32 |
| m16 | 3857 | 3882 | +25 |

Pooled delta: +0.13pp (smaller than default's +0.41pp, but still net negative). Zero meetings improved. The strict thresholds reduce the damage but do not make boosting net-positive.

## 5. vocabularyApplied semantics

Per `fluid_engine.md` §11 and `functional_spec.md` §6.2, `vocabularyApplied` means whether the boosting pipeline ran for the job, not whether the rescorer made replacements:

- `true` = boosting pipeline executed (terms were used, regardless of replacement count).
- `false` = boosting skipped (non-English language, empty vocabulary, or aborted before rescore).
- `nil` = model does not support boosting (Cohere, and now Ultra with boosting disabled).

With boosting off, Ultra reports `vocabularyApplied = nil` (consistent with any non-vocabulary-capable engine).

## 6. Gate verdict

**FAILED.** Vocabulary boosting with FluidAudio's default CTC rescoring thresholds degrades WER (+0.41pp). Of 411 non-tie edit-distance decisions, only 5 moved the transcript closer to reference (1.2% precision). LLM judges confirmed: 470 regions favour baseline, 14 favour boosted. The CTC rescorer over-fires: when it replaces, it is wrong far more often than it is right.

The top-5-by-frequency vocabulary (easy terms) produced 0 replacements — all 80 terms were already correct. The rescorer correctly detected them and skipped replacement. The problem is with harder terms: the rescorer's similarity and CTC score thresholds are too permissive.

**Outcome:** Ultra ships without custom vocabulary. `SpeechEngine.parakeet.supportsCustomVocabulary = false`. The CTC model is not downloaded. The booster infrastructure (`FluidVocabularyBooster`, splice, `VocabularyBoostingSession` integration, STTLab `--vocab-json`/`--tag-suffix`/`--vocab-cbw`/`--vocab-min-similarity` CLI flags) is preserved for future threshold tuning.

## 7. Update (2026-12-11)

The `parakeet_vocab` spec project (`specs/projects/parakeet_vocab/`) restored vocabulary boosting for Parakeet Ultra. The fluid_v2 failure was caused by applying the rescorer's `wordRange` (computed from raw decoder tokens) to our `FluidWordBuilder` word list. The fix: feed the rescorer one `TokenTiming` per `FluidWord`, so its `wordRange` indexes our words directly. Combined with a two-tier confidence gate (HIGH replaces, LOW writes `(original/term)`), validation passed. See `parakeet_vocab/results.md` and `parakeet_vocab/eval_method.md` for the evidence and method.

## 8. Paths

| Artifact | Location |
|---|---|
| Baseline WER report | `~/STTLabData/run1/report-ultra-v1-baseline/metrics.json` |
| top5-freq WER report | `~/STTLabData/run1/report-ultra-v2-top5freq/metrics.json` |
| missed5 WER report | `~/STTLabData/run1/report-ultra-v2-missed5/metrics.json` |
| missed5-strict WER report | `~/STTLabData/run1/report-ultra-v2-missed5-strict/metrics.json` |
| Disagreement regions | `~/STTLabData/run1/h2h-vocab-boost/regions_missed5.json` |
| LLM judge batches | `~/STTLabData/run1/h2h-vocab-boost/batches_missed5/` |
| Judge decisions | `~/STTLabData/run1/h2h-vocab-boost/decisions/judge_A.json`, `judge_B.json` |
| Vocabulary files | `~/STTLabData/run1/h2h-vocab-boost/vocab_top5.json`, `vocab_missed5.json` |
| Run outputs | `~/STTLabData/run1/home/fluid/parakeet-ultra-v2+mcc-on+{top5freq,missed5,missed5-strict}/` |
