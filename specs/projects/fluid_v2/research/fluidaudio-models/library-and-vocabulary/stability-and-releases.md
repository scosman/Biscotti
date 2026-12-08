# FluidAudio v0.18.x: Release Cadence, Behaviour Changes, Memory, Open Issues

This builds on `specs/research/stt-engine-swap/fluidaudio/integration-and-packaging.md` §3 (v0.17.7 maturity).

---

## 1. Cadence

Tag dates come from `git log -1 --format=%cs <tag>` on the clone.

| Tag | Date | Headline (from [release notes](https://github.com/FluidInference/FluidAudio/releases)) |
|---|---|---|
| v0.17.7 | 2026-10-07 | (October research baseline) |
| v0.18.0 | 2026-10-28 | New models: Nemotron Unified 0.6B, Nemotron 3.5 Transcribe Lite, Bark 3.0. TTS and Diarizer become traits. Cohere 256-slot decoder. Vocabulary-rescoring decisions on results |
| v0.18.1 | 2026-11-01 | `VocabularyBoostingSession.Thresholds`. CTC mel moved to CPU (all-blank CTC on M1/M4 + macOS 27.0.1). Streaming token revisions |
| v0.18.2 | 2026-11-01 | Download resume. >4 GiB audio files. Several **default changes** (below) |
| v0.18.3 | 2026-11-07 | `CtcModels` progress. Tokenizer next to custom-dir CTC models. Streaming seam fixes |
| v0.18.4 | 2026-11-19 | `ASRConfig.resamplerQuality`. Corrupt-bundle re-download. Vocabulary rescue floors on by default |
| v0.18.5 | 2026-11-28 | `BatchWindowReuseContext`. Vocabulary replacement locations. Batch honours the vocabulary similarity floor |
| v0.18.6 | 2026-12-08 | Cohere Transcribe 2.0 / 2.0 Nano. Cohere long-form chunking options. Cohere IOSurface drain and cancellation (#1239) |

- **Seven releases in six weeks**, the same weekly rhythm as before. There are 171 commits between v0.17.7 and v0.18.6. By subject: about 73 touch ASR, about 53 touch TTS, and 18 are README showcase additions.
- **Version numbers carry no compatibility signal.** Commit `fix(build): podspec to 0.18.2 (release as a patch, not 0.19.0)` shows that a release with default-behaviour changes was deliberately shipped as a patch.
- **Bus factor is unchanged (about 1–2).** Of the 171 commits, 88 are authored as "A&W" and 7 as "Alex-Wengg". The next contributor has 6 (`git log --format=%an`).
- Still 0.x. The library now spans more ASR families (adding Nemotron Unified, Nemotron 3.5 Lite, LFM3-Audio, Cohere 2.0), more TTS engines and diarizers.

## 2. Breaking and behaviour changes that matter to a batch-ASR host

**API:** none for the TDT batch path (see [api-and-output-changes.md §2](./api-and-output-changes.md#2-parakeet-tdt-batch-path-asrmanager-additive-only-source-compatible)). Every new parameter has a default.

**Defaults that changed silently** (same call, different output):
- `ASRConfig.seamTimingRealignment = true` (v0.18.0, #975). Seam-token timings change. This is an improvement.
- `ASRConfig.seamGapRepairMinGapSeconds` went from 1.5 s to **0.5 s** (#1061). The repair pass now re-decodes more gaps, which can change text.
- "Recovers dropped opening speech" in long-form v3 (#1056, v0.18.2).
- Vocabulary boosting: "no longer gives context-bias boost against a word TDT heard confidently" (v0.18.2, #1100). Rescue similarity floors "on by default" (v0.18.4, #1152). Punctuation no longer counts toward word confidence (#1153).
- Cohere: default `DecoderVariant` is `.v3`, a 256-slot cache and a *different compiled file* (v0.18.0). Encoder and decoder default to the ANE (`.cpuAndNeuralEngine`) instead of `.all` (#1046). Anti-loop filters are off for the 2.0 models (v0.18.6).
- Offline diarizer keeps overlapping speech by default (v0.18.2). Not used by Biscotti.

**Implication (inference):** a FluidAudio upgrade can change transcripts and timings with no API change. Biscotti should pin an **exact** version (`exact: "0.18.6"`) and treat each bump like a model change, re-running at least a quick STTLab subset. The October advice stands, and the evidence for it is now stronger.

## 3. Memory and resource behaviour

- **#1239 (merged for v0.18.6) is Cohere-only.** The commit is `fix(asr/cohere): drain IOSurface outputs per decode step and honour cancellation (#1237) (#1239)`. Source comment in `CoherePipeline.swift`: "Each step autoreleases IOSurface-backed outputs (the logits and 2·L cache tensors); without draining them per step a long run exhausts IOSurface allocation after a few thousand steps (#1237)." Before v0.18.6, a 1-hour Cohere job could crash partway through. The Parakeet TDT path was not part of this fix.
- **Parakeet TDT** does not wrap predictions in `autoreleasepool`, but it reuses Core ML output buffers through `MLPredictionOptions.outputBackings` (`TdtModelInference.swift`, extended to the joint's top-K outputs in #1168, v0.18.5). This avoids per-step output allocation, which was the failure mode Cohere hit. FluidAudio's own 1-hour Earnings-22 runs exercise this path. Inference: no IOSurface exhaustion risk is known for TDT, but nobody has published a measurement.
- **Same IOSurface class of bug elsewhere:** Canary (`CanaryManager.swift`: "drain per step or long runs exhaust IOSurface allocation (crash)"), the Nemotron-3 diarizer, and the offline diarizer's `embedSpans` (#1148). These are all fixed. The bug class recurs per new model family, so a new FluidAudio back-end should be soak-tested on a multi-hour run before it ships.
- **Cohere GPU memory trap (#1045, fixed by default):** under `.all`, "the process keeps ~10 GB more memory resident after the first `transcribe` (12.4 GB footprint in #1045, M5 Pro, macOS 26.6)". With the default ANE placement, "the footprint stays near 130 MB for the whole run". Do not override `encoderComputeUnits` to `.all` in Biscotti.
- **Long files:** `AudioConverter` no longer has a 4 GiB buffer cap and "converts files as they are read" (#1021). TDT's URL path above 30 s remains disk-backed (~1.2 MB working set, per the doc comment).

## 4. OS- and chip-specific regressions (a recurring risk)

Several v0.18.x fixes were for Core ML / ANE behaviour that changed with an OS update or differs by chip:
- `fix(ctc): run the CTC MelSpectrogram on the CPU (#1079)`. The `CtcModels.melSpectrogramConfiguration()` comment says: "With the Neural Engine allowed, macOS 27.0.1 on M1 Pro and M4 Max places part of it there, and those features make the encoder emit blank for every frame (#1074)." This **silently disabled vocabulary boosting** on those machines until v0.18.1.
- Nemotron encoders needed new exports "so the M2 Neural Engine compiles the English encoder" (#1170) and "so M2/M3 Neural Engines compile the encoder" (#1145).
- Kokoro TTS: "the GPU route aborted in MPSGraph on macOS 27.0.1" (v0.18.3 notes).

Implication (inference): Biscotti's hardware matrix (macOS 15 / 26 / 27 × M1–M5) is a real test dimension for whichever model ships. A model the maintainers validated only on M5 Pro / macOS 26–27 may fail to compile, or decode blanks, on an M1 / macOS 15 machine. The live test should include the oldest supported chip.

## 5. Open issues (snapshot 2026-12-08)

The [open issue list](https://github.com/FluidInference/FluidAudio/issues?q=is%3Aissue+is%3Aopen) has **11 open issues**. October had 25.
- None is an open crash, leak, download, cancellation or packaging issue.
- ASR-relevant: #1237 (Cohere 2.0 word timestamps + cross-KV precompute; owned by the Cohere subtopic), #1194 (*streaming* Parakeet Unified drops 3–5 s after a pause; not the batch path), #1193 and #1151 (vocabulary boosting quality; see [custom-vocabulary.md](./custom-vocabulary.md)), #1180 (proposed decode-time bias hook for TDT v3; no maintainer response).

Limits of this snapshot: it is one listing page, fetched once. Closed issues fixed between the tags were taken from commit subjects, not from reading each issue.

## Sources

- `git log v0.17.7..v0.18.6` and tag dates from a clone of [FluidInference/FluidAudio](https://github.com/FluidInference/FluidAudio).
- [FluidAudio releases](https://github.com/FluidInference/FluidAudio/releases), v0.18.0–v0.18.6 notes, fetched 2026-12-08.
- [Open issues](https://github.com/FluidInference/FluidAudio/issues?q=is%3Aissue+is%3Aopen), fetched 2026-12-08.
- Source @ v0.18.6: `ASR/Cohere/CoherePipeline.swift`, `ASR/Parakeet/SlidingWindow/TDT/Decoder/TdtModelInference.swift`, `ASR/Canary/CanaryManager.swift`, `ASR/Parakeet/SlidingWindow/CustomVocabulary/WordSpotting/CtcModels.swift`.
