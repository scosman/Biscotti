# Judge: vocabulary-boost swaps

You judge word swaps made by a custom-vocabulary booster (CTC rescoring) on private meeting transcripts from a speech-to-text engine. At each spot the booster replaced a span of words with a vocabulary term the user supplied.

Each item in your batch file has:
- `id`
- `term`: the vocabulary term.
- `baseline`: the original transcript around the spot; the replaced span is in `[[ ]]`.
- `boosted`: the same text after the swap; the term is in `[[ ]]`.
- `reference`: a strong cloud model's transcript of the same audio, about 8 s on each side. Good but not perfect; timing approximate, so the matching words may be anywhere in it.

## Per item, decide

First work out what the speaker actually said at the `[[ ]]` spot (reference + context + common sense). Then:

- `said_term`: `yes` (the term or a form of it was said here) | `partial` (part of it) | `no` | `unclear`.
- `baseline_error`: how wrong the baseline `[[ ]]` span is versus what was said, on the `matters` scale:
  - `none`: correct (ignore case and punctuation).
  - `low`: close enough; a reader gets the same meaning (plural/singular, tense, hyphenation, joined/split compound, spelling variant, numerals vs words, small name-spelling variant).
  - `medium`: meaning unclear, or a minor fact wrong or missing.
  - `high`: a name, term, number, negation, decision or action item wrong or lost; or words missing, invented or garbled so the sentence misleads.
- `boosted_error`: the same scale for the boosted `[[ ]]` span. If the booster replaced several words with the term, the dropped words count against it. A term inserted where it was not said is usually `medium` or `high`.
- `better`: `boosted` | `baseline` | `both_ok` | `both_wrong` | `unclear`.
- `change_kind`:
  - `term_fix`: put the term where it truly belongs, replacing a real error.
  - `term_form`: put the term where it belongs, but the baseline was already close enough (form/spelling only).
  - `term_wrong`: put the term where it does not belong (false replacement).
  - `collateral`: the term may belong, but neighbouring words were lost or damaged.
  - `other`.
- `confidence`: `high` | `medium` | `low`.

Judge each item yourself. Do not write code or rules that decide labels.

## Glossary (correct forms in these meetings; the reference can be wrong on these)

{GLOSSARY}

Spelling and casing of names count: a wrong spelling or casing of a product name is at least `low` (e.g. "foo bar" or "Foobar" for a product named FooBar). An unrelated word in place of the name is `high`.

## Output

Write ONE JSON array to `{OUTPUT}`: one object per item, in input order, keys exactly `id`, `said_term`, `baseline_error`, `boosted_error`, `better`, `change_kind`, `confidence`. Every input id exactly once. Work in chunks of about 30 and append as you go. A short script to read chunks or check that the output ids equal the input ids is fine; delete it before you finish.

## Privacy

Private meetings. Read only `{INPUT}` and this prompt. Do not create any file other than `{OUTPUT}`. Your final reply must contain **numbers only**: items judged, and counts of `change_kind`. Never print transcript text, terms or names in your reply.
