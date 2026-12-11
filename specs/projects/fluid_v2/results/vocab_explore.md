# Parakeet Custom Vocabulary: Re-investigation (2026-12-11)

Branch: `scosman/parakeet_vocab_explore`. Fast exploration, not a spec phase. Follows `vocabulary.md` (Phase 8 gate FAILED).

## 1. Verdict

1. **The Phase 8 gate did not measure FluidAudio boosting.** A bug in our splice put 95% of the replacements on the wrong words.
2. **After the fix, ungated boosting is about break-even and slightly net negative.** An LLM judge (§7) found 165 big wins and 165 big losses (110M CTC, 30 s windows).
3. **A simple gate makes it clearly net positive:** replace only when the TDT word probability is < 0.9 and the term has ≥ 4 characters. On 16 meetings: **127 big wins vs 49 big losses, 73 small wins vs 15 small losses.** It holds on both halves of the corpus, on 13 of 14 meetings, and on 24 of 27 terms. This is the candidate configuration to ship (§7.4). It needs one more validation on a realistic vocabulary.
4. **We found a second bug that users can see now:** Parakeet transcripts join numbers to the previous word ("about5"). The fix is on this branch. It will be integrated after this analysis.

**Update (§10):** a realistic global jargon list confirms the gate. It needs one more condition: a term-fit score > −1 and the original word not used confidently elsewhere. The result is 38 big wins vs 23 big losses and 141 small wins vs 1 small loss (net +204), against −525 without a gate. Automatic aliases are harmful. CTC boosting is not viable on Cohere (no word confidence; net strongly negative).

The automatic metric in §4 is too strict. It counts close-enough form swaps and reference spelling differences as wrong. Use §7 for decisions; §4 is kept for the record.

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

With the automatic metric (the §7.3 judge view reverses this conclusion for TDT probability), per-replacement features that we logged: TDT word probability, rescorer original and replacement scores, term length, and whether the original words are in `common_words_en.txt`. No single gate or simple combination goes above about 60% precision with useful recall:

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

## 6. Recommendations (updated after §7)

1. **Integrate the `FluidWordBuilder` digit fix** (§3) as a `/spec task`. It touches `Packages/Transcription`, so the `tx_*` steps must be marked not-run. They are already not-run.
2. **Re-enable Parakeet custom vocabulary behind the gate**, as a `/spec` project or task:
   - word-level tokens to the rescorer (the splice fix);
   - 30 s windows;
   - the 110M CTC model (98 MB; better net result than 0.6B at about a third of the rescore time);
   - default thresholds;
   - accept a replacement only if the min TDT word probability over the span is < 0.9 and the term has ≥ 4 letters or digits.
3. **Before shipping, validate on a held-out realistic vocabulary:** names, products and company terms of 4+ characters, as users enter them. Include terms the model already gets right. Use the same judge protocol. Thresholds 0.9 and 4 come from this data. The meeting-split check (§7.4) is encouraging, but the data is not independent.
4. Report the long-meeting findings to FluidAudio #1151 (counts only). Their built-in confident-word gate is at 0.99; our data says 0.9.
5. A local-LLM verifier is not needed for a first version. Keep it as a later improvement for the remaining false swaps.

### 6.1 Caveats

- One judge per swap (Sonnet). On an 80-swap overlap, a second judge agreed on win/loss/tie for 71/80 (89%) and on `better` for 68/80.
- The terms that the model already gets right were judged on a sample (60 of 327).
- One decode run per configuration. The gate thresholds were chosen on this data.

## 7. LLM judge analysis (severity-weighted)

### 7.1 Method

