# Biscotti — Repo Guide

Biscotti is a native **macOS meeting recorder**: it records meeting audio (mic + system), produces on-device diarized transcripts, integrates with the calendar, and lives mostly in a menu-bar app. Private, local, Apple-silicon-only (macOS 15+).

**Current stage:** Scaffolding (Project 0) and the **Stage A foundations** are built. Beyond the scaffolding (`BiscottiKit`, `App/`, `Makefile`, `hooks-mcp`, CI, lint/format), the repo now has the `Transcription` and `AudioCapture` packages, the `DataStore` + `ManualTestKit` modules in `BiscottiKit`, the `ManualTestApp` (XcodeGen) that hosts the shared `XPCServices/BiscottiTranscriber.xpc` and `XPCServices/BiscottiLLM.xpc`, and a manual-test CI gate — all green on `lint`/`test`/`build_app`. The `LocalLLM` package (`Packages/LocalLLM`) has been graduated from `experiments/llm` with a production NSXPC transport (`BiscottiLLM.xpc`) and a `Local LLM` ManualTestApp tab. The **`llm_features` spec project** has built the app-level AI features: the `Intelligence` module in `BiscottiKit` (LLM-powered summarization + speaker-name inference), wired into `AppCore` (auto-run after transcription), `MeetingDetailUI` (Summary tab, speaker names, mapping sheet), and `SettingsUI` (AI Enhancements section with model download). The **`mcp_server` spec project** added an opt-in local MCP server: the `MCPServer` module in `BiscottiKit` (stateless Streamable HTTP on `127.0.0.1:8516`, three read-only tools over DataStore), owned by `AppCore` and surfaced as the MCP row at the end of Settings → General. The **`apple_speech_engine` spec project** added Apple Speech (`SpeechTranscriber`) as a second local STT engine beside Whisper: engine selection and recommendation policy, per-call config through the XPC boundary, `SpeechEngineManager` in `BiscottiKit` (selection, locale, downloads), the Speech to Text Model sheet (shared by Settings and onboarding), a 3-row onboarding model card (Transcription + Speaker ID + Language Model), custom vocabulary gating, and `AppleSpeechSupport` for app-side availability/locale/asset queries. The **`fluid_v2` spec project** added two FluidAudio-based STT engines — Cohere Nano and Parakeet Ultra — bringing the total to four engines (Whisper, Apple Speech, Cohere Nano, Parakeet Ultra). Recommendation is by RAM (Cohere for 16 GB+, Parakeet for <16 GB); Whisper becomes the long-tail language choice. Vocabulary boosting for Ultra initially failed (1.2% precision, `fluid_v2` Phase 8) but was restored by the `parakeet_vocab` project with a word-builder fix and a two-tier gate. Both Whisper and Parakeet now support custom vocabulary. The `sttEngineChosenByUser` flag and a sidebar upgrade prompt nudge existing default-Whisper users toward the new engines. STTLab gained `sttlab fluid` tooling for model validation. **The Stage A foundations are complete**, including the on-hardware manual-test pass for all steps, the `tx_fluid_*` steps included (`manual-tests-check` is green as of 2026-12-12). The next *product* step is the MVP (Record → Transcribe). See the roadmap (`specs/projects/initial_implementation/implementation_plan.md`).

> This file is a map. Read the specific docs below before acting; don't rely on this summary alone for decisions.

---

## Read this first, by what you're doing

