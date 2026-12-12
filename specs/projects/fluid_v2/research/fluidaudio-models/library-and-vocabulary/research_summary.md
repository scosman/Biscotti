# FluidAudio Library State (v0.17.7 → v0.18.6) and Custom Vocabulary

## Bottom Line

For a Parakeet engine, FluidAudio v0.18.6 is a **drop-in upgrade** from the v0.17.7 the October research studied. The TDT batch API (`AsrManager.transcribe(_:decoderState:language:)`) is source-compatible, and the `ASRResult`/`TokenTiming` output is unchanged (still no word struct with confidence, no detected language, no segments). There is still **no common API across model families**: Parakeet TDT, Parakeet/Nemotron Unified and Cohere each have their own manager and result type, so a Parakeet-plus-Cohere engine needs two code paths. Packaging improved: `TTS` and `Diarizer` are now opt-out traits. Two things did not change: the opt-out only works from a tools-6.2 consumer manifest (Biscotti is at 6.0), and every ASR model repo still downloads from unpinned HF `main`.

**Custom vocabulary works for Parakeet (TDT and Unified), not for Cohere.** It is a post-decode CTC rescoring pass using a second 97.5 MB English CTC model. Its accuracy is still being tuned upstream and is unmeasured on long-form or meeting audio. Releases are weekly, and patch releases change default behaviour, so pin an exact version.

## Key Findings