- Every accepted replacement from two runs (Ultra, 30 s windows; CTC 110M and CTC 0.6B; `vocab_missed5`): 665 unique swaps. Plus a sample of 60 of 327 swaps from `vocab_top10` (terms Ultra already gets right).
- Each swap shows the judge the term, about 30 words of baseline context with the span marked, the same text after the swap, and the reference text for ±8 s.
- The judge decides what was said. Then it rates each version's span on the earlier `matters` scale, reworded for this test: `none` (correct), `low` (close enough: plural, tense, hyphen, compound, spelling variant), `medium` (meaning unclear or a minor fact wrong), `high` (a name, term, number or action wrong or lost, or words invented or garbled). It also labels `change_kind` and `said_term`.
- **Big win** = baseline medium/high → boosted none/low. **Big loss** = the reverse. **Small win/loss** = low ↔ none. Weighted net uses weights none 0, low 1, medium 3, high 6.
- 8 Sonnet judges, about 90 swaps each; 1 second judge on 80 swaps for agreement. Data: `~/STTLabData/run1/h2h-vocab-explore/` (private).

### 7.2 Ungated results

Rows = baseline error, columns = boosted error (none / low / medium / high):

| CTC 110M (593 swaps) | none | low | medium | high |
|---|---|---|---|---|
| **none** | 6 | 125 | 35 | 106 |
| **low** | 92 | 20 | 11 | 13 |
| **medium** | 60 | 9 | 4 | 10 |
| **high** | 88 | 8 | 1 | 5 |

| Run | Big wins | Big losses | Small wins | Small losses | Weighted net |
|---|---|---|---|---|---|
| CTC 110M | 165 | 165 | 92 | 125 | −122 |
| CTC 0.6B | 73 | 100 | 76 | 26 | −164 |
| Known terms (`top10` sample, 110M) | 0 | 40 | 0 | 13 | −225 |

- The judge says the term was really said at 51% of the 110M swaps (302 of 593). The automatic metric said 34%.
- Change kinds (110M): term_fix 167, term_form 130, term_wrong 269, collateral 15, other 12.
- For known terms, 59 of 60 swaps are false replacements.

### 7.3 What separates good swaps from bad swaps

110M, ungated, by feature (n / big wins / big losses / weighted net):

| Feature | Bucket | n | Big wins | Big losses | Net |
|---|---|---|---|---|---|
| TDT min word probability | < 0.7 | 124 | 45 | 13 | +138 |
| | 0.7–0.9 | 231 | 82 | 48 | +179 |
| | ≥ 0.9 | 238 | 38 | 104 | −439 |
| Term length (letters/digits) | 3 | 132 | 0 | 33 | −229 |
| | 4 | 164 | 40 | 59 | −138 |
| | 5 | 220 | 119 | 47 | +339 |
| | 6+ | 77 | 6 | 26 | −94 |
| Original words all common | — | see §4.2: weak | | | |

- **TDT confidence is the strong signal.** When Parakeet was confident (≥ 0.9), the booster usually overwrote a correct word. When it was unsure, the booster usually fixed a real error.
- **3-character terms never helped** (0 big wins). This matches FluidAudio #702.
- The 6+ character result is mostly one term (53 swaps, net −111), so it is not a length effect.
- Span length (1 vs 2 words) does not matter.

### 7.4 Gate: TDT probability < 0.9 and term ≥ 4 characters

| Run | Kept | Big wins | Big losses | Small wins | Small losses | Weighted net |
|---|---|---|---|---|---|---|
| CTC 110M | 293 of 593 | **127** | **49** | 73 | 15 | **+410** |
| CTC 0.6B | 164 of 289 | 53 | 21 | 64 | 14 | +180 |
| Known terms (`top10` sample) | 6 of 60 | 0 | 2 | 0 | 2 | −17 |

Robustness (110M, gated):

- First half (m01–m08): 55 big wins vs 16 big losses, net +209. Second half (m09–m16): 72 vs 33, net +201.
- 13 of 14 meetings with gated swaps are net positive. 24 of 27 terms are net zero or positive. The 3 negative terms are −25, −18 and −11.
- Only the judge's high-confidence labels: 107 big wins vs 34 big losses, net +388.
- The gate removes 209 of 269 false replacements and keeps 128 of 167 real fixes.
- Known terms: if the sample is representative, about 33 swaps across 16 meetings remain, with about 11 big losses. This is small, but it is the main residual risk.

