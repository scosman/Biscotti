---
status: complete
---

# Results Summary (evidence for this project)

Counts only. Full report: `specs/projects/fluid_v2/results/vocab_explore.md` on branch `scosman/parakeet_vocab_explore` (commits `8c17f26` … `1904170`). Private data: `~/STTLabData/run1/h2h-vocab-boost/` (Phase 8) and `~/STTLabData/run1/h2h-vocab-explore/` (this work). Method: `eval_method.md`.

## 1. Why Phase 8 failed

- FluidAudio's `RescoringResult.wordRange` indexes FluidAudio's own word grouping; our splice applied it to `FluidWordBuilder`'s word list.
- The lists differ because Parakeet emits a number as a bare `" "` token plus digit pieces. FluidAudio starts a new word there; our builder joined the digits to the previous word.
- FluidAudio's list had 6–75 more words per meeting; the first mismatch was within the first 28–1,936 words.
- **494 of 519 (95%) Phase 8 replacements were spliced onto the wrong words** (median offset 22 words, max 71).
- The same builder bug joins numbers to the previous word in every Parakeet transcript: 614 of 121,223 words in the Ultra corpus (376 for v3).
- After the digit fix, the two word lists still differ by 11–12 words across the corpus (punctuation-only boundary tokens), so splicing by FluidAudio's index stays unsafe.

## 2. Settings explored (automatic metric, before judging)

- Parakeet v3 is not better than Ultra for boosting.
- Strict FluidAudio thresholds (cbw 0, minSimilarity 0.7) removed about 3/4 of the replacements without better precision.
- 30 s windows were slightly better than one whole-meeting rescore.
- CTC 0.6B (2.2 GB) was not better than CTC 110M (98 MB) after gating, and it rescores about 3× slower.
- Rescore time (debug build): about 15–80 s per meeting with 110M.

## 3. First judged test (725 swaps, weak per-meeting vocabulary)

Ungated: 165 big fixes vs 165 big damages. The strongest signal was word probability: < 0.9 → 127 big fixes vs 61 big damages; ≥ 0.9 → 38 vs 104. 3-character terms never helped. This vocabulary was mostly one word pair, so it is used only as a secondary check.

## 4. Realistic test: global list of 31 jargon terms on all 16 meetings (574 judged Parakeet Ultra swaps)

Scored with the `eval_method.md` weights:

| Method | Replaced: fix big | fix small | damage small | damage big | Shown `(a/b)` | Shown: fix big | Shown: damage big | Score | Score on §3 data |
|---|---|---|---|---|---|---|---|---|---|
| No gate | 87 | 239 | 18 | 213 | 0 | – | – | −1,184 | −879 |
| Length ≥ 4 | 85 | 231 | 15 | 158 | 0 | – | – | −653 | −307 |
| Length + probability < 0.9 | 59 | 179 | 6 | 62 | 0 | – | – | +74 | +357 |
| Hand gate (+ fit > −1, freq ≤ 1) | 38 | 141 | 1 | 23 | 0 | – | – | +277 | +473 |
| Tuned, replace only | 39 | 123 | 0 | 13 | 0 | – | – | +350 | +323 |
| Show both for all | 0 | 0 | 0 | 0 | 505 | 85 | 158 | +197 | +369 |
| Hand gate + show both | 38 | 141 | 1 | 23 | 194 | 34 | 69 | +343 | +617 |
| **Tuned two-tier (ship)** | 39 | 123 | 0 | 13 | 194 | 40 | 54 | **+456** | +542 |

- Tuned two-tier: HIGH = term ≥ 4 chars, probability < 0.9, term fit > 0. LOW = not HIGH, term ≥ 4 chars, probability < 0.99, term fit > −1.5, original frequency ≤ 5.
- The +456 is a training score. Meeting-parity cross-validation: held-out +98 and +221 (best possible +207 and +274); both folds picked similar thresholds. The score is flat near the optimum.
- The §3 data is not independent (same meetings; one word pair is in both vocabularies).
- About 14 `(a/b)` markers per meeting (range 4–28).
- Second-judge agreement: 89% on win / loss / tie.

## 5. Other findings

- **Automatic CamelCase aliases** ("FooBar" + "foo bar"): 725 swaps, 358 big damages, net −1,365. Not used.
- **Cohere + the same pipeline:** on 450 of 1,142 swaps, 29 big fixes vs 335 big damages. Cohere is already right at 77% of the changed spots, and its word confidences are all 0. That disables FluidAudio's own confident-word gate and any probability gate. Not viable until the confidence bug is fixed (backlog).
- **Parakeet + vocabulary vs Cohere without vocabulary**, term hits on the 31 terms (1,144 reference occurrences): Ultra 694; Ultra + replace tier 825; Ultra + both tiers 932 visible; Cohere 864. Cohere's overall WER is still about 2 pp better (5.6% vs 7.7%). Parakeet vocabulary helps Parakeet users; it does not make Parakeet better than Cohere.
