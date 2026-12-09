# Backlog: Fluid v2

Open items to decide or dismiss before the project closes (see Phase 12).

- [ ] **B1 — Cohere transcript mode: verbatim vs clean (product decision)**
  Cohere 2.0 supports `transcriptMode: .verbatim` (FluidAudio default) or `.clean`; we hard-code `.verbatim` in `Packages/Transcription/Sources/Transcription/Fluid/CohereAdapter.swift` (functional spec §4.4: research reported clean mode dropping real clauses — not yet tested on our meetings). Clean mode removes fillers/stutters (nicer to read, closer to Whisper) but may drop real content. Check later, if Cohere stays a candidate: add a `--transcript-mode` override to `sttlab fluid run` (like `--mel-chunk-context`), run Cohere clean on the run 1 workspace, judge it alongside Cohere verbatim, and decide. Raised by the user 2026-12-09 during the Phase 5 runs.