Rough recall: the gated 110M run makes about 200 wins (big and small). The automatic count of term occurrences that the baseline missed is 473, so the gate fixes about 40% of them.

## 8. Code on this branch and how to reproduce

- `FluidWordBuilder`: bare-boundary fix plus a test (product fix).
- `FluidVocabularyBooster.boostExperiment` (SPI): `TokenMode.raw|word`, optional windowing, CTC variant, thresholds, count-only diagnostics, and per-replacement score events.
- `sttlab fluid boost --from <tag> --tag-suffix <s> --vocab-json <f> [--mode raw|word] [--window 30] [--ctc 110m|06b] [--vocab-cbw x] [--vocab-min-similarity y]`. The output goes to `home/fluid/<tag><s>/`, with `<mid>.boost.json` diagnostics.
- Run outputs: `~/STTLabData/run1/home/fluid/parakeet-{ultra-v2,v3-v1}+x-*` (private).
- FluidAudio prints rescorer replacements (transcript words) at debug level to stdout. Filter the output to the `mNN: windows=` lines.

## 9. Why do we have our own word builder?

### 9.1 What FluidAudio gives us

At our pin, FluidAudio has **two** grouping implementations, with the same boundary rule ("a token with a leading `▁`/space, or the first piece after an empty word, starts a new word"):

- Public: the free function `buildWordTimings(from: [TokenTiming]) -> [WordTiming]` (`AsrTypes.swift`). It returns only `word`, `startTime` and `endTime`. It has no confidence and no token range.
- Internal: `VocabularyRescorer.buildWordTimings`. It also returns the token range and the min confidence. The rescorer's `wordRange` indexes this list.

### 9.2 What `FluidWordBuilder` adds (fluid_engine.md §5)

1. **Word end = end of the last speech piece**, not of trailing punctuation (functional spec §4.2). Parakeet can time a period up to 3.3 s late. Speaker attribution uses word times.
2. **Probability** = mean of the speech-piece confidences. The app and SpeakerKit `WordTiming` need it. FluidAudio's public `WordTiming` has no confidence.
3. **No punctuation-only words:** a boundary token that holds only punctuation (`" -"`, `" '"`) is joined to the previous word. FluidAudio makes it a word of its own. Punctuation-only words would reach SpeakerKit and the transcript as separate words.
4. **Monotonic times** after seam realignment.
5. It skips `<unk>`.

Items 1, 2 and 4 need the token-to-word membership that the public FluidAudio function does not return. So "just use FluidAudio's builder" means losing those rules, or regrouping the tokens ourselves anyway.

### 9.3 Is it a bug farm?

- It is small (about 140 lines, pure, 19 unit tests), and it shipped one real bug: the bare-boundary case. The tests used invented tokens (`"▁3"`) instead of what Parakeet really emits (`" "`, `"3"`). The bug came from a wrong assumption about the token format, not from the extra rules.
- The real risk is **two implementations that must agree**. Display only needs our builder to be correct. The boosting splice needed it to match FluidAudio word for word, and nothing tested that. After the digit fix, the two still differ by 11–12 words across the 16 meetings (Ultra in 5 meetings, v3 in 7), because of rule 3. So a splice by raw-token `wordRange` would still be wrong in about half of the meetings.
- Cohere is not affected (0 differences): `CohereAdapter` gives one token per word.

### 9.4 Recommendation

1. **Keep `FluidWordBuilder`**, because its rules are product requirements. Make it a thin layer over FluidAudio's boundary rule:
   - Adopt FluidAudio's grouping rule exactly, including the bare-boundary case.
   - Keep only the documented differences (punctuation merge, speech end, probability, monotonic times).
2. **Add a conformance test:** a token-stream fixture recorded from real Parakeet output (synthetic text, or a public clip; not private meetings) that covers bare `" "` + digits, `" -"`, `" '"`, decimals and acronyms. Assert that our word boundaries equal `FluidAudio.buildWordTimings` except for the documented punctuation merges. When we bump FluidAudio, this test catches rule changes.
3. **Never splice by FluidAudio's word index.** Give the rescorer one token per `FluidWord` (the `TokenMode.word` path), so the indices are ours by construction. Alternatively, map through `tokenRange`. Remove the raw-token path when boosting is integrated.

