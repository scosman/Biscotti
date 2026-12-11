# Vocabulary-boost evaluation scripts

Reusable tooling for the judged, severity-weighted evaluation of vocabulary boosting (method: `specs/projects/parakeet_vocab/eval_method.md`). All data stays in the private STTLab workspace; these scripts contain no transcript text or terms.

Flow:

1. Produce boosted runs with diagnostics: `sttlab fluid boost --from <saved run tag> --tag-suffix <s> --vocab-json <vocab.json> ...` (writes `<mid>.boost.json` with per-replacement events).
2. `extract.py --workspace <ws> --out <dir> --vocab <vocab.json> --run NAME=BASE_TAG:BOOST_TAG:ENGINE ...` builds `regions.json` and judge batches (about 118 swaps each).
3. Fill `judge_prompt_template.md` (`{GLOSSARY}` = correct spellings of the terms, kept private), and run one Sonnet judge per batch: `{INPUT}` = batch file, `{OUTPUT}` = decisions file.
4. `score.py --workspace <ws> --dir <dir> --base ENGINE=BASE_TAG ...` prints outcome states and weighted scores for the gate methods, and runs the grid search with meeting-parity cross-validation.

Run with the sandbox off (the workspace is outside the repo). Print only counts when output goes to committed files.