- **Anything at all / new to the repo** → `specs/projects/initial_implementation/project_overview.md` (the product, formerly `app_overview.md`) + this file.
- **Designing or building a component, or asking "where does X live / what depends on it?"** → `specs/projects/initial_implementation/architecture.md`.
- **Deciding what to build next, scoping a new `/spec` project, or ordering work** → `specs/projects/initial_implementation/implementation_plan.md`.
- **Touching audio / calendar / transcription / permissions** → the matching `specs/research/<area>/README.md` (validated decisions — don't re-derive them) **and** the corresponding `experiments/<Name>/` (working reference code).
- **Changing, debugging or validating audio capture (`Packages/AudioCapture`) on real hardware** → `specs/research/audio/hardware_debugging_workflow.md`. The required loop: read the unified log + measure the recording files yourself (`Tools/aac_track_report.py`), give the human one specific scenario, re-check the numbers, and add tests that write real AAC files through the real 48 → 24 kHz path.
- **Understanding *why* the design is shaped this way / the rules it follows** → `specs/projects/library_design/functional_spec.md`.

---

## Key files and how they relate

The docs form a chain, each feeding the next:

```
specs/projects/initial_implementation/
  project_overview.md  ─►  specs/research/**  ─►  experiments/**
    (what to build)            (how — proven)         (reference code)
          │                         │                       │
          └─────────────────────────┴───────► architecture.md ─► implementation_plan.md
                                                (where it lives)   (order to build it)
```

### Product & vision (the "what" and "why")
- **`specs/projects/initial_implementation/project_overview.md`** — the original master product spec (formerly `app_overview.md`). Every feature, the UX intent, "Misc App Reqs," design style, and the stack/testing philosophy (Swift-package-first, thin app target). **Baseline for product intent** (later spec projects may refine it). Read when you need to know what a feature is supposed to do.
- **`specs/projects/initial_implementation/plan.md`** — the high-level staging (Research → Scaffolding → Library Building → App). Short; gives the big-picture sequence. `specs/projects/initial_implementation/implementation_plan.md` is the detailed version of this.

### The design — initial roadmap (the "where" and "in what order")
- **`specs/projects/initial_implementation/architecture.md`** — the **static topology**: every component (package vs. module vs. app-glue), its responsibilities (as outcomes, not interfaces), dependency DAG, granularity rationale, thin-app composition, cross-cutting conventions, and P2/P3 placement. **Deliberately shape-level — it designs *no* concrete interfaces/schemas.** Read before building or modifying any component to know its home, boundaries, and dependencies.
- **`specs/projects/initial_implementation/implementation_plan.md`** — the **build roadmap**: an ordered list of ~14 Projects (each a future `/spec new project`), with a contents list, dependencies, and risk per Project — but no internal phases (those are decided when each Project is spec'd). Read to pick/scope the next Project. Project 0 (Scaffolding) is the first.

These were authored in the `library_design` spec project. The spec skill has no top-level spec concept, so these app-level docs live in the `initial_implementation` project. Like every spec project, they are a **point-in-time record** of the initial design — **don't edit them to track later work.** Later changes to product intent, topology, or build order are captured in the spec project that makes them (`specs/projects/<name>/`); where a later project contradicts these docs, the later project wins.

### Validated research (the "how" — already proven, don't re-litigate)
- **`specs/research/README.md`** — one-page summary of all technical decisions (audio API, format, models, isolation, permissions, distribution) with a recommendations table. Start here for any technical area.
- **`specs/research/audio/README.md`** — audio capture/recording decisions. Plus `specs/research/audio/phase9_validation_findings.md` (what changed after real-hardware validation — e.g. global capture, route-change survival, ADTS AAC) and `specs/research/audio/meeting_app_bundle_ids.md` (seed watchlist data). `specs/research/audio/hardware_debugging_workflow.md` is the **how-to-validate** guide: log persistence + reading, recording-file analysis, the human-in-the-loop hardware test, and audio test rules.
- **`specs/research/eventkit/README.md`** — calendar access + the event data-availability report (informs the data model).
- **`specs/research/argmax/README.md`** — WhisperKit + SpeakerKit (STT + diarization): models, XPC isolation, custom vocab, output quirks, centroid embeddings, and the drafted questions for the ArgMax team.
- **`specs/research/permissions/README.md`** — the permissions/entitlements matrix + distribution (non-sandboxed, hardened runtime, Developer ID notarized).

These are the durable knowledge artifacts. **Consume them; don't re-derive their conclusions.** If reality contradicts one, update the doc.

### Reference code — `experiments/` (disposable; productionized later)
Each is an independent, throwaway app/package that proves a technique and leaves reference code. The roadmap's foundation-library Projects productionize these into real `Packages/`.
- **`experiments/AudioLab/`** — Core Audio taps + AVAudioEngine capture/recording, stream monitoring. Seeds `AudioCapture` (+ `Recording`/`MeetingDetection`).
- **`experiments/EventKitLab/`** — EventKit access, filtering, snapshotting, conference-link detection. Seeds `Calendar`.
- **`experiments/ArgMaxKit/`** — SPM library wrapping STT+diarization behind `processAudio`, with a CLI harness. Seeds `Transcription`. (Already an SPM package: `swift build && swift test`.)
- Each ships a **`VALIDATION.md`** — the manual hardware test script that was run; results were folded back into the research docs. Read when productionizing that area.

### Process & planning records — `specs/projects/`
Spec-driven-development artifacts (see the `spec` skill). Mostly historical context.
- **`specs/projects/initial_implementation/`** — the app-level product and design docs: `project_overview.md` (master product spec, formerly `app_overview.md`), `architecture.md` (codebase topology), `implementation_plan.md` (build roadmap), and `plan.md` (high-level staging). Point-in-time — don't edit to track later work (see above).
- **`specs/projects/library_design/`** — how the architecture and implementation plan were produced: `project_overview.md` and **`functional_spec.md`** (the design brief: depth contract, design goals, capability catalog). Read `functional_spec.md` to understand the *rules* the architecture follows.
- **`specs/projects/research/`** — the completed research meta-project's specs (overview/functional/architecture/implementation + phase plans). Historical; the *outputs* live in `specs/research/` and `experiments/`.
- **`specs/projects/manual_test_app/`** — a **planned** future project: a manual-test harness app (one tab per library, interactive pass/fail scripts saved to the repo) for hardware/system things unit tests can't cover. Overview only so far; not built.
- **`specs/projects/graduate_llm_package/`** — the spec project that graduated `experiments/llm` → `Packages/LocalLLM`, replaced the pipe transport with real NSXPC (`BiscottiLLM.xpc`), and added the `Local LLM` ManualTestApp tab.
- **`specs/projects/llm_features/`** — the spec project that built the app-level AI features: `Intelligence` module (summarization + speaker-name inference), wired into `AppCore`, `MeetingDetailUI` (Summary tab, speaker names, mapping sheet), and `SettingsUI` (AI Enhancements section with model download).
- **`specs/projects/custom_vocabulary/`** — the spec project that built custom vocabulary (Project 14): the `Vocabulary` module (assembly, extraction, bundled common-word list), `TranscriptionService` wiring, Settings section (toggles + term editor sheet), and the re-transcribe alert on association change.
- **`specs/projects/apple_speech_engine/`** — the spec project that added Apple Speech (`SpeechTranscriber`) as a second local STT engine: `SpeechEngine`/`ModelComponent`/`TranscriptionConfig` in `Packages/Transcription`, `AppleSpeechSTT` + `AppleWordGrouping` + `AppleSpeechSupport` (app-side availability/locale/asset API), `SpeechEngineManager` in `BiscottiKit` (selection, recommendation, locale, downloads), the Speech to Text Model sheet (`ModelManagementUI`), Settings row, 3-row onboarding model card (Transcription + Speaker ID + Language Model), custom vocabulary gating (effective vocabulary off when Apple is target), and `AppCore` wiring (two `Transcriber` instances). Whisper is the default for new users on every macOS version; Apple is opt-in on macOS 26+ (`functional_spec.md` §13 records the change from the original Apple-default decision).
- **`specs/projects/fluid_v2/`** — the spec project that added two FluidAudio-based STT engines — Cohere Transcribe 2.0 Nano (`cohere-nano-v1`) and Parakeet TDT Ultra (`parakeet-ultra-v2`, `melChunkContext` on) — expanding from two engines to four (`.whisper`, `.apple`, `.cohere`, `.parakeet`). The `Transcription` package gained `FluidSTT`, `ParakeetTDTAdapter`, `CohereAdapter` (with `CohereLoopGuard` and capped-window re-decode), `FluidWordBuilder`, `FluidSegmenter`, `FluidResultBridge`, `FluidLanguageLabeler`, `FluidModelCatalog`, `FluidModelStore`, and `FluidVocabularyBooster` (boosting gate initially failed at 1.2% precision; restored by `parakeet_vocab` with a word-builder fix and two-tier gate — both Whisper and Parakeet now support custom vocabulary). `BiscottiKit` generalised to four engines: RAM-based recommendation (Cohere for 16 GB+, Parakeet for <16 GB), `sttEngineChosenInGeneration` persisted generation counter, sidebar "New models available" upgrade prompt, four-row Speech to Text Model sheet, and `SpeechEngineLanguages` / `LanguageListFormatter` for help tags. `FluidAudio` is pinned to upstream revision `21da845` (a `// TODO` in `Package.swift` tracks re-pinning to a tagged release). STTLab gained `sttlab fluid` / `fluid-load` / `nemotron-probe`, analysis challenger slot, `--segment-params`, and `merge_decisions.py --from`. Results: `results/overview.md`, `parakeet.md`, `vocabulary.md`, `segmenting.md`.
- **`specs/projects/parakeet_vocab/`** — adds custom vocabulary back to Parakeet Ultra. The fluid_v2 Phase 8 failure was mostly our splice bug (FluidAudio word indices applied to a different word list). The project has a two-tier gate: confident swaps replace the word; less confident swaps write `(original/term)`. It also covers the word-builder fixes, the CTC 110M model download, and validation on all 16 STTLab meetings. `eval_method.md` is the reusable judged, user-value scoring method for any future vocabulary-boosting evaluation; `results.md` has the evidence (full research on branch `scosman/parakeet_vocab_explore`).
- **`specs/releasing.md`** — how to cut a release: the one-time Sparkle signing key, bumping `CURRENT_PROJECT_VERSION`, `make appcast`, and attaching `Biscotti.dmg` + `appcast.xml` to the GitHub release before publishing.
- **`specs/backlog.md`** — cross-project known issues and follow-ups (for example the Cohere confidence bug). Check it before you start related work; add items there rather than in a finished project.
- **`.specs_skill_state/current_project.md`** — which spec project is active (git-ignored, per-worktree).

---

## Conventions & gotchas

- **Apple Silicon, macOS 15+ only.** Newest APIs are fair game; no Intel/older-macOS support.
- **Swift-package-first.** The app target stays thin (composition root + Apple glue); everything testable lives in packages under `Packages/` so it runs via `swift build`/`swift test` with no `xcodebuild`/signing. See `specs/projects/initial_implementation/architecture.md` → "Thin-App Composition."
- **Agents: run builds/tests through the `hooks-mcp` MCP server, not Bash.** The `Makefile` is the canonical command surface, but `swift build`, `swift test`, and `xcodebuild` **fail under the agent Bash sandbox** — llbuild's build-system file writes hit a silent sandbox denial that no SwiftPM flag, scratch-path, or `--disable-sandbox` fixes. The `hooks-mcp` tools (`mcp__hooks-mcp__build`, `…__test`, `…__build_app`, `…__generate`, `…__bootstrap`, etc.) run the *same* `make` targets in the MCP server process, **outside** the sandbox — use them for anything that compiles. Only `mcp__hooks-mcp__lint` / `…__format` (and their `make lint`/`make format` equivalents) are also safe to run directly in Bash — **once the pinned SwiftLint binary is cached under `.tools/`**. On a fresh checkout, `make lint`/`format` first `curl` the pinned SwiftLint (see `SWIFTLINT_VERSION` in the `Makefile`), and that download is blocked by the Bash sandbox; run `mcp__hooks-mcp__lint` (outside the sandbox) once to populate `.tools/`, after which Bash `make lint`/`format` work. Humans and CI invoke `make` directly as usual.
- **The design is shape-level.** When building a component, *you* design its real API inside the boundary `specs/projects/initial_implementation/architecture.md` draws — don't expect interfaces there, and don't add them to that doc.
- **Experiments are disposable.** Don't build on them directly; productionize per the roadmap.
- **Building a component = run `/spec new project`** for its roadmap entry; foundation libraries (Transcription, Audio Capture, Data Store) come first.
- **Bundle ID is locked:** `net.scosman.biscotti`. Do not change it (TCC grants persist against it). Signing/notarization are deferred to Project 9.
- **Custom vocabulary is built.** Project 14 (Custom Vocabularies) is complete: the `Vocabulary` module (assembly, extraction, bundled word list), `TranscriptionService` wiring, Settings section (toggles + term editor), and the re-transcribe alert are all delivered. The `promptTokens` blanking bug ([argmax-oss-swift#489](https://github.com/argmaxinc/argmax-oss-swift/issues/489)) was fixed in argmax-oss-swift v1.1.0 ([PR #514](https://github.com/argmaxinc/argmax-oss-swift/pull/514)). The `customVocabWordMatch` AI test is re-enabled and passes on hardware (2026-08-23). `VocabularyFormatter` preserves original term casing (the v1.0.0 lowercasing workaround was removed -- on-hardware testing confirmed it degraded accuracy).
- **SpeakerKit uses the public argmax-oss-swift release.** `Packages/Transcription/Package.swift` depends on `argmaxinc/argmax-oss-swift` `from: "1.1.1"`. Only raw centroid embeddings (`speakerCentroidEmbeddings`) are used; PLDA embeddings were removed after evaluation showed they did not outperform raw.
- **App updates use Sparkle 2, in the app target only.** `App/Sources/SparkleUpdateDriver.swift` is the thin glue; the testable state (status, dot, start-after-onboarding, error mapping, Info.plist key check) is `AppUpdates` in `AppCore`. The feed is the `appcast.xml` asset on the latest GitHub release. `SUPublicEDKey` is a placeholder until the maintainer generates the key, and the app runs with updates off until then. Release steps: `specs/releasing.md`.
- **FluidAudio is pinned to an upstream revision.** `Packages/Transcription/Package.swift` depends on `FluidInference/FluidAudio` at revision `21da845` with `traits: []` (ASR/VAD only — no TTS, no diarizer, no Rust NemoTextProcessing). A `// TODO` in `Package.swift` tracks re-pinning to a tagged release when one ships. Any FluidAudio or model upgrade needs at least a quick STTLab re-run before shipping.

---

## Build & checks

### Makefile (the canonical command surface)

All builds, tests, and checks go through the `Makefile`. Humans, CI, the pre-commit hook, and `hooks-mcp` all invoke the same targets.

| Target | Does | Gating? |
|---|---|---|
| `make bootstrap` | Install dev tools via Homebrew (`brew bundle`) + fetch pinned SwiftLint | — |
| `make generate` | Generate `App/Biscotti.xcodeproj` from `App/project.yml` (XcodeGen) | — |
| `make build` | `swift build` all SPM packages | — |
| `make test` | `swift test` across packages, plus the `Tools/test_*.py` Python tests | Yes |
| `make test-ai` | Heavy AI/model tests (downloads GBs, runs inference). The LLM suites (LocalLLM `IntegrationTests`, BiscottiKit `IntelligenceAITests`) run against **every model in `LLMModelCatalog.all`**, labelled by model; a model not on disk has its cases skipped and **fails** each suite's `allCatalogModelsOnDisk` test (one failure naming every missing model with download instructions), and `LLM_MODEL_PATH=<gguf>` narrows the run to one model (the presence test is then skipped). The target runs every suite even when one fails, then fails if any did. Developer-run only; agent can't run it — a human runs it via `!`. Not in `test`/`ci`/`precommit-checks`. | Non-gating |
| `make lint` | `swiftformat --lint` + `swiftlint --strict` (non-mutating) | Yes |
| `make format` | Auto-format (SwiftFormat then SwiftLint `--fix`) | — |
| `make precommit-checks` | The pre-commit checks: `format` + `lint` + `test` (hook & `hooks-mcp` both call this) | Yes |
| `make build-app` | `make generate` + `xcodebuild` the app (ad-hoc signed) | Non-gating |
| `make test-app` | App/UI test scheme (empty for now) | Non-gating |
| `make hooks` | Opt-in: point git at `.githooks/pre-commit` | — |
| `make ci` | What the gating CI job runs: `lint` + `test` + `build` | — |
| `make manual-tests-check` | Check all manual-test steps have been run (expected RED until Phase 4.5) | Non-gating |
| `make sparkle-tools` | Fetch Sparkle's pinned release tools (`generate_keys`, `sign_update`) into `.tools/` | — |
| `make appcast DMG=…` | Sign a release DMG and write its `appcast.xml` (macOS, needs the Keychain key; see `specs/releasing.md`) | — |
| `make clean` | Remove `.build/`, `DerivedData/`, generated `.xcodeproj` | — |

### CI (three tiers)

CI pins **Xcode 26.3** via `DEVELOPER_DIR` in `ci.yml` while targeting the **macOS 15 platform** (deployment target). The `macos-15` runner defaults to Xcode 16.4, whose SwiftData SDK lacks `Schema.Version: Sendable` and breaks Swift 6 strict concurrency.

- **`package-tier`** (gating, required check): runs `make ci` (lint + test + build) on `macos-15`. This is the merge gate.
- **`app-tier`** (non-gating, `continue-on-error`): runs `make build-app` on `macos-15`. Reported on the PR for visibility but never blocks merge.
- **`manual-tests-check`** (non-gating, `continue-on-error`): runs `make manual-tests-check` on `macos-15`. Expected RED until Phase 4.5 (when a human runs the manual tests on real hardware). Informational only — never blocks merge.

Separately, **`release-check.yml`** (non-gating, standalone) runs on release `released`/`edited` events and `workflow_dispatch`, and fails if the *current latest* release lacks a `Biscotti.dmg` asset or the README's exact download URL (`releases/latest/download/Biscotti.dmg`) doesn't resolve. Attach the DMG before publishing a release.

### Agent command surface (hooks-mcp)

Agents use the `hooks-mcp` MCP server as their primary command surface. It wraps each Makefile target as a named tool: `mcp__hooks-mcp__build`, `mcp__hooks-mcp__test`, `mcp__hooks-mcp__lint`, `mcp__hooks-mcp__format`, `mcp__hooks-mcp__precommit_checks`, `mcp__hooks-mcp__build_app`, `mcp__hooks-mcp__generate`, `mcp__hooks-mcp__bootstrap`, `mcp__hooks-mcp__test_app`, `mcp__hooks-mcp__manual_tests_check`. These run outside the Bash sandbox, which is required for anything that compiles (see the sandbox note above).

**XcodeBuildMCP** is also registered in `.mcp.json` for interactive xcodebuild/run/launch/log operations that a `make` target cannot model.

### Pre-commit & the Claude Code agent

Run `make hooks` once to enable the opt-in hook. It runs `make precommit-checks` (format + re-stage, lint, test) before each commit and blocks on the first failure. Package tests only — never `xcodebuild`.

**Agents cannot run the hook.** Its checks compile Swift, which **fails inside the Claude Code agent sandbox** — an unfixable macOS seatbelt denial (the Swift build-service write of `output-file-map.json` gets `EPERM` even in writable dirs; not redirectable by any env var/flag, same root cause as the `swift build`/`swift test`/`xcodebuild` note in *Conventions & gotchas*). When the hook detects the agent (`CLAUDECODE` is set) it **fails immediately with instructions** instead of emitting confusing "Operation not permitted" noise.

**Agent commit protocol — the only sanctioned use of `--no-verify`:**
1. Run the checks out-of-sandbox: **`mcp__hooks-mcp__precommit_checks`** (wraps `make precommit-checks`).
2. **Only if it passes green**, and with **no code changes since that run**, commit bypassing the hook: `git commit --no-verify …`.

The `precommit_checks` run must be the **last thing before the commit** — if you touch any code after it, re-run it first. Humans and CI are unaffected and commit normally.

**Exception — Linux VM agents:** on a Linux VM there is no Swift toolchain, so `hooks-mcp` / `make precommit-checks` cannot run. There the agent may skip step 1 and commit directly with `git commit --no-verify`; lint and tests run in the PR's CI instead.

---

## When you change things

- Changing product intent, topology, or build order → capture it in the spec project doing the work (`specs/projects/<name>/`), not in `specs/projects/initial_implementation/` (a point-in-time record). Correcting a technical finding → the relevant `specs/research/<area>/README.md`.
- **Manual test staleness rule:** when you touch `Packages/Transcription`, `Packages/AudioCapture`, `Packages/LocalLLM` (including `XPCServices/BiscottiLLM`), or `Packages/BiscottiKit/Sources/MCPServer`, mark `not-run` in `ManualTestApp/Results/manual_test_results.json` only the recordable steps whose behaviour your change can affect. To decide, trace each step of that library's script (`Packages/BiscottiKit/Sources/ManualTestKit/Scripts/`, prefixes `ac_*` for AudioCapture, `tx_*` for Transcription, `llm_*` for LocalLLM, `mcp_*` for MCPServer) to the code it exercises and compare with what you changed. Steps in other scripts that run over the changed code count too (e.g. `md_*` Meeting Detection steps exercise AudioCapture's activity monitor). **When unsure whether a step is affected, mark it.** Leave unaffected steps' entries exactly as they are. State which steps you reset, and why, in the commit message or PR description. To reset steps, hand-edit the file (set `"status": "not-run"` for each affected step) or call `ResultsStore.markScriptNotRun(scriptID:allStepIDs:)` from `ManualTestKit`, which despite its name resets exactly the IDs it is given — pass it only the affected IDs. This causes `make manual-tests-check` (and its CI gate) to fail until a human re-runs the affected tests on real hardware and commits the updated results. **Only recordable steps belong in the file** — `.instruction` steps (setup/sequence text the human just reads, e.g. `ac_timed_capture`, `ac_mega_setup`, `ac_crash_safety_setup`, `mcp_connect`) have no pass/fail, are excluded from the gate (`TestStep.isRecordable` / `ResultsStore.recordableStepIDs`), and must not be written back. Pass `markScriptNotRun` only IDs that are also in `recordableStepIDs(in:)`; when hand-editing, skip instruction IDs.

---

## `// TODO` to track future work

Use `TODO` comments to track work we expect to be cleaned up/completed in later phases. Don't just punt work that should be in this phase, but if it's genuinely better to implement later, mark it so we don't miss it.

When code reviewing: allow legit TODOs (legit should be done later), and reject invalid (should be done in this phase).
