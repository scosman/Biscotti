# Backlog: Parakeet Custom Vocabulary

Open items to decide or dismiss with the user in the final Backlog phase. Items B1–B4 are carried forward from `specs/projects/fluid_v2` (same branch, `scosman/fluid_v2`); that project's Phase 11 and Phase 12 stay open until these are closed here. Cross-project items that are not for this branch stay in `specs/backlog.md`.

- [ ] **B1 — Cohere transcript mode: verbatim vs clean (product decision).** From fluid_v2 `backlog.md` B1.
  Cohere 2.0 supports `transcriptMode: .verbatim` (FluidAudio default) or `.clean`; we hard-code `.verbatim` in `Packages/Transcription/Sources/Transcription/Fluid/CohereAdapter.swift` (fluid_v2 functional spec §4.4: research reported clean mode dropping real clauses — not tested on our meetings). Clean mode removes fillers and stutters (easier to read, closer to Whisper) but can drop real content. Possible check: add a `--transcript-mode` override to `sttlab fluid run` (like `--mel-chunk-context`), run Cohere clean on the run 1 workspace, judge it with Cohere verbatim, and decide.

- [ ] **B2 — Human hardware pass for the Fluid engines.** From fluid_v2 Phase 11 ("docs and manual-test-step definitions are done; the hardware pass is pending").
  A human runs the `tx_fluid_*` manual-test steps on real hardware, including the XPC first-load check and this project's new steps (`tx_fluid_parakeet_vocab`, `tx_fluid_parakeet_ctc_upgrade`), and commits `ManualTestApp/Results/manual_test_results.json`. Agents cannot do this step. Until it is done, `make manual-tests-check` stays red (expected).

- [ ] **B3 — Re-pin FluidAudio to a tagged release.** From fluid_v2 (`// TODO` in `Packages/Transcription/Package.swift`; `results/parakeet.md` open items).
  FluidAudio is pinned to upstream revision `21da845`. Re-pin to a tagged `FluidInference/FluidAudio` release that contains it when one ships, then do a quick STTLab re-run (CLAUDE.md rule), including the vocabulary parity check from this project. The earlier fork pin note in `results/parakeet.md` is already resolved (the pin is upstream now).

- [ ] **B4 — Non-English quality is not tested.** From fluid_v2 `results/parakeet.md` open items.
  All 16 STTLab meetings are English. Cohere and Parakeet quality on non-English meetings is not measured. Parakeet vocabulary boosting is English-only (the CTC 110M model is English-only; functional spec §3). Decide whether to add non-English test meetings, or accept the risk and close.

- [ ] **B5 — Local-LLM check of the `(A/B)` prompt sentence (human run).**
  Functional spec §8 asks to test the new `IntelligencePrompts` sentence with the local model on one transcript that has `(original/term)` markers: the summary must not contain `(…/…)` forms and should use the right term where context makes it clear. Agents cannot run the local LLM (`make test-ai` is developer-run only), so Phase 3 shipped the sentence and unit tests only. Found in the Phase 3 code review.
