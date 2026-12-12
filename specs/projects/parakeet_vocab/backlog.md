# Backlog: Parakeet Custom Vocabulary

Open items to decide or dismiss with the user in the final Backlog phase. Items B1–B4 are carried forward from `specs/projects/fluid_v2` (same branch, `scosman/fluid_v2`); that project's Phase 11 and Phase 12 stay open until these are closed here. Cross-project items that are not for this branch stay in `specs/backlog.md`.

- [x] **B1 — Cohere transcript mode: verbatim vs clean (product decision).** From fluid_v2 `backlog.md` B1.
  Cohere 2.0 supports `transcriptMode: .verbatim` (FluidAudio default) or `.clean`; we hard-code `.verbatim` in `Packages/Transcription/Sources/Transcription/Fluid/CohereAdapter.swift` (fluid_v2 functional spec §4.4: research reported clean mode dropping real clauses — not tested on our meetings). Clean mode removes fillers and stutters (easier to read, closer to Whisper) but can drop real content. Possible check: add a `--transcript-mode` override to `sttlab fluid run` (like `--mel-chunk-context`), run Cohere clean on the run 1 workspace, judge it with Cohere verbatim, and decide.
  - **Decision (2026-12-11):** fix (small comparison) — add a `--transcript-mode verbatim|clean` override to `sttlab fluid run`, run Cohere both ways on 3 meetings, run an LLM analysis over each pair, and give the user an overview (in chat) of what both modes look like; commit counts only. The app default stays verbatim unless the user decides otherwise after the overview
  - **Why:** user wants to see both options on real meetings before deciding; a full 16-meeting judged evaluation is not needed for that
  - **Route:** phase run (Phase 6)
  - **Status:** closed — see this phase's commit. Comparison run on m01, m03, m09: clean removes 3.7–7.0% of words (fillers, discourse markers, stutters); no dropped clauses; a deeper word-level check found 39 substitutions (6 high, 10 medium severity), mostly in noisy audio; some favour clean. App default switched to clean (user decision, 2026-12-11). Results in `cohere_transcript_mode.md`.

- [x] **B2 — Human hardware pass for the Fluid engines.** From fluid_v2 Phase 11 ("docs and manual-test-step definitions are done; the hardware pass is pending").
  A human runs the `tx_fluid_*` manual-test steps on real hardware, including the XPC first-load check and this project's new steps (`tx_fluid_parakeet_vocab`, `tx_fluid_parakeet_ctc_upgrade`), and commits `ManualTestApp/Results/manual_test_results.json`. Agents cannot do this step. Until it is done, `make manual-tests-check` stays red (expected).
  - **Decision (2026-12-11):** user-owned — the user runs the hardware pass after all code work is done (not part of this phase's runs)
  - **Why:** hardware steps need a human; the user prefers one pass at the end. UI review of this project's changes was approved in chat on 2026-12-11
  - **Route:** phase run (Phase 6)
  - **Status:** dismissed — user-owned; the user runs the hardware pass after all code work is done.

- [x] **B3 — Re-pin FluidAudio to a tagged release.** From fluid_v2 (`// TODO` in `Packages/Transcription/Package.swift`; `results/parakeet.md` open items).
  FluidAudio is pinned to upstream revision `21da845`. Re-pin to a tagged `FluidInference/FluidAudio` release that contains it when one ships, then do a quick STTLab re-run (CLAUDE.md rule), including the vocabulary parity check from this project. The earlier fork pin note in `results/parakeet.md` is already resolved (the pin is upstream now).
  - **Decision (2026-12-11):** don't fix now — ship on revision `21da845`; the `// TODO` in `Package.swift` stays
  - **Why:** no tagged release contains the pin yet (latest tag v0.18.6 is 5 commits behind it), so re-pinning now would be a downgrade
  - **Route:** phase run (Phase 6)
  - **Status:** dismissed — no tagged release contains revision `21da845` yet; the `// TODO` in `Package.swift` tracks it.

- [x] **B4 — Non-English quality is not tested.** From fluid_v2 `results/parakeet.md` open items.
  All 16 STTLab meetings are English. Cohere and Parakeet quality on non-English meetings is not measured. Parakeet vocabulary boosting is English-only (the CTC model is English-only; functional spec §3). Decide whether to add non-English test meetings, or accept the risk and close.
  - **Decision (2026-12-11):** don't fix — accept the risk; ship on the vendors' model-card language coverage (same basis as the fluid_v2 model lock); no change
  - **Why:** user choice; no non-English test audio exists, and Whisper stays available for other languages
  - **Route:** phase run (Phase 6)
  - **Status:** dismissed — risk accepted; ship on vendor model-card coverage; Whisper stays available for other languages.

- [x] **B5 — Local-LLM check of the `(A/B)` prompt sentence (human run).**
  Functional spec §8 asks to test the new `IntelligencePrompts` sentence with the local model on one transcript that has `(original/term)` markers: the summary must not contain `(…/…)` forms and should use the right term where context makes it clear. Agents cannot run the local LLM (`make test-ai` is developer-run only), so Phase 3 shipped the sentence and unit tests only. Found in the Phase 3 code review.
  - **Decision (2026-12-11):** don't fix — ship the prompt sentence without a local-LLM test (option C)
  - **Why:** user choice; the user saw a `(original/term)` marker in a real transcript and accepts the risk for summaries
  - **Route:** phase run (Phase 6)
  - **Status:** dismissed — user accepts the risk; the prompt sentence ships with unit tests only.