- **API: additive only for TDT batch.** A diff of every `public` declaration under the ASR, Shared and registry sources found no removals, only defaulted new parameters. New on TDT: `setWindowHandler`/`WindowProgress` (per-window partial text), `BatchWindowReuseContext`, `ASRConfig.resamplerQuality`, `seamTimingRealignment`. The README and GettingStarted.md **still show calls that do not compile** (`configure(models:)`, `transcribe(samples, source:)`). [api-and-output-changes.md](./api-and-output-changes.md)
- **No common protocol across families.** The only public ASR protocols are for streaming. Unified gained `transcribeDetailed(_:) -> ASRResult` (so the October "no ASRResult/confidence for Unified" is outdated); its timings are still emission-only. Cohere's `CoherePipeline.TranscriptionResult` has text and `tokenIds` but **no timings and no detected-language output**, even with `language: nil`. [api-and-output-changes.md §1, §3](./api-and-output-changes.md)
- **Seam timing fix helps SpeakerKit.** Since v0.18.0 (#975, default on), seam tokens take their timing from the window that heard them away from its edge. The old behaviour put up to about −300 ms bias on word ends near window edges and created fake gaps at 15 s seams, which could trigger SpeakerKit's 0.15 s split. [LongTranscription.md "Seam Timing"](https://github.com/FluidInference/FluidAudio/blob/v0.18.6/Documentation/ASR/LongTranscription.md)
- **Cancellation and progress.** TDT batch was already cooperatively cancellable in v0.17.7 (`Task.checkCancellation` in the chunk loop and decoder), and it still is. Cohere gained cancellation in v0.18.6 (#1239). Unified has none. Progress: only TDT has `transcriptionProgressStream`. [api-and-output-changes.md §4](./api-and-output-changes.md#4-progress-cancellation-errors)
- **Packaging.**
  - New traits `TTS` and `Diarizer` (plus `NemoTextProcessing`); `traits: []` gives an "ASR/VAD only" build.
  - The opt-out needs a **tools-6.2 consumer manifest**. `Packages/Transcription` and STTLab are at 6.0, so Biscotti currently links everything.
  - C++ `FastClusterWrapper` is still unconditional.
  - The Rust xcframework went v0.3.1 → v0.3.4, still a static lib, so there is still no nested dylib to sign.
  - New: the LFM3-Audio code weak-imports Apple's macOS-27 `CoreAI` when the SDK has it. This is not behind a trait, and a launch-crash workaround for older OSes was needed (#1083). It is dormant under Biscotti's Xcode 26.3 pin (inference). [packaging-and-downloads.md §1](./packaging-and-downloads.md)
- **Downloads.**
  - Custom directory: same API and the same last-path-component rewrite. `CtcModels` has the same quirk.
  - Revision pinning: still `main` for all ASR repos (only `.diarizer` and `.phonon25` are pinned). Use `ModelRegistry.revisionOverrides`. The vocab-JSON fallback now honours overrides, and a revision mismatch now forces re-download.
  - Progress: `AsrModels.download` still restarts 0→1 per model file; `CtcModels` now reports one sequence.
  - Robustness: download resume (#1090) and corrupt-bundle re-download (#1150).
  - Cohere has no model-specific downloader; use generic `ModelHub.download(Repo.cohereTranscribe2…)`. [packaging-and-downloads.md §2](./packaging-and-downloads.md#2-model-download-control)
- **Stability.**
  - Cadence: 7 releases in 6 weeks (v0.18.0 2026-10-28 → v0.18.6 2026-12-08), 171 commits, bus factor about 1–2. A release with default changes was shipped as a patch on purpose ("release as a patch, not 0.19.0").
  - Silent default changes: seam-gap repair threshold 1.5 s → 0.5 s, seam timing, vocabulary floors, Cohere decoder and compute units.
  - #1239's IOSurface fix is **Cohere-only** (decode-step outputs exhausted IOSurfaces "after a few thousand steps"). TDT avoids that failure mode by reusing `outputBackings`.
  - OS/chip-specific ANE regressions recur. One example: CTC on the ANE decoded all blanks on M1/M4 + macOS 27.0.1, which silently disabled boosting until v0.18.1.
  - 11 open issues, none an open crash, leak, download or packaging bug. [stability-and-releases.md](./stability-and-releases.md)
- **Custom vocabulary support.**
  - **Parakeet TDT batch:** yes, through the public `VocabularyBoostingSession.rescore(text:tokenTimings:audioSamples:)` on the `ASRResult`. This was already public in v0.17.7; October missed it because v0.17.7's docs showed a nonexistent `transcribe(…, customVocabulary:)`.
  - **Unified batch:** yes, through `configureVocabularyBoosting` + `transcribeDetailed`.
  - **Cohere:** no.
  - **Decode-time TDT biasing:** not implemented. A community `TdtDecisionBias` proposal (#1180) has no maintainer reply. [custom-vocabulary.md §1–2](./custom-vocabulary.md)
- **How boosting behaves.**
  - Needs a second model (CTC 110M, 97.5 MB, English-only) and runs a CTC pass over the whole audio.
  - Replaces words with the canonical term when CTC evidence and string similarity agree. It does not rewrite timings; `RescoringResult.wordRange`/`tokenRange` tell the host where to splice.
  - Never throws.
  - Terms under 3 characters are dropped (Biscotti keeps 2-character names).
  - At Biscotti's 11–40 terms, the acoustic "rescue" pass is off and `minSimilarity` is 0.55.
  - Every published number is on ~15 s clips. Independent testing (#1151, 500 dictations) shows it is now deterministic and faster (77 ms median), but it still makes wrong lookalike swaps ("brands" → "beads"). [custom-vocabulary.md §3–5](./custom-vocabulary.md)

## Details

- [api-and-output-changes.md](./api-and-output-changes.md): per-family API table, TDT batch diff with verbatim signatures, new config flags, output shape (TDT/Unified/Cohere), progress/cancellation matrix, docs-vs-source gaps. Read before writing the engine.
- [packaging-and-downloads.md](./packaging-and-downloads.md): manifest diff, traits vs Biscotti's tools 6.0, CoreAI weak import, signing surface, directory quirk, revision pinning, progress, download robustness, Cohere download path. Read for build, CI and model-download planning.
- [stability-and-releases.md](./stability-and-releases.md): release timeline, silent default changes, memory/IOSurface behaviour per family, OS/chip regressions, open issues. Read to set the pinning and upgrade policy and the hardware test matrix.
- [custom-vocabulary.md](./custom-vocabulary.md): mechanism, support matrix, verbatim usage and types, thresholds, cost (incl. 1 h memory estimate), quality evidence, Biscotti mapping. Read when deciding whether the FluidAudio engine ships with custom vocabulary.

## Open Questions / Gaps

- **Not compiled or run.** All API-compatibility claims come from declaration diffs, not a build. This is a Linux session with no Swift toolchain.
- **Can a tools-6.2 `Packages/Transcription` depend on argmax-oss-swift's 6.0 manifest?** Expected yes, but I could not confirm it (forums.swift.org unreachable). A one-line `make build` experiment would answer it.
- **Which Xcode SDK first ships `CoreAI`.** Not checked. It only matters when Biscotti moves off Xcode 26.3.
- **Boosting on 1-hour meeting audio:** time, memory (about 230 MB audio + about 185 MB log-probs, estimated) and accuracy are unpublished. Needs the live test.
- **CTC 110M Core ML license:** probably CC-BY-4.0 (third-party listing + NVIDIA NGC). The HF card could not be opened because huggingface.co is blocked in this session.
- **Closed issues between the tags** were read from commit subjects and release notes, not issue by issue. The open-issue snapshot is one page fetched once.
- Peak RAM and first-load ANE compile time on a Mac for TDT are still unpublished (unchanged from October).

## Sources

- [FluidAudio @ v0.18.6](https://github.com/FluidInference/FluidAudio/tree/v0.18.6) (`c95fd7a`, 2026-12-08) and [@ v0.17.7](https://github.com/FluidInference/FluidAudio/tree/v0.17.7) (`503b4bd`, 2026-10-07): primary source. Both cloned and diffed, plus `git log v0.17.7..v0.18.6` (171 commits).
- [FluidAudio releases](https://github.com/FluidInference/FluidAudio/releases): v0.18.0–v0.18.6 notes, fetched 2026-12-08.
- [Documentation/ASR/CustomVocabulary.md @ v0.18.6](https://github.com/FluidInference/FluidAudio/blob/v0.18.6/Documentation/ASR/CustomVocabulary.md), [LongTranscription.md](https://github.com/FluidInference/FluidAudio/blob/v0.18.6/Documentation/ASR/LongTranscription.md), [Cohere.md](https://github.com/FluidInference/FluidAudio/blob/v0.18.6/Documentation/ASR/Cohere.md), [Benchmarks.md](https://github.com/FluidInference/FluidAudio/blob/v0.18.6/Documentation/Benchmarks.md): library docs at v0.18.6 (known to lag source in places).
- Issues [#1151](https://github.com/FluidInference/FluidAudio/issues/1151) (independent boosting re-measurement), [#1193](https://github.com/FluidInference/FluidAudio/issues/1193), [#1180](https://github.com/FluidInference/FluidAudio/issues/1180), [open issue list](https://github.com/FluidInference/FluidAudio/issues?q=is%3Aissue+is%3Aopen): fetched 2026-12-08.
- [SE-0450 Package traits](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0450-swiftpm-package-traits.md), [Apple `Trait` docs](https://developer.apple.com/documentation/packagedescription/trait): traits are SwiftPM 6.1+.
- [arXiv:2406.07096](https://arxiv.org/abs/2406.07096): NeMo CTC word spotter, the basis of the boosting method.
- Prior research: `specs/research/stt-engine-swap/fluidaudio/` (v0.17.7, October 2026). Biscotti: `Packages/Transcription/Package.swift`, `Packages/BiscottiKit/Sources/Vocabulary/VocabularyLimits.swift`.
