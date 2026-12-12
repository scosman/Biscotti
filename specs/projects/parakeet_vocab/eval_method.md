---
status: complete
---

# Evaluation Method: Vocabulary Boosting (reusable)

How we decide whether a vocabulary-boosting setup helps users, and how we tune its gates. Use it again for a new STT model, a new FluidAudio version, a new CTC model, or a different engine (for example Cohere after its confidence bug is fixed; see `specs/backlog.md`).

Tools: `experiments/STTLab/scripts/vocab_eval/` (`extract.py`, `judge_prompt_template.md`, `score.py`) and `sttlab fluid boost`. All data stays in the private STTLab workspace. Commit counts only; never commit transcript text, terms or meeting titles.

## 1. Principles

- **Judge the actual swaps, not WER.** Boosting changes a few hundred words in about 120,000, so WER cannot see it. An automatic term-count metric was also misleading in both directions (§8). Every changed spot is judged by an LLM with context and a reference.
- **Weight by user value.** A confident wrong replacement that removes a correct word costs much more than a wrong marker next to a correct word. A real fix of a badly wrong word is worth much more than a spelling fix.
- **Severity matters.** A fix of a badly wrong word (big) is not the same as a fix of a close spelling (small).
- **Tune only what the judged data can tell you.** The judged swaps come from one booster setup. Gate thresholds on logged features can be tuned from them. Booster settings (`cbw`, `minSimilarity`, window size, CTC model) change *which* swaps are proposed, and each new setting needs a new judging pass.

## 2. Data and runs

1. A saved STTLab run with tokens (`home/fluid/<tag>/<mid>.json`), decoded once.
2. `sttlab fluid boost --from <tag> --tag-suffix <s> --vocab-json <file> --mode word --window 30 [--ctc 110m|06b] [--vocab-cbw x] [--vocab-min-similarity y]` runs only the boosting step on the saved tokens (no decode). It writes the boosted run and `<mid>.boost.json` with count-only diagnostics and one event per accepted replacement: `wordStart`, `wordEnd`, `originalScore`, `replacementScore`, `minProbability`, `termIndex`.
3. A baseline run with the same tokens and no vocabulary (`--vocab-json` with `{}`), so the word list matches the events' word indices.
4. **Check `spanMismatches == 0`** in the diagnostics. Non-zero means the rescorer's word indices do not match our words (the Phase 8 bug).

## 3. Vocabulary

A weak vocabulary gives a misleading result. The first test (5 terms per meeting picked from the reference by "Ultra misses it") was mostly one word pair, fillers and contractions.

- Use a **realistic list**: product, model and company names, people, codewords and technical jargon, as a user would enter them, with correct spelling and casing.
- Use one **global list for all meetings** (as users do), plus each meeting's real assembled vocabulary (attendees, companies, uncommon calendar words). A term is then active in meetings where it is never said, which tests false swaps.
- Include terms the model already gets right, to measure damage.
- Mine candidates from the reference with counts (reference vs model) and let the user pick and spell them. The reference also misspells names. Record the correct forms in the judge glossary.

## 4. Judging

1. `extract.py` makes one region per unique swap: the term; about 30 words of baseline context on each side with the replaced span in `[[ ]]`; the same text with the term in `[[ ]]`; and the reference text for ±8 s. It shuffles and splits into batches of about 118.
2. One Sonnet judge per batch, with `judge_prompt_template.md`, filled with `{GLOSSARY}` (correct spellings and known reference errors), `{INPUT}` and `{OUTPUT}`. Labels:
   - `said_term`: yes / partial / no / unclear.
   - `baseline_error`, `boosted_error`, each on the `matters` scale:
     - `none`: correct.
     - `low`: close enough, same meaning (plural, tense, hyphen, compound, spelling or casing variant of a name).
     - `medium`: meaning unclear, or a minor fact wrong or missing.
     - `high`: a name, term, number, negation, decision or action item wrong or lost; or words invented or garbled.
   - `better`, `change_kind`, `confidence`.
3. Judges reply with counts only and write only their decisions file. Check the work folder for stray files after each run.
4. **Agreement check:** a second judge on a random overlap of about 80 swaps. Target ≥ 85% agreement on win / loss / tie. Measured: 89%.

