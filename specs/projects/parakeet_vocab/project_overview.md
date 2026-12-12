---
status: complete
---

# Parakeet Custom Vocabulary

Add custom vocabulary back to Parakeet Ultra on the `fluid_v2` branch, at ship quality.

The fluid_v2 Phase 8 gate failed (1.2% precision), and Parakeet shipped without custom vocabulary. A re-investigation on branch `scosman/parakeet_vocab_explore` found that the failure was mostly our bug: our splice applied FluidAudio's word indices to a different word list, so 95% of replacements landed on the wrong words. After that fix, and with a two-tier gate tuned with an LLM-judged, user-value scoring system, boosting is clearly net positive on our 16-meeting corpus.

This project:

- Fixes the word-builder and word-index bugs (they also affect every Parakeet transcript: numbers are joined to the previous word).
- Builds the boosting pipeline and the two-tier gate into production: a confident swap replaces the word; a less confident swap writes `(original/term)` so the reader, or the LLM summary, can decide.
- Re-enables custom vocabulary for Parakeet in the app (engine policy, model sheet, CTC model download).
- Records the scoring system and decision method so they can be reused for future models.
- Validates the finished build on all 16 STTLab meetings with each meeting's real vocabulary plus a jargon list, judged and scored with the same method.

No new research: the analysis is done. The evidence lives on `scosman/parakeet_vocab_explore` (`specs/projects/fluid_v2/results/vocab_explore.md`) and in the private STTLab workspace.

Out of scope: vocabulary for Cohere (tracked in `specs/backlog.md`), aliases, vocabulary UI changes, more gate tuning.