## 10. Realistic jargon vocabulary (global list, 2026-12-11)

The first test vocabulary was weak: most active terms were one word pair, plus fillers and contractions. The second test uses one **global list of 31 real jargon terms**, applied to all 16 meetings: product, model and company names, codewords, and technical jargon. The list was chosen with the user from reference candidates. Terms are not listed here (private). Judged by 10 Sonnet judges on the same scale as §7, with a glossary of correct spellings. 1,183 swaps were judged.

### 10.1 Parakeet Ultra, global list, CTC 110M, 30 s windows

| Gate | Swaps | Big wins | Big losses | Small wins | Small losses | Net |
|---|---|---|---|---|---|---|
| None | 574 | 87 | 213 | 239 | 18 | −525 |
| Term ≥ 4 chars | 505 | 85 | 158 | 231 | 15 | −215 |
| + word probability < 0.9 | 319 | 59 | 62 | 179 | 6 | +127 |
| + term fit (`replacementScore`) > −1 | 251 | 50 | 30 | 162 | 1 | +251 |
| + original word used ≤ 1× confidently elsewhere | 211 | 38 | 23 | 141 | 1 | +204 |

- Without a gate, a real global list is strongly net negative. 3-character acronyms and terms that sound like common words do most of the damage.
- With the gate, it is net positive. Most wins are "small": the term was already heard as a close misspelling (codeword, product-name casing or spacing), and the booster writes the exact form. The user values exact spelling of names.
- The remaining big losses come mostly from terms that are compounds of common words or short names: 2-word common phrases replaced by a compound brand, and a short name heard as a common word.
- "Original is a common English word" is **not** a good filter. It removes as many wins as losses (gated: +68 with only common originals, +136 with only uncommon originals).
- Multi-word all-common spans: balanced (net +11). Not a useful filter.

### 10.2 Automatic CamelCase aliases

Aliases generated by splitting CamelCase terms (for example "FooBar" → "foo bar") made it much worse: 725 swaps, 358 big losses, net −1,365. An alias made of two common words matches ordinary speech everywhere (one term alone: 96 big losses). **Do not use automatic aliases.**

### 10.3 Honest uncertainty band

With three bands on the same data (apply = the gate above; maybe = probability < 0.97, term fit > −2, original used ≤ 3×; drop = the rest):

| Band | Swaps | Big wins | Big losses | Small wins | Small losses |
|---|---|---|---|---|---|
| Apply | 175 | 33 | 18 | 118 | 0 |
| Maybe | 149 | 26 | 40 | 71 | 6 |
| Drop | 250 | 28 | 155 | 50 | 12 |

In the maybe band, the original is more often right, but 26 big errors have the right term as the alternative. That is about 9 marked places per meeting. Showing the original with the term as an alternative recovers those 26 without the 40 losses.

### 10.4 Cohere Transcribe (same pipeline)

The CTC session is engine-independent, so it runs on Cohere's word timings too. On a sample of 450 of 1,142 swaps: 29 big wins, 335 big losses, net −1,697. Cohere already gets most of these terms right, so the booster mostly damages them.

**Every Cohere word has confidence 0** (clamped to 0.01) in our output, so no probability gate can work. The best gate without probability (term fit > −1, original not a common word) is about break-even (+7). **Not viable for Cohere** unless Cohere word confidence is fixed. This is a separate bug: `CohereAdapter` does not get confidences.

### 10.5 Two-tier gate: replace vs. show both

Proposal from the user: a high-confidence swap replaces the word. A lower-confidence swap writes both forms as plain text in the existing word, `(original/term)`. Everything else is dropped. A low-tier "damage" leaves the original visible, so it costs much less than a high-tier damage, and a low-tier "fix" still gives the reader and the LLM the right word.

Outcome states (Parakeet Ultra, global 31-term list, 574 judged swaps; fix/damage big = medium/high ↔ none/low):

