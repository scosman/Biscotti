---
status: complete
---

# Architecture: Fluid v2 (FluidAudio Engine)

This doc covers the shape of the change: package setup, the shared types, the XPC-visible surface, the engine flow, error handling and the testing strategy. Detail lives in three component docs:

| Component | Doc | Delivery stages (functional spec §9) |
|---|---|---|
| Fluid engine (inside `Packages/Transcription`) | `components/fluid_engine.md` | 1, 3, 4, 5 |
| STTLab `fluid` command, analysis challenger, Nemotron probe, segment tuning | `components/sttlab_fluid.md` | 2, 3, 4 |
| App integration (BiscottiKit) | `components/app_integration.md` | 6 |

## 1. Decisions Made in This Step

| # | Decision | Notes |
|---|---|---|
| A1 | **Indeterminate download progress**, like Whisper. | No XPC change. Amends functional spec §4.5 ("determinate preferred"). |
| A2 | **`Packages/Transcription` moves to `swift-tools-version: 6.2`** and depends on FluidAudio with **`traits: []`** (ASR/VAD only: no TTS, no diarizer, no Rust `NemoTextProcessing` xcframework, no G2P resource bundle). | Verified on a Mac in stage 1 (§2.3). Fallback: tools 6.0 and accept the extras. |
| A3 | Fluid code lives in the **existing `Transcription` target**, not a separate one. | The app already links the engine (in-process backend, app-side presence checks), as it does WhisperKit. With A2 the extra link weight is small. |
| A4 | **No `@objc` protocol change.** New enum cases and method ids inside the existing JSON payloads only (§4). | User approved. |
| A5 | STTLab calls the production Fluid STT code directly through **`@_spi(STTLab)`**, on each meeting's merged WAV. Speaker agreement reuses STTLab's saved diarization. The analysis gets a generic **challenger** slot (Apple or a Fluid method). | User approved. End-to-end XPC runs are covered by AI and manual tests. |
| A6 | **Warm-up after download:** the XPC service loads the Fluid model once after downloading it, then unloads it, so the Neural Engine compile is paid during the download step. | Its value depends on the Core ML cache surviving across XPC launches; the test phase measures cold vs warm load (§7). |
| A7 | **Segmenting constants are tuned once in the test phase**, by Claude in Claude Code reading STTLab transcripts and timestamps, then committed as constants. Not a runtime setting. | User decision. Start values in `components/fluid_engine.md` §6 are placeholders. |
| A8 | **No "Preparing…" job stage exists** today (functional spec §4.6 was wrong). First-load compile time during a job shows as the existing "Transcribing…". The warm-up (A6) sends one new status string through the existing status channel: "Preparing speech-to-text model". | Amends §4.6. |
| A9 | **Cancellation:** the app has no job cancel today. Fluid code honours Swift `Task` cancellation (CLI, STTLab, tests) and releases models on cancel. No new app behaviour. | Amends §4.6 wording. |
| A10 | **Language label fallback is `"unknown"`** (the engine's existing sentinel), not empty, when detection isn't confident. | Amends §5. Matches Whisper/Apple fallbacks. |
| A11 | **`Set<ModelComponent>.all` is removed** and replaced with `Set<ModelComponent>.required(for: SpeechEngine)`. | Adding `.cohere`/`.parakeet` to `allCases` would otherwise make every `.all` call site download both Fluid models (§3.3). |

The functional spec amendments (A1, A8–A10) are applied to `functional_spec.md` when this doc is approved. The UI design (§4.1) gets one correction from A8: if the warm-up is dropped, the first job shows "Transcribing…", not "Preparing…". The **row** state "Preparing…" (sheet and onboarding, during the warm-up) stays, through a new `EngineDownloadState.preparing` (`components/app_integration.md` §2).

**Two-model lock (2026-12-09).** Both Cohere Nano and Parakeet Ultra are locked (functional spec §8.6). D9 is updated below. **Two-model engine design (decided 2026-12-09, Option B: two engines).** `.fluid` is replaced by `.cohere` and `.parakeet` — four engines total. See §3.1 and §3.2 for the amended types. `ModelComponent.fluid` splits into `.cohere` and `.parakeet`. `TranscriptionConfig` gets per-engine factories (`.cohere()`, `.parakeet()`), replacing `.fluid()`/`fluidCurrent`. "Fluid" stays an internal detail of the Transcription package. No user-data migration needed (the app never shipped `.fluid`). Rationale: Option A (one `.fluid` engine with a model sub-selection) would force vocabulary capability, recommendation, download state, display and sheet rows to become per-model special cases everywhere.

## 2. Package Setup

### 2.1 `Packages/Transcription/Package.swift`
```swift
// swift-tools-version: 6.2
// 6.2 so FluidAudio's traits can be turned off (traits: []). See fluid_v2/architecture.md §2.
...
dependencies: [
    .package(url: "https://github.com/argmaxinc/argmax-oss-swift.git", from: "1.1.0"),
    .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.6", traits: []),
    .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.3.0"),
],
targets: [
    .target(name: "Transcription", dependencies: [
        .product(name: "WhisperKit", package: "argmax-oss-swift"),
        .product(name: "SpeakerKit", package: "argmax-oss-swift"),
        .product(name: "FluidAudio", package: "FluidAudio"),
    ], ...)
```
- `exact:` pin (functional spec §4.5). An upgrade is a deliberate edit plus an STTLab re-run.
- Tools 6.2 keeps Swift 6 language mode and the existing `warningsAsErrors` unsafe flags. No other manifest change.
- BiscottiKit, STTLab, ManualTestApp and App stay on their current tools versions. A 6.0 package can depend on a 6.2 package with the Xcode 26.3 toolchain that CI pins.

### 2.2 Model revision pins
FluidAudio downloads from Hugging Face `main` by default. The engine sets `ModelRegistry.revisionOverrides` once, before any download or load, from a constant table in `FluidModelCatalog` (`components/fluid_engine.md` §2): `["FluidInference/parakeet-ultra-coreml": "<sha>", ...]` (one entry per locked model). The SHAs are recorded in stage 1 on the Mac (this VM can't reach Hugging Face), and later only by deliberate edit.

### 2.3 Stage-1 verification (Mac)
The first stage-1 task, before any adapter code:
1. Bump the manifest, add the dependency with `traits: []`, `import FluidAudio` in one file.
2. `make build`, `make test`, `make build-app` green.
3. Check the XPC binary doesn't contain `NemoTextProcessing` (`nm` / `otool -L`) and that no `LuxTtsG2pResources` bundle is copied into the app.
4. If any of these fail with tools 6.2 (for example an argmax-oss-swift or XcodeGen incompatibility), revert to tools 6.0 with default traits, record why in the phase notes, and continue. Linking unused code is acceptable (functional spec §12).

### 2.4 Licences
Add Parakeet (CC-BY-4.0) attribution and FluidAudio (Apache-2.0) licence text next to the existing SpeakerKit/WhisperKit notices in stage 6 (app integration). Cohere (Apache-2.0) is added only if Cohere is locked.

*2026-12-10 Phase 11 note:* Licence/attribution is delivered: a custom About window (`App/Sources/AboutView.swift`) with a "See Licenses" button opens a separate licence window (`App/Sources/LicenceNoticesView.swift`). The licence catalog and verbatim resource files live in the `LicenceData` module (`Packages/BiscottiKit/Sources/LicenceData/`): 21 entries covering all shipped code dependencies and downloaded models, each backed by a resource file copied from the upstream checkout or the licence steward. The Project 9 TODO in `BiscottiApp.swift` is removed.

## 3. Shared Types (`Packages/Transcription`)

### 3.1 `SpeechEngine` and `ModelComponent`

*Superseded 2026-12-09: the single `.fluid` engine/component is replaced by two engine cases and two component cases (Option B, functional spec §8.6 item 1).*

```swift
public enum SpeechEngine: String, Codable, Sendable, CaseIterable {
    case whisper, apple, cohere, parakeet
}

public enum ModelComponent: String, Codable, Sendable, CaseIterable {
    case whisper, speakerID, cohere, parakeet
}

public extension Set<ModelComponent> {
    /// Components a job on `engine` needs on disk. Speaker ID is always required.
    static func required(for engine: SpeechEngine) -> Self {
        switch engine {
        case .whisper:   [.whisper, .speakerID]
        case .apple:     [.speakerID]
        case .cohere:    [.cohere, .speakerID]
        case .parakeet:  [.parakeet, .speakerID]
        }
    }
}
```
Each Fluid model component maps to its own engine. Download, presence and delete for `.cohere` resolve through the Cohere model; `.parakeet` resolves through the Parakeet Ultra model. Tools that run other Fluid models (CLI, STTLab, AI tests) download them through the method itself (§5.2), not through the component. An `isFluid` convenience on `SpeechEngine` returns `true` for `.cohere` and `.parakeet`.

### 3.2 `TranscriptionMethod` and `TranscriptionConfig`

*Superseded 2026-12-09: `fluidCurrent` and `.fluid()` are replaced by per-engine methods and factories (Option B).*

```swift
public extension TranscriptionMethod {
    static let parakeetUltraV2 = TranscriptionMethod(id: "parakeet-ultra-v2")  // Ultra with melChunkContext on
    static let cohereNanoV1    = TranscriptionMethod(id: "cohere-nano-v1")
}

public var engine: SpeechEngine {
    if let model = FluidModelCatalog.model(forMethodID: id) {
        return model.family == .cohere ? .cohere : .parakeet
    }
    return id.hasPrefix("apple") ? .apple : .whisper
}

public static func cohere() -> TranscriptionConfig { TranscriptionConfig(method: .cohereNanoV1, locale: nil) }
public static func parakeet() -> TranscriptionConfig { TranscriptionConfig(method: .parakeetUltraV2, locale: nil) }
```
- Parakeet Ultra with `melChunkContext` on gets the method id `parakeet-ultra-v2`. Cohere keeps `cohere-nano-v1`.
- Phase 6 deletes the old ids `parakeet-ultra-v1`, `parakeet-v3-v1` (and any Nemotron id) and their catalog entries. Stored transcripts never carry those ids, because the app never sent them.

### 3.3 Removing `.all`
`Set<ModelComponent>.all` is deleted, so every call site fails to compile and has to choose. Current sites:

| Site | Becomes |
|---|---|
| `Transcriber.ensureModelsDownloaded(_:status:)` default arg | no default; callers pass a set |
| `Transcriber.modelsPresent(_:)` default arg | no default |
| `TranscriptionService.ensureModelsReady` / `modelsArePresent` | take the engine: `.required(for: engines.target)` |
| `TranscriptionService.executeJob` (override and fallback) | `.required(for: config.engine)` |
| `SpeechEngineManager.jobComponents()` | `.required(for: target)` |
| `XPCServices/BiscottiTranscriber/main.swift` decode fallback | `.required(for: .whisper)` (unchanged behaviour) |

Before stage 6 the app never targets `.cohere` or `.parakeet`, so stages 1–5 change no app behaviour.

## 4. XPC-Visible Changes (complete list, approved)

| Change | Where it travels | Compatibility |
|---|---|---|
| `SpeechEngine.cohere` / `.parakeet` | Not sent directly; derived from `config.method` on both sides | — |
| `ModelComponent.cohere` / `.parakeet` | `XPCDownloadRequest.components` | App and XPC ship in one bundle; no skew |
| Method ids `parakeet-ultra-v2`, `cohere-nano-v1` (final set after the lock) | `XPCProcessRequest.config.method.id` | Same |
| New status string "Preparing speech-to-text model" | `TranscriberStatusReporting.reportDownloadStatus(String)` (existing) | Free-form string channel |

No `@objc` protocol change, no new payload field, no new reverse-channel method.

**Added in Phase 8 (stage 5):** `TranscriptResult.vocabularyApplied: Bool?`, an additive optional field. Semantics: `nil` = engine does not support boosting; `false` = boosting skipped (non-English, empty vocabulary); `true` = boosting pipeline ran. The field is wired through even though the vocabulary gate failed and boosting is disabled (Ultra reports `nil`). See `components/fluid_engine.md` §11 addendum.

## 5. Engine Flow

### 5.1 `InProcessTranscriptionEngine.processAudio` with a Fluid method
```
loadAndMerge(mic, system) ─► samples (16 kHz mono, shared)
        │
        ├─ settings.engine.isFluid   // .cohere or .parakeet
        │     FluidSTT.transcribe(samples, model) ─► FluidTranscript (words, language)
        │     if sequentialLoading: unload Fluid
        │     sttResults = FluidResultBridge.results(from: transcript)   // [TranscriptionResult]
        │
        ├─ runDiarization(samples)                                       // unchanged
        └─ assembleResult(sttResults, diarization, language: transcript.language, ...)  // unchanged
```
- The Fluid branch sits beside the Whisper and Apple branches in the existing `switch settings.engine` (matching `.cohere` and `.parakeet`). Everything after `sttResults` is shared and unchanged.
- `customVocabulary` is ignored for Fluid engines until stage 5 (the app sends `[]` anyway, §6 of `components/app_integration.md`).
- `language` comes from `FluidLanguageLabeler` (BCP-47 language code such as `"en"`, or `"unknown"`).

### 5.2 Downloads
- `ensureModelsDownloaded(components:)` gains `.cohere` and `.parakeet` branches, each calling `FluidModelStore.ensureDownloaded` for the corresponding model, then the warm-up (A6).
- `checkDiskSpace` adds `FluidModel.estimatedDownloadBytes` when `.cohere` or `.parakeet` is requested and missing.
- `componentPresent(.cohere)` / `componentPresent(.parakeet)` checks `FluidModelStore.isPresent` for the corresponding model. `deleteModels` removes the model folder (and the boosting model once stage 5 ships).
- `FluidSTT` also calls `ensureDownloaded` for the job's model before loading, so the CLI, STTLab and AI tests can run any catalog model without a separate download call.

### 5.3 Files on disk
`~/Library/Application Support/Biscotti/models/FluidInference/<folderName>/`, beside `argmaxinc/whisperkit-coreml/...` and `argmaxinc/speakerkit-coreml`. `folderName` is FluidAudio's (`parakeet-ultra`, `parakeet-tdt-0.6b-v3`); see `components/fluid_engine.md` §3.

## 6. Error Handling and Logging

- Fluid errors map to the existing `TranscriptionError` cases. No new cases, so the app's error mapping (`mapEngineError`) and copy are unchanged:

| Failure | `TranscriptionError` |
|---|---|
| Download fails (network, Hugging Face, checksum) | `.downloadFailed(message)` |
| Not enough disk | `.insufficientDisk` (existing check) |
| Model load / compile fails | `.modelLoadFailed(message)` |
| `ASRError` during decode, empty result on non-silent audio | `.transcriptionFailed(message)` |
| `CancellationError` | rethrown unchanged |

- Status machine transitions match the Whisper branch (`.loading`, `.running`, `.error`).
- A failed load deletes nothing. A second failure after a fresh download is reported, not retried in a loop.
- Logging uses the existing `Logger(subsystem: "net.scosman.biscotti", category: "TranscriberEngine")`, plus category `"FluidSTT"` for the adapter. Logged: model id and revision, load time split into download / load, audio duration, decode time, RTF, word count, language label and confidence, and Cohere loop-guard and capped-window events. No transcript text is logged (privacy, as today).

## 7. Technical Challenges (summary; solved in the component docs)

| Challenge | Solution | Doc |
|---|---|---|
| Parakeet emits sentence-final punctuation late | Word end = end of the last non-punctuation token | `fluid_engine.md` §5 |
| SpeakerKit needs leading-space words, non-zero probability | Bridge rules (leading space, mean token confidence, floor 0.01, default 1.0) | `fluid_engine.md` §5, §7 |
| FluidAudio returns one flat token stream for an hour | Segmenter: pause and sentence based, length cap; constants tuned in the test phase | `fluid_engine.md` §6, `sttlab_fluid.md` §6 |
| No language report from any candidate | `NLLanguageRecognizer` constrained to the model's languages, confidence threshold | `fluid_engine.md` §8 |
| First-load Neural Engine compile (~27 s) | Warm-up after download; measured cold/warm in STTLab | `fluid_engine.md` §9, `sttlab_fluid.md` §3 |
| Cohere: token cap, loops, no overlap | Pause-aligned 20 s chunks, loop guard, capped-window halves | `fluid_engine.md` §10 (stage 3) |
| Analysis hard-wired to Apple vs Whisper | Generic challenger slot | `sttlab_fluid.md` §4 |
| Four engines in app logic written for two | `SpeechEngineManager` generalized by engine capability | `app_integration.md` §2 |

**Core ML cache across XPC launches (A6).** Core ML keeps compiled Neural Engine programs in a per-app cache keyed by the model and the calling bundle. The XPC service has a stable bundle id (`net.scosman.biscotti.BiscottiTranscriber`), so a compile in one XPC launch should be reused by the next. This isn't documented by Apple. STTLab records cold load (first ever), warm load (new process, cached), and the XPC case is checked once in the manual test `tx_fluid_first_load`. If the cache does not survive, the warm-up is removed (it would only cost time) and the first job absorbs the compile under "Transcribing…".

## 8. Testing Strategy

| Level | What | Where |
|---|---|---|
| Unit (CI, `make test`, no models) | Catalog and method mapping; `engine` derivation; `required(for:)`; payload round-trips with the new cases; word builder (boundaries, punctuation end rule, leading space, probability); segmenter; bridge; language labeller (with injected recogniser output); presence/delete on a temp folder; Cohere loop guard and capped windows on synthetic streams (stage 3) | `Packages/Transcription/Tests/TranscriptionTests/Fluid*Tests.swift` |
| Unit (CI) | App four-engine logic: target, readiness, recommendation, vocabulary rules, delete fallback, migration pin, row builder, language help text, Re-transcribe items | `Packages/BiscottiKit/Tests/...` (stage 6) |
| Unit (CI, STTLab) | Fluid output schema, challenger loading, legacy verdict decoding, Nemotron JSON parsing | `experiments/STTLab/Tests` (hooks-mcp `test_sttlab`) |
| AI (`make test-ai`, human-run) | Each catalog model end to end on the 3-speaker fixture through `InProcessTranscriptionEngine` (non-empty words with timings, speakers assigned, language `"en"`). Missing model → suite fails with download instructions, like the LLM suites | `Packages/Transcription/Tests/TranscriptionTests/FluidAIModelTests.swift`, gated by `BISCOTTI_RUN_AI_TESTS` like `AIModelTests.swift`, reusing `GroundTruth` |
| STTLab (hardware) | The model test (functional spec §8) | `components/sttlab_fluid.md` |
| Manual | `tx_fluid_download`, `tx_fluid_transcribe`, `tx_fluid_first_load`, `tx_fluid_delete`, `tx_fluid_retranscribe` (stage 6–7); the Transcription script is marked `not-run` whenever `Packages/Transcription` changes | `ManualTestApp` |

Swift Testing (`@Test`, `#expect`) as in the rest of the package. Pure logic (word builder, segmenter, bridge, labeller input handling, catalog) targets full branch coverage. The FluidAudio adapter itself is covered by AI tests only, since it needs models.

## 9. What Doesn't Change
- `TranscriptResult`, `TranscriptSegment`, `TranscriptWord`, storage, search, export, MCP tools.
- SpeakerKit diarization, `addSpeakerInfo(.subsegment)`, `SegmentBuilder`, `TranscriptSanitizer`, embeddings and voiceprints.
- Whisper and Apple branches, except the `.all` replacement and the four-engine generalization.
- The XPC process model (one temporary process per job).
