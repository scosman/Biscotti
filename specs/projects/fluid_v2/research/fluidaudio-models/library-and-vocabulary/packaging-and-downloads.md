# FluidAudio v0.18.6: SPM Packaging, Signing Surface, Model Downloads

This builds on `specs/research/stt-engine-swap/fluidaudio/integration-and-packaging.md` (v0.17.7). Only the changes are covered here. Everything below was read from the cloned v0.18.6 tag (`c95fd7a`) and diffed against v0.17.7 (`503b4bd`).

---

## 1. Manifests

There are still **two manifests**: `Package.swift` (`swift-tools-version: 6.0`) and `Package@swift-6.2.swift` (`swift-tools-version: 6.2`). There are still **no package dependencies** (`dependencies: []`), and still no `unsafeFlags` or linker settings.

What changed between the two tags ([`Package@swift-6.2.swift` @ v0.18.6](https://github.com/FluidInference/FluidAudio/blob/v0.18.6/Package@swift-6.2.swift)):

| Item | v0.17.7 | v0.18.6 |
|---|---|---|
| Traits (6.2 manifest only) | `NemoTextProcessing` | `NemoTextProcessing`, **`TTS`**, **`Diarizer`** (#990, released in v0.18.0). `.default(enabledTraits: ["NemoTextProcessing", "TTS", "Diarizer"])` |
| Opt-out recipe (verbatim comment) | `.package(url: ..., traits: [])` drops the Rust lib | "`.package(url: ..., traits: [])            // ASR/VAD only`" / "`traits: ["Diarizer"]) // ASR/VAD + diarization`" |
| TTS G2P resources (~1 MB) | resource bundle on the `FluidAudio` target | moved to a separate target `LuxTtsG2pResources`, linked only `.when(traits: ["TTS"])`. Comment: "Separate target so the ~1 MB G2P bundle drops out with the `TTS` trait." |
| `NemoTextProcessing` binary target | text-processing-rs **v0.3.1** (checksum `5fa8c1…`) | **v0.3.4** (checksum `fdfebc5c…`), still a prebuilt xcframework. Still conditioned on the `NemoTextProcessing` trait in the 6.2 manifest |
| `FastClusterWrapper` (C++ fastcluster) | always linked | **still always linked**, with no trait condition. Only the diarizer uses it. `cxxLanguageStandard: .cxx17` is unchanged |
| Platforms | macOS 14, iOS 17, visionOS 2 (+ tvOS 17 in `Package.swift`) | the same plus **tvOS 17 in both** (#1026) |
| `Package.swift` (tools 6.0) | — | defines `TTS` and `Diarizer` as unconditional `swiftSettings: [.define(...)]`. A < 6.2 toolchain or a 6.0 consumer compiles every subsystem |

From the 6.2 manifest's own comment: "SwiftPM 6.1 accepts the trait syntax but still links a trait-conditioned binary target — verified on Xcode 16.4 — so the opt-out is gated at 6.2."

### What this means for Biscotti

- `Packages/Transcription/Package.swift` is still `swift-tools-version: 6.0`. Its comment says: "Using 6.0 (not 6.2) because argmax-oss-swift v1.0.0 requires swift-tools-version 6.0". `experiments/STTLab/Package.swift` is also 6.0. **As long as the consuming manifest stays at 6.0, Biscotti cannot pass `traits:`**, and it gets every default trait: the Rust ITN static lib, all TTS back-ends, the diarizer code, and the 1 MB G2P bundle. ASR does not use any of these. This is unchanged from October, except that the opt-out now removes much more code.
- With a 6.2 consuming manifest and `traits: []`, the ASR-only build drops the Rust lib, the TTS code and resources, and the diarizer Swift code. **`FastClusterWrapper` (C++) and `MachTaskSelfWrapper` (C) still compile and link**, because they are unconditional target dependencies.
- **Not verified:** whether a 6.2 root package can depend on argmax-oss-swift's 6.0 manifest. Normally SwiftPM requires each dependency's tools-version to be ≤ the *toolchain's* version, not the root's, so I expect it to work. I could not confirm this with an official SwiftPM document in this session (forums.swift.org was unreachable). A one-line `make build` experiment answers it. The Apple docs for [`Trait`](https://developer.apple.com/documentation/packagedescription/trait) list SwiftPM 6.1.0+ availability, and [SE-0450](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0450-swiftpm-package-traits.md) is "Implemented (Swift 6.1)".
- **Signing surface:** unchanged in kind. Everything links statically into the XPC executable. There is no embedded dylib or framework. The `.xpc` gets at most one SwiftPM resource bundle (G2P, if the `TTS` trait is on). The binary target is still a static Rust lib.

### New: weak-linked Apple framework `CoreAI` (macOS 27)

v0.18.x adds the LFM3-Audio ASR and TTS back-ends, which `import CoreAI` (Apple's new on-device model framework, `@available(macOS 27, …)`). Facts from source:
- `ASR/LFM3Audio/LFM3AudioCoreAIBackbone.swift` is wrapped in `#if canImport(CoreAI) && arch(arm64)` and is `@available(macOS 27, iOS 27, tvOS 27, visionOS 27, *)`. `ASR/LFM3Audio/LFM3AudioModels.swift` imports it under `#if canImport(CoreAI)`. **The ASR copy is not behind any trait**, so `traits: []` does not remove it.
- `Shared/CoreAIStorage.swift` (new) is a workaround for a real crash. Its comment: "For a property of a resilient value type from a weak-linked framework that means calling the type's metadata accessor, which is null when the framework isn't there, so the process crashes even though the class is `@available` and never instantiated. XCTest enumerates classes this way before running any test." This was fixed in #1083 ("keep Core AI types out of class metadata on older systems", v0.18.2).

Inference for Biscotti: CI and `make build-app` pin **Xcode 26.3**. If its SDK has no `CoreAI` module, `canImport(CoreAI)` is false and none of this code is compiled, so this is a non-issue today. When Biscotti moves to an Xcode 27 SDK, FluidAudio will weak-link `CoreAI` into the XPC service. On macOS 15/26 that relies on #1083's workaround to avoid a launch-time crash. Add a macOS 15 launch smoke test to the plan if the toolchain moves. I did not verify which Xcode SDK first ships `CoreAI`.

---

## 2. Model download control

### Custom directory: same API, same quirk

`AsrModels.download(to:force:version:encoderPrecision:encoderComputeUnits:progressHandler:)`, `load(from:…)`, `loadLocal(from:…)` and `modelsExist(at:version:encoderPrecision:)` all still take a directory. The new parameter is `encoderComputeUnits:` on `download`, which defaults to `nil`. **The last-path-component rewrite is unchanged** (`AsrModels.swift` line 279):

```swift
private static func repoPath(from modelsDirectory: URL, version: AsrModelVersion = .v3) -> URL {
    return modelsDirectory.deletingLastPathComponent()
        .appendingPathComponent(version.repo.folderName)
}
```

`CtcModels` (vocabulary boosting) uses the same `parent/<repo folderName>` pattern (`CtcModels.load(from:)`: `directory.deletingLastPathComponent().appendingPathComponent(variant.repo.folderName)`), so it has the same quirk.

**Cohere has no model-specific downloader.** `CoherePipeline.loadModels(encoderDir:decoderDir:vocabDir:model:decoderVariant:computeUnits:encoderComputeUnits:decoderComputeUnits:)` only loads from local directories. A host downloads through the generic `ModelHub.download(_ repo: Repo, to: URL, variant:additionalModelNames:config:progressHandler:)` with `Repo.cohereTranscribe2Coreml` (`FluidInference/cohere-transcribe-2.0-coreml`, subPath `f16`) or `Repo.cohereTranscribe2NanoCoreml` (`…-nano-coreml`, subPath `q8`), then passes the resulting folder. v0.18.6 `loadModels` now checks that the decoder's layer and KV-head counts match the `model:` argument, and "refuses a mismatch instead of decoding garbage" ([release notes](https://github.com/FluidInference/FluidAudio/releases)).

### Revision pinning: still unpinned for every ASR repo except Phonon-2.5

`Repo.revision` (`ModelNames.swift` line 374) @ v0.18.6:

```swift
public var revision: String {
    switch self {
    case .diarizer:  return "df2625ac79a7ac6b65ad868fee6d80f320da4232"
    case .phonon25:  return "a3de99843d5a0c69ea83ba83aa2ff60f28783da8"
    default:         return "main"
    }
}
```

So Parakeet v2/v3/ultra/redux/phonon2/bark3, Unified, Cohere (all three) and the CTC 110M boosting model all still download from HF **`main`**. The October recommendation stands: pin with `ModelRegistry.revisionOverrides = ["FluidInference/<repo>": "<sha>"]`. The `ModelRegistry.swift` file is byte-identical between the two tags.

Improvements that make pinning work end to end:
- v0.17.7's vocabulary-JSON fallback (`ensureVocabularyDownloaded`) called `ModelRegistry.resolveModel(version.repo.remotePath, vocabularyFileName)` **without a revision**, so it always hit `main` even when an override was set. v0.18.6 passes `revision: ModelRegistry.mapRevision(...)`.
- `AsrModels.download` now treats a cache as present only if its revision marker matches (`ModelCache.matchesRevision`). Changing the pinned SHA therefore triggers a re-download instead of silently reusing old files. (The code comment says "A pinned repo (Phonon-2.5) is only 'present' with its revision marker". The check runs for every version, but it matters only when the revision is not `main`.)

### Progress

- `DownloadProgress { fractionCompleted, phase }` and `DownloadPhase { listing, downloading(completedFiles:totalFiles:), compiling(modelName:) }` are unchanged.
- **`AsrModels.download` still calls `ModelHub.loadModels` once per model file, with the same handler** (preprocessor, encoder, decoder, joint), so the fraction still restarts at 0 four times. Biscotti still has to rescale it per stage.
- **`CtcModels` now reports one 0→1 sequence** across its two models (`scaledProgressHandler(_:step:of:)`, #1124, v0.18.3): "Download and compile progress, reported as one sequence from 0 to 1". `CtcModels` already scales its own progress; `AsrModels` does not.

### Robustness fixes (all automatic)

- Interrupted downloads **resume** instead of purging the repo folder (#1090, v0.18.2). A cache is judged by "load-readiness, not bare existence: an interrupted download leaves a bundle directory holding only `*.partial` weights" (`ModelHub.swift`).
- A failed load purges **only the failing bundles**, not sibling variants: "Purging the whole repo folder also deleted sibling variants that other loads use" (#1067).
- "A cached compiled bundle missing its program or weights is re-downloaded instead of crashing Core ML on load" (#1150, v0.18.4).
- New `ModelCachePreservingError` protocol: errors whose cause is outside the cache (for example, "the disk filling up while Core ML compiles") keep the cache instead of triggering a purge and re-download.
- `ModelHub.offlineMode`, `repoOverrides` and `baseURL`/`REGISTRY_URL` are unchanged.

---

## Sources

- [FluidAudio `Package.swift` / `Package@swift-6.2.swift` @ v0.18.6](https://github.com/FluidInference/FluidAudio/tree/v0.18.6) and @ [v0.17.7](https://github.com/FluidInference/FluidAudio/tree/v0.17.7), diffed from a local clone.
- Source files @ v0.18.6: `ModelNames.swift`, `ModelRegistry.swift`, `Shared/Download/{ModelHub,DownloadTypes}.swift`, `ASR/Parakeet/SlidingWindow/TDT/AsrModels.swift`, `ASR/Parakeet/SlidingWindow/CustomVocabulary/WordSpotting/CtcModels.swift`, `ASR/Cohere/CoherePipeline.swift`, `Shared/CoreAIStorage.swift`, `ASR/LFM3Audio/*`.
- [FluidAudio releases](https://github.com/FluidInference/FluidAudio/releases) (v0.18.0–v0.18.6 notes), fetched 2026-12-08.
- [Documentation/ASR/LFM3Audio.md @ v0.18.6](https://github.com/FluidInference/FluidAudio/blob/v0.18.6/Documentation/ASR/LFM3Audio.md): "Core AI (macOS 27 / iOS 27+)".
- [SE-0450 Package traits](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0450-swiftpm-package-traits.md) and [Apple `Trait` docs](https://developer.apple.com/documentation/packagedescription/trait): traits are SwiftPM 6.1+.
- Biscotti repo: `Packages/Transcription/Package.swift`, `experiments/STTLab/Package.swift` (both tools 6.0), `CLAUDE.md` (Xcode 26.3 pin).