## 5. Outcome states and weights

Per swap, with severity values none 0, low 1, medium 3, high 6, from the baseline severity `b` and the boosted severity `o`:

| State | Rule |
|---|---|
| Fix, big | `b` ≥ medium and `o` ≤ low |
| Fix, small | otherwise `b` > `o` |
| Damage, big | `b` ≤ low and `o` ≥ medium |
| Damage, small | otherwise `o` > `b` |
| Both wrong | equal, both ≥ medium |
| Both OK | equal, both ≤ low |

Each swap goes to one tier: **replace** (HIGH), **show both** as `(original/term)` (LOW), or **drop**. A dropped swap scores 0. User-value weights:

| State | HIGH: replace | LOW: `(original/term)` |
|---|---|---|
| Fix, big | +6 | +3 |
| Fix, small | +2 | +0.5 |
| Both wrong | 0 | −0.5 |
| Both OK | 0 | −0.5 |
| Damage, small | −3 | −0.5 |
| Damage, big | −10 | −1 |

Why: the user set the big-fix and big-damage values (+6 / −10 / +3 / −1). Small fixes need a value because they are most of the fixes (exact spelling of names). A LOW marker costs some readability even when it changes nothing. Break-even: a HIGH tier must be right on big cases more than 62% of the time; a LOW marker is worth it above about 25%.

## 6. Gate features

All are available in production without the reference:

| Feature | Definition |
|---|---|
| Term length | Count of letters and digits in the canonical term. |
| Word probability | Minimum `FluidWord.probability` over the replaced span (TDT token confidence, mean per word). |
| Term fit | `VocabularyRescorer.RescoringResult.replacementScore` (CTC per-token average log-probability of the term over the span's audio; higher is better). Missing → fails every fit rule. |
| Original frequency | Number of words in the meeting's baseline word list whose normalized text (lowercase letters and digits only) equals the normalized replaced span text, and whose probability ≥ 0.9. Counts the span itself when its words qualify. |

Features that were logged but did not help: string similarity, score margin (term fit minus original fit), span word count, "original is a common English word" (it removes as many wins as losses), multi-word all-common spans.

## 7. Tuning and validation

1. Grid search over both tiers (`score.py --grid`): HIGH word probability × term fit × original frequency × term length; LOW word probability × term fit × original frequency, or no LOW tier. About 50,000 combinations.
2. The best score on all data is a **training score** (optimistic). Report held-out scores:
   - Meeting-parity cross-validation (tune on even meetings, score odd, and the reverse).
   - Better (backlog): leave-one-meeting-out, leave-terms-out, or a new set of about 10 meetings with judging. Add bootstrap error bars.
3. Check that the score is flat near the optimum (±10% for one-step changes). A sharp peak means over-fitting.
4. Compare against fixed methods: no gate, length only, replace-only, show-both-for-all.

## 8. Decision rules

Ship a setup when the **validation** run (not the tuning data) meets all of these:

1. Total weighted score > 0.
2. The HIGH tier alone scores > 0.
3. HIGH big damage ≤ 10% of HIGH swaps.
4. No single term has a HIGH-tier score below −20. If one does, investigate it (it usually shows a gate gap, such as two common words that match a compound brand).
5. The judge agreement check passes.

If a rule fails: report the method table and per-term table to the user and decide together. Do not re-tune on the validation data without saying so.

## 9. Lessons (pitfalls seen)

- **Word-index alignment:** FluidAudio's `wordRange` indexes its own grouping of the tokens it was given. Give the rescorer one token per word so the indices are ours.
- **Automatic metrics:** term counts near a time window counted correct spelling fixes as wrong and coincidences as right. The judged precision was much higher than automatic precision (Phase 8: 1.2% automatic).
- **Weak test vocabularies:** see §3.
- **Aliases** made of common words ("foo bar" for "FooBar") match ordinary speech everywhere: net −1,365 in our test.
- **3-character terms** over-fire (per-token average score favours short terms; FluidAudio #702).
- **Engine confidence:** a probability gate needs real word confidences. Cohere's are all 0 today.
- **Privacy:** FluidAudio prints replacements (transcript words) to stdout at debug level. Filter tool output, and commit counts only.
