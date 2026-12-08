# Research Plan: FluidAudio Model Shortlist

## Goal

Choose which models the `fluid_v2` project carries into its live hardware test (the STTLab run on 16 real meetings). The test picks the one model the FluidAudio engine ships with. This research runs during `/spec new_project` for `specs/projects/fluid_v2/`, before the functional spec. It should name a shortlist of 2–4 models with reasons, and flag any model that can't work with Biscotti's pipeline.

**Date context:** today is 2026-12-08. FluidAudio v0.18.6 was tagged today. Cohere Transcribe 2.0 and 2.0 Nano were released 2026-12-07.

**Prior research (October 2026) to build on, not redo:** `specs/research/stt-engine-swap/` (start at `summary.md`). In particular:
- `fluidaudio/` covers FluidAudio v0.17.7: the API, `TokenTiming` output, contract mapping and packaging.
- `stt-models-and-paywall/` covers the model landscape, the leaderboard, timestamps and licenses.

Read the relevant parts first. Report what has **changed** since then, and confirm or correct the earlier findings. Don't rewrite them.

**Hard requirements from Biscotti's pipeline.** These are fixed, not open questions:
- **Word-level start/end times in absolute seconds.** SpeakerKit aligns words to speakers, with a 0.15 s word-gap split rule. A model with no word timings is unusable until it has them.
- **Punctuation and casing.** The UI and the LLM use the text verbatim.
- **1-hour meetings** must run in one job (chunking inside the library is fine).
- **License** must allow free redistribution in an app. Models are downloaded at runtime into our own models folder.
- **Apple Silicon, macOS 15+.** It runs inside a hardened-runtime XPC service.

**What we compare against:** today Biscotti ships Whisper large-v3-turbo (WhisperKit, the default) and Apple `SpeechTranscriber` (opt-in on macOS 26+). On our 16 meetings, Apple had 9.9% WER and Whisper 9.3%. Apple made about 2.2× as many errors that matter, mostly on technical terms (`specs/projects/apple_stt_validation/results/overview.md`). Biscotti also has custom vocabulary for Whisper (prompt tokens). Apple has none.

## Run

- Model: claude-opus-5-5 (the current session model; not the frontier tier, so no step-down)
- Web tools: WebSearch (built-in) for search. Fetching depends on the agent's toolset: WebFetch, or the Exa/Tavily MCP fetch and extract tools (load them with ToolSearch).
- FluidAudio source: public. Clone read-only with `GIT_LFS_SKIP_SMUDGE=1 git clone --depth 1 --branch v0.18.6 https://github.com/FluidInference/fluidaudio <scratch dir>`. Clone into a scratch directory outside the repo (for example under `/tmp/claude-0/`), not into `/home/user/Biscotti`. Read real signatures from source, because the docs have lagged the code before.

## Subtopics

