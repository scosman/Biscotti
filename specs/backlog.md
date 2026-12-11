# Backlog: Known Issues and Follow-ups

Cross-project items that are not part of an active spec project. Each item says where its evidence lives. When an item becomes a project or task, link it here and tick it off.

## Transcription

- [ ] **Cohere word confidence is always 0.**
  - In the saved STTLab Cohere run, all 123,020 words have confidence 0, so the app clamps them to 0.01. The fluid_v2 spec expects the mean CTC posterior from FluidAudio's `CohereWordAligner` (`exp(mean score)`), and `CohereAdapter` passes `timing.confidence` through.
  - The cause is not traced: FluidAudio's aligner at our pin, the pipeline path that copies tokens, or the STTLab run.
  - Impact: anything that uses word confidence gets nothing useful for Cohere, and FluidAudio's confident-word gate in vocabulary boosting never acts.
  - Evidence: `specs/projects/fluid_v2/results/vocab_explore.md` §10.4 (branch `scosman/parakeet_vocab_explore`).

- [ ] **Vocabulary for Cohere** (after the confidence fix).
  - Retry CTC boosting on Cohere with the `specs/projects/parakeet_vocab/eval_method.md` method. Without confidence it was strongly net negative (29 big fixes vs 335 big damages on a sample).
  - Alternative: a learned **swap list** — a map from known mishearings to terms (e.g. a common mishearing → the jargon term), built from judged Parakeet or Cohere errors, applied only where the audio fit is good.
  - Evidence: `specs/projects/parakeet_vocab/results.md` §5.

- [ ] **Proper validation of the Parakeet vocabulary gate.** The shipped thresholds were tuned and checked on the same 16 meetings (meeting-parity cross-validation only). Options (choose one or more):
  - leave-one-meeting-out cross-validation;
  - leave-terms-out cross-validation;
  - select 10 new meetings and test on them (judged, `eval_method.md`);
  - bootstrap error bars on the scores.

  Evidence: `specs/projects/parakeet_vocab/results.md` §4.

- [ ] **Optional: report the long-meeting findings to FluidAudio** (public issue [#1151](https://github.com/FluidInference/FluidAudio/issues/1151), counts only).
  - Possible findings to share: whole-meeting batch use; their confident-word gate at 0.99 is too lenient for us (0.9 plus a replacement-score floor works); the two-tier replace / show-both idea.
  - It is public, so it needs the user's OK first.