| Tier | Swaps | Fix big | Fix small | Both wrong | Both OK | Damage small | Damage big |
|---|---|---|---|---|---|---|---|
| No gate (all) | 574 | 87 | 239 | 6 | 11 | 18 | 213 |
| HIGH → replace | 211 | 38 | 141 | 2 | 6 | 1 | 23 |
| LOW (L2) → `(orig/term)` | 194 | 34 | 78 | 2 | 4 | 7 | 69 |
| Dropped (with L2) | 169 | 15 | 20 | 2 | 1 | 10 | 121 |
| LOW (L1, stricter) → `(orig/term)` | 113 | 21 | 48 | 1 | 3 | 5 | 35 |
| Dropped (with L1) | 250 | 28 | 50 | 3 | 2 | 12 | 155 |

- HIGH: probability < 0.9, ≥ 4 chars, term fit > −1, original used confidently ≤ 1× elsewhere.
- L2: not HIGH, ≥ 4 chars, probability < 0.97, term fit > −3.
- L1: not HIGH, ≥ 4 chars, probability < 0.97, term fit > −2, original used confidently ≤ 3× elsewhere.

With L2, about 12 markers per meeting (range 4–35). The low tier nearly doubles the big fixes that reach the reader (38 → 72). The cost is 69 places where a wrong alternative is shown next to the correct original.

### 10.6 Scored tuning of the two-tier gate

User-value weights per outcome. "User" is the user's first proposal; "tweaked" adds small fixes and damages and a small cost for markers that change nothing:

| Outcome | HIGH (replace), user | HIGH, tweaked | LOW `(orig/term)`, user | LOW, tweaked |
|---|---|---|---|---|
| Fix, big | +6 | +6 | +3 | +3 |
| Fix, small | 0 | +2 | 0 | +0.5 |
| Both wrong / both OK | 0 | 0 | 0 | −0.5 |
| Damage, small | 0 | −3 | 0 | −0.5 |
| Damage, big | −10 | −10 | −1 | −1 |

Grid search over word probability, term fit, original-word frequency and term length for each tier (about 30,000 combinations), on the global-list data (574 swaps). Checked on the earlier `missed5` data (593 swaps, a different vocabulary) and by meeting-parity cross-validation.

**Tuned gate (tweaked weights):**

- HIGH, replace: term ≥ 4 chars, word probability < 0.9, term fit > 0.
- LOW, `(orig/term)`: not HIGH, term ≥ 4 chars, word probability < 0.99, term fit > −1.5, original used confidently ≤ 5× elsewhere.

| Data | Tier | Swaps | Fix big | Fix small | Both wrong / OK | Damage small | Damage big |
|---|---|---|---|---|---|---|---|
| Global list | HIGH | 180 | 39 | 123 | 0 / 5 | 0 | 13 |
| Global list | LOW | 194 | 40 | 90 | 3 / 4 | 3 | 54 |
| Held-out `missed5` | HIGH | 133 | 57 | 51 | 0 / 8 | 7 | 10 |
| Held-out `missed5` | LOW | 160 | 81 | 30 | 2 / 6 | 12 | 29 |

Scores (tweaked weights; global / held-out):

| Gate | Global | Held-out |
|---|---|---|
| Tuned | **+456** | +542 |
| Tuned, HIGH only (no LOW tier) | +350 | +323 |
| Earlier hand gate + LOW (L2) | +343 | +617 |
| Tuned, HIGH term fit > −0.5 | +411 | +619 |
| Tuned, HIGH term fit > 0.5 | +443 | +517 |

- The score is flat near the optimum: small threshold changes move it by under 10%. Cross-validation by meeting parity picks similar thresholds in both folds (HIGH probability 0.85–0.9, fit −1 to 0.5; LOW probability 0.97–0.99, fit −2 to −1.5). Both folds are positive on the held-out half.
- The LOW tier adds about +100 (global) to +220 (held-out).
- The original-word frequency rule is not needed in HIGH once term fit > 0.
- Markers: about 14 per meeting on the global list (range 4–28).