- [x] Parakeet family in FluidAudio — which TDT variant (v2 / v3 / ultra / redux / phonon2, plus Unified) is the best Parakeet candidate today
- [x] Cohere Transcribe 2.0 and Nano — quality, word-timestamp roadmap (#1237), long-form behaviour, resource cost
- [ ] FluidAudio library state and custom vocabulary — what changed in the library since v0.17.7, and which models support vocabulary boosting
- [x] Wider model landscape (Dec 2026) — any other open model that FluidAudio runs now, or will soon, that belongs on the shortlist

## Focus Details

### Parakeet family in FluidAudio

Which Parakeet variant should represent the Parakeet family in the live test? Cover every TDT variant FluidAudio v0.18.6 offers: v2 (English), v3 (25 European languages), `ultra`, `redux`, `phonon2`, and any newer one, plus Parakeet Unified EN. For each, find:
- **Accuracy:** WER on meeting-style audio (AMI) and on long-form audio (FluidAudio's 1-hour Earnings-22 runs, and the leaderboard's long-form tab). Use independent numbers where they exist.
- **Output quality:** punctuation and casing, and the quality of word timings (80 ms grid; Unified's early word end times).
- **Languages and license:** language coverage, and the license for each variant. Unified was flagged as NVIDIA Open Model License.
- **Resources:** speed and memory, and first-load ANE compile time on a Mac if anyone has published one.
- **Chunk seams:** the status of the 15 s chunk-seam bugs (dropped clauses at low SNR or crosstalk, all-blank final windows, glued words). Are they fixed, open or new since v0.17.7? This was the main open risk in the October research.

End with a recommended Parakeet pick, and possibly a runner-up. Out of scope: Cohere (its own subtopic), and library-level changes that aren't specific to a model (library subtopic).

### Cohere Transcribe 2.0 and Nano

Can Cohere Transcribe 2.0 or 2.0 Nano work for Biscotti, and when?
- **Quality:** Cohere's claims vs independent results. Cover the Open ASR Leaderboard (AMI and long-form tabs), any independent meeting or long-form tests, and FluidAudio's own benchmarks of its Core ML port, including any quality loss from INT8 or FP16 quantization.
- **Word timestamps:** the most important question here. FluidAudio does not yet export the 2.0 alignment-head timestamps. Read issue #1237 and any related PRs or branches. Who is working on it, what Core ML contract is proposed, and what timeline signals are there? The issue mentions a community member's `CohereTimingHeads` benchmark that recovered speaker attribution. Find out what it shows about timing accuracy (ms error vs Parakeet's ~80 ms). Also check what Cohere's upstream (`transformers` or Cohere's repo) produces for word timestamps, and how accurate it is.
- **Long-form behaviour:** 35 s windows with a 5 s overlap, stitched at the longest common token run. Also the 256-slot decoder cache limit ("dense 35 s window" truncation, `cappedWindows`), and the anti-loop and repetition behaviour.
- **Other capabilities:** language detection, and verbatim vs clean mode (which suits meeting transcripts?).
- **Resources and licensing:** speed and memory per FluidAudio's tables (Nano ~80 MB RSS, full 2.0 ~4.2 GB, FP16-only 3.7 GB download). Licensing and gating: was the March model's Hugging Face gating carried over to 2.0, and can the FluidInference Core ML repos be downloaded without a login?

End with: Nano vs full, and whether either belongs on the shortlist assuming #1237 lands. Out of scope: Parakeet variants, and other model families.

### FluidAudio library state and custom vocabulary

What changed in FluidAudio between v0.17.7 (October research) and v0.18.6 that affects a production engine?
- **API changes:** for the batch ASR path (`AsrManager` / `AsrModels`, `CoherePipeline`, any new unified entry point). Is there now a common protocol across model families, or a separate API per family?
- **Output shape:** do word-level structs now exist alongside `TokenTiming`? Is there language output?
- **Model download control:** a custom directory, revision pinning (the October research found unpinned HF `main`), and progress reporting.
- **Packaging:** the SPM manifest and tools-version, whether the TTS, diarizer and Rust targets can still be avoided, binary targets, and anything that affects hardened-runtime signing.
- **Stability:** release cadence and breaking changes in 0.18.x, cancellation support, memory behaviour (the IOSurface fix in #1239), and open crash or leak issues.
- **Custom vocabulary:** which model families support vocabulary boosting in v0.18.6 (for example `VocabularyBoostingSession`, CTC-based boosting for TDT, or Unified only), and how it is used. This matters because Biscotti's Apple engine has no custom vocabulary and the Whisper engine does.

Out of scope: per-model accuracy comparisons (Parakeet and Cohere subtopics), and models outside FluidAudio (landscape subtopic).

### Wider model landscape (Dec 2026)

Since October 2026, has any open STT model appeared or improved that FluidAudio runs today, or has announced or has in progress, and that could beat Parakeet or Cohere 2.0 for English-first meeting transcription with word timestamps?
- **Leaderboard:** check the current Open ASR Leaderboard (short-form AMI and long-form tabs) for changes since the 21-10-2026 snapshot in `specs/research/stt-engine-swap/stt-models-and-paywall/model-landscape.md`.
- **FluidAudio's other families:** Canary, Nemotron, SenseVoice, any new additions, and any re-added Qwen3-ASR.
- **New entrants:** for example new NVIDIA, Kyutai or Moonshine releases.

Only list candidates that meet the hard requirements (word timestamps above all), or are close to meeting them. One short paragraph per candidate, with a verdict: shortlist, watch, or exclude. Out of scope: deep dives on Parakeet or Cohere (their own subtopics), and runtimes other than FluidAudio, except a one-line note if a strong model runs only elsewhere.
