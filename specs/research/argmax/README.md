# ArgMax STT + Diarization Research

## Summary

**V1 models:** **WhisperKit** (`openai_whisper-large-v3-v20240930_626MB`) for speech-to-text and **SpeakerKit** (Pyannote v4 community-1, `argmaxinc/speakerkit-coreml`, ~33 MB) for speaker diarization -- both fully on-device, both free, both from the `argmax-oss-swift` SDK (MIT-licensed). Parakeet V3 and nvidia/sortformer-v2-1 are exclusively Argmax Pro SDK features and cannot be used on the free tier. Custom vocabulary is also Pro-only, but a partial workaround exists via Whisper's `promptTokens` (initial prompt) mechanism. Run the ML pipeline in an **XPC service** to isolate crashes and memory spikes from the host app, with a Swift actor managing model lifecycle inside the service. XPC isolation is standard, well-understood macOS tech; the only items to confirm during implementation are ANE access from the helper, the sandbox-container model-cache path, and memory behavior under pressure on 8 GB Macs (see Gotcha #3).

**Licensing note:** The `argmax-oss-swift` package is MIT-licensed, but vendors HuggingFace Hub Swift and Tokenizers sources under their original Apache-2.0 license inside ArgmaxCore. The free SpeakerKit community model (`speakerkit-coreml`) is CC-BY-4.0.

> **Validated (Phase 11 / V3, Apple M4, macOS 15).** The WhisperKit + SpeakerKit pipeline was exercised end-to-end via the ArgMaxKit CLI against a 25s, 3-speaker clip (models pre-cached). STT transcription, word-level confidences, multi-speaker diarization, JSON output, custom-vocabulary prompt bias, sequential loading, and error handling all work. Steady-state speed was ~0.43× real-time on warm models. **Three findings folded into Risks & Gotchas below:** (13) word-level `probability` is the real confidence signal — **segment-level `confidence` came back `0`** (unpopulated in free SDK v1.0.0); (14) Whisper emits **trailing hallucinated segments with timestamps past the audio length** (a low-confidence "Thank you" at 52.5s on a 25.1s clip) — production must clamp/drop out-of-range segments; (15) a CLI bug where `--json` diagnostics polluted stdout was found and fixed (diagnostics → stderr). Full per-test results: [`experiments/ArgMaxKit/VALIDATION.md`](../../experiments/ArgMaxKit/VALIDATION.md). NOT exercised here (to confirm during production implementation, not research): ANE access + sandbox cache path + 8 GB memory behavior for the XPC processor (Gotcha #3 — standard isolation, integration details only), the quantized model variant, and any long/overlapping-speech stress test.

## Key Questions & Findings

### 1. Model Confirmation (PRIORITY): Parakeet V3 & sortformer-v2-1 on Free SDK

**Finding: Neither model is available on the free SDK. Both are Pro-only.**

- **Parakeet V3** is Argmax's optimized reimplementation of NVIDIA's Parakeet for Apple Silicon. It is distributed exclusively through the Argmax Pro SDK ([`argmaxinc/parakeetkit-pro`](https://huggingface.co/argmaxinc/parakeetkit-pro) HuggingFace repo, licensed under `argmax-fmod-license`) and requires a paid license. The `nvidia_parakeet-v3_494MB` model variant lives in that repo, including `AudioEncoder.mlmodelc`, `MelSpectrogram.mlmodelc`, `MultimodalLogits.mlmodelc`, and `TextDecoder.mlmodelc`. The free SDK (`argmax-oss-swift`) ships only OpenAI Whisper model variants via WhisperKit. The Argmax blog post "[Nvidia Frontier Speech Models on Argmax SDK](https://www.argmaxinc.com/blog/nvidia-frontier-speech-models-on-argmax-sdk)" explicitly positions Parakeet as a Pro feature. The README's Pro section lists "9x faster and higher accuracy models such as Nvidia Parakeet V3" as a Pro benefit.
- **nvidia/sortformer-v2-1** powers SpeakerKit Pro's diarization engine. With the launch of [Argmax Pro SDK 2](https://www.argmaxinc.com/blog/argmax-sdk-2), Argmax open-sourced their Pyannote v4 (community-1) implementation and moved to Sortformer for the Pro tier. The free `SpeakerKit` uses Pyannote v4 only; Sortformer models live in the `argmaxinc/speakerkit-pro` HuggingFace repo (168 MB total, includes sortformer + clusterer + embedder + segmenter).

**V1 model choices:**

| Component | V1 Choice (free, on-device) | Pro Alternative (paid) | Quality Notes |
|-----------|---------------------------|----------------------|---------------|
| STT | `openai_whisper-large-v3-v20240930_626MB` (~626 MB on disk, quantized Sept 2024 large-v3) | Parakeet V3 (494 MB, 9x faster) | ArgMax-recommended model. Non-turbo large-v3, quantized. Smaller download than the turbo variants (626 MB vs 1.3-3.1 GB). |
| Diarization | Pyannote v4 (community-1) via SpeakerKit (~33 MB, `argmaxinc/speakerkit-coreml`) | Sortformer v2-1 via Pro SDK; or Precision-2 via Argmax Marketplace (see future upgrade note in Recommendation) | "Matches the error rate of state-of-the-art systems such as Pyannote across 13 datasets" per Argmax |

Both V1 models are genuinely capable. Whisper large-v3-turbo is the industry standard open STT model optimized for speed (809M params, 4 decoder layers vs 32 in full large-v3, ~4-8x faster), and Pyannote v4 community-1 is well-regarded for diarization. The Pro models offer additional speed (Parakeet is ~9x faster than Whisper) and incrementally better diarization accuracy (Sortformer/Precision-2), but the free tier is solid for V1.

**Sources:**
- [argmax-oss-swift GitHub README](https://github.com/argmaxinc/argmax-oss-swift)
- [Nvidia Frontier Speech Models on Argmax SDK (blog)](https://www.argmaxinc.com/blog/nvidia-frontier-speech-models-on-argmax-sdk)
- [Argmax Pro SDK 2 (blog)](https://www.argmaxinc.com/blog/argmax-sdk-2)
- [SpeakerKit announcement (blog)](https://www.argmaxinc.com/blog/speakerkit)
- [pyannoteAI on Argmax SDK (blog)](https://www.argmaxinc.com/blog/pyannote-argmax)
- [argmaxinc/whisperkit-coreml on HuggingFace](https://huggingface.co/argmaxinc/whisperkit-coreml)
- [argmaxinc/speakerkit-coreml on HuggingFace](https://huggingface.co/argmaxinc/speakerkit-coreml) -- 33.1 MB total
- [argmaxinc/speakerkit-pro on HuggingFace](https://huggingface.co/argmaxinc/speakerkit-pro)
- [argmaxinc/parakeetkit-pro on HuggingFace](https://huggingface.co/argmaxinc/parakeetkit-pro)
- [pyannote/speaker-diarization-precision-2 on HuggingFace](https://huggingface.co/pyannote/speaker-diarization-precision-2)
- [pyannoteAI Pricing](https://www.pyannote.ai/pricing)

---

### 2. Model Download & Storage

**How models are downloaded:**
Both WhisperKit and SpeakerKit download models automatically from HuggingFace on first use. The Swift HuggingFace Hub client (vendored into ArgmaxCore as of v1.0.0) handles the download.

- `WhisperKit()` with no arguments auto-selects and downloads the recommended model for the device.
- `WhisperKit(WhisperKitConfig(model: "large-v3_turbo"))` pins a specific variant (use `"large-v3_turbo_1307MB"` for the quantized turbo).
- `SpeakerKit()` uses `PyannoteConfig()` defaults and downloads from `argmaxinc/speakerkit-coreml`.
- Models can be pre-downloaded via `diarizer.downloadModels()` / background download APIs.
- Background downloads are supported: `modelStore.downloadModelInBackground()` persists progress across foreground-to-background transitions and survives app kills on iOS.

**Where models are stored on disk:**

> **Corrected after implementation (Project: Transcription).** The actual default for `argmax-oss-swift` v1.0.0 is **not** `~/.cache/huggingface/hub/`. The vendored Hub client (`ArgmaxCore.HubApi`) defaults `downloadBase` to **`~/Documents/huggingface`**, and resolves a repo to `downloadBase/models/<repo-id>` (no `snapshots/<revision>` indirection):
> ```
> ~/Documents/huggingface/models/argmaxinc/whisperkit-coreml/openai_whisper-large-v3_turbo/…
> ~/Documents/huggingface/models/argmaxinc/speakerkit-coreml/…
> ```
> Dropping a multi-GB cache into `~/Documents` is wrong for app-support data, so **Biscotti overrides `downloadBase` to `~/Library/Application Support/Biscotti`** (see `Packages/Transcription/Sources/Transcription/ModelStorage.swift`). Models then live at `~/Library/Application Support/Biscotti/models/argmaxinc/{whisperkit,speakerkit}-coreml/…`. The override is passed to `WhisperKitConfig(downloadBase:)`, `WhisperKit.download(downloadBase:)`, and `PyannoteConfig(downloadBase:)` at every construction site.

> **Corrected after implementation (partial downloads are cached forever).** In `argmax-oss-swift` v1.1.0 and v1.1.1 (and upstream `main` as of 2026-12), `ModelDownloader.resolveRepo` treats a repo as cached when each download-pattern folder is merely non-empty, and the offline snapshot only validates the files that *are* present (LFS hashes) — it never compares against the repo's file list ([argmax-oss-swift#491](https://github.com/argmaxinc/argmax-oss-swift/issues/491)). An interrupted download (app quit, sleep, network drop) is therefore accepted on every launch and CoreML fails at load time (before the workaround below, surfaced as `diarizationFailed`, since SpeakerKit loaded lazily on the first diarization). v1.1.1 ([PR #534](https://github.com/argmaxinc/argmax-oss-swift/pull/534)) only stops reporting *cancelled* downloads as successful. WhisperKit's own download (`WhisperKit.download`) snapshots online whenever the network is up, so it re-fetches missing files; SpeakerKit (`resolveRepo`) never does.
>
> **Biscotti's workaround: `ModelCache` (`Packages/Transcription/Sources/Transcription/ModelCache/`).**
>
> - **No hard-coded file list.** The expected files come from the repo itself via the SDK's public `ModelDownloader.fetchFilenames(matching:)`, using the SDK's own patterns (`ModelInfo.segmenter()/.embedder()/.plda().downloadPattern` for SpeakerKit; WhisperKit's `"*<variant>/*"` for Whisper) at the repo and revision the SDK downloads from (`main`, deliberately unpinned so upstream fixes and repackaging reach users). Listed paths are checked at the layout the Hub writes (`<downloadBase>/models/<repo>/<path>`).
> - **Manifest.** Once a download verifies against that listing, Biscotti writes `models/.biscotti/<component>.manifest.json` (files, SDK version, timestamp) atomically, as the last step. The write is best effort: if it fails, the error is logged and the download still succeeds; with no manifest, the next call checks against the listing again.
> - **Presence (`modelsPresent`) is offline.** With a manifest, every file it lists must exist. Without one (an install from before manifests), every folder the source fills must be non-empty, ignoring hidden files (which the SDK's own `patternsExistLocally` counts), and hold a `.mlmodelc`; so a legacy install whose SpeakerKit repair deleted a folder and then failed reads as not downloaded. Such installs are adopted (manifest written) or repaired on the next download call.
>
> **What `ensureModelsDownloaded` does, by state** (per component):
>
> - **Complete** (manifest present, every file exists). The SDK download still runs, so upstream model updates arrive (as they did when WhisperKit re-resolved on load). If it fails (e.g. offline), that is logged and the complete local copy is kept: no error, no breaker. The exception: the SDK deletes a file it is replacing before moving the new copy in and does not restore it if the move fails, so after a failed update the manifest's files are checked again; if one is gone, the call fails with a retriable `downloadFailed` (no breaker) and the next call repairs it.
>   - WhisperKit: after a successful download the repo is listed again and the manifest rewritten if the list changed. A listed file the SDK did not fetch keeps the complete local copy rather than deleting it.
>   - SpeakerKit skips that listing: its cache check keeps a valid local copy without fetching additions, so the listing would only cost a network call per job.
> - **Incomplete** (a fresh listing names a file that is missing). Repair (below), then verify the result against the listing and write the manifest. The only state that deletes anything, and only a fresh listing (which also proves the Hub is reachable) decides what to delete.
> - **Incomplete, offline** (the manifest names a missing file, no listing). Nothing is deleted. The SDK download runs; if files the manifest lists are still missing, the call fails with a retriable `downloadFailed` naming them (no breaker), instead of succeeding on a partial copy that SpeakerKit's offline check accepts and the model load would then fail on.
> - **Unknown** (no manifest and no usable listing: offline, Hub error, or a listing matching none of the source's folders). Nothing is deleted and no manifest is written; the SDK download runs as before. If a model folder is still empty afterwards (a legacy install whose repair deleted it and was interrupted), the call fails with a retriable `downloadFailed` (no breaker).
>
> **Repair:**
>
> - **SpeakerKit** deletes the folders holding missing files, then downloads. Its `resolveRepo` skips any non-empty pattern folder (`patternsExistLocally`), so the folder must go for the SDK to fetch again.
> - **Whisper** deletes nothing (the folder is 626 MB to 3 GB). `WhisperKit.init(download: true)` with no `modelFolder` goes through `WhisperKit.download` (verified in v1.1.1: `setupModels` → `download` → `getFilenames` + online `snapshot`, never `resolveRepo`), and the Hub client re-fetches any file missing on disk. Biscotti's download step calls `WhisperKit.download` directly (and SpeakerKit's `ModelDownloader.resolveRepo` with the same patterns), the same calls the inits make, so it can pass the progress callback the inits drop (see "Download status" below).
> - Nothing outside the models directory is ever deleted.
>
> **No download loop:**
>
> - Repair runs only inside `ensureModelsDownloaded` (Settings/onboarding download and pre-transcription): never on load, on a timer, or on a load error.
> - Each call deletes at most the SpeakerKit folders holding missing files and runs the SDK download once, with no retry.
> - If files are still missing right after a successful SDK download, nothing is blamed until drift is confirmed:
>   - The SDK download ran offline: the call fails with a retriable error; no breaker. `HubApi.snapshot` goes offline when `NWPathMonitor` says so and then validates only the files present and reports success, which looks like drift. The evidence is the SDK's progress callback: in v1.1.1 the online snapshot always reports at least once (at the very end) and the offline one never does, so a download with no report did not reach the Hub, whatever the network state is by the time it is verified.
>   - Otherwise the repo is listed again. Second listing fails: retriable error; no breaker.
>   - Second listing explains the gap (upstream changed): the result is verified against it.
>   - Only files the second listing adds are missing (added upstream after the SDK listed the repo): retriable error; no breaker.
>   - Files both listings name are still missing: our detector disagrees with the SDK (drift). A persistent **circuit breaker** trips (`models/.biscotti/<component>.repair-breaker.json`, scoped to the SDK version): a fault is logged naming the files, the error is surfaced once, and repair stays off for that component (trusting the SDK) until the user deletes the models or the SDK version changes. Worst case: one wasted download per component per SDK version, once the breaker is recorded; if it cannot be written (the records folder is not writable), the error is logged and the next call may repair again.
>
> **Load paths are read-only.** The engine and `SpeakerAnalyzer` build WhisperKit/SpeakerKit with `download: false`, `load: true` and `modelFolder` set to the cache folder, so loading never lists, downloads or writes model files. Both load when the instance is created (SpeakerKit too, not lazily in `diarize`), so the engine's load runs inside its serialization (below) and missing files fail there as `modelLoadFailed` (`SpeakerAnalyzer`, which is not serialized, rethrows the SDK's load error). WhisperKit's tokenizer still resolves as before (model folder or the SDK's tokenizer cache, fetched only if absent; a separate repo `ModelCache` does not manage). A download that replaces files marks the loaded model stale; the download itself never unloads it, and the next load replaces it. That reload assumes jobs on one engine run one at a time, as every caller does (`TranscriptionService` runs one job at a time; each XPC connection has its own engine).
>
> **Locking and overlapping calls:**
>
> - **Across processes and engines:** every download, repair and delete holds an advisory `flock` on a per-component lock file (`models/.biscotti/<component>.lock`), so the app's XPC worker, its two connections' engines, `voiceprint-cli` and ManualTestApp never delete each other's in-flight files, and a multi-GB Whisper download does not hold up Speaker ID. On a file system without `flock` support (`ENOTSUP`/`EOPNOTSUPP`, e.g. a home folder on SMB/AFP) the lock is skipped with a logged error rather than failing every download.
> - **Lock files are never deleted** (an unlinked lock file lets the next caller lock a fresh file alongside the holder): `Transcriber.clearCache()` uses `ModelCache.deleteAll()`, which takes every lock and keeps the lock files.
> - **Within an engine:** downloads, repairs, loads and deletes in `InProcessTranscriptionEngine` are serialized per engine instance (the XPC worker runs one engine per connection); engines in the same process coordinate only through the file locks.
> - **Cancellation** is reported as `CancellationError`, not a download failure, also when the SDK download (or the XPC worker) returns after the caller cancelled; a call cancelled by the time the SDK download returns does not verify, write a manifest or trip the breaker. Waiting behind another call in the same engine is not cancellable: a download or delete cancelled while queued still waits for the call ahead to finish, then stops before any disk, lock or network work.
>
> **Catching drift.** Live contract tests in `make test-ai` (`ModelCacheContractTests`) download for real and check the listing-based detector agrees with the SDK:
>
> - SpeakerKit: a real download is complete and gets a manifest; the update step keeps the complete copy; files sit at the paths the SDK's `localRepoLocation` uses; repair after deleting a file; the read-only load config loads.
> - Whisper: the cached model verifies; then, on a copy in a temp cache (so the app's models are never touched), WhisperKit's model folder is the folder we check, a missing file is re-fetched without deleting the folder, and the read-only load config loads.
> - **Upstream canary:** a partial SpeakerKit folder must still be accepted by the SDK's own `resolveRepo(download: false)`. When argmax fixes #491 that test fails, telling us to retire the workaround.
> - `ArgmaxSDK.version` (the breaker's scope) is checked against `Packages/Transcription/Package.resolved` by a gating test. The generated app projects resolve the SDK themselves and could pick up a newer one, which fails safe (the breaker is not re-armed until the constant is bumped).
>
> Separately, typed errors now cross XPC via `TranscriptionNSErrorBridge` (previously the detail string was dropped and the client saw "TranscriptionError error 5").

The `WhisperKitConfig.modelFolder` property pins an exact folder (bypassing the Hub layout); `downloadBase` (above) is the right knob for relocating the whole cache. The `HF_HUB_CACHE` environment variable is **not** honored by this vendored client.

**Download progress is unusable — report a status message instead.** The Hub client's `Progress` (the value passed to `WhisperKit`'s `progressCallback`) is **file-count weighted**: `snapshot(...)` builds `Progress(totalUnitCount: filenames.count)` and gives every file `pendingUnitCount: 1` *regardless of size*, downloading them sequentially. For the whisper repo (several small files + one multi-GB weight file) the bar jumps to ~85% as the small files finish, then crawls through the last ~15% during the bulk of the actual download. The true byte counts exist one layer down (`Downloader` gets `totalBytesWritten/totalBytesExpectedToWrite` and streams to an `.incomplete` file) but are **not** surfaced in a byte-weighted aggregate, and the `(Progress, Double?)` overload's `Double` is throughput/speed, not a byte fraction. Rather than hack around it (disk polling, or our own HEAD-request size weighting), **Biscotti shows no percentage** — `ensureModelsDownloaded(status:)` reports a per-stage status string ("Downloading speech-to-text model", "Downloading speaker ID model") and the UI shows a spinner + that message.

**Download status reflects real downloads, not checks.** Every transcription job runs `ensureModelsDownloaded` first, and for a complete model that is an update check (WhisperKit lists the repo and HEADs every file; SpeakerKit validates its cache offline). Announcing "Downloading…" up front flashed the message on every job, so the engine announces a component (status message, `.downloading` on the `Transcriber` status stream, and on the engine's status machine when the models are not loaded) only when it really downloads:

- **Missing, partial, unknown, or repair** (`ModelCache` knows offline, or from the listing, that files are missing; or there is no manifest and no listing): announced at once, before the download.
- **Repair off (breaker tripped), no manifest, every model folder filled**: the exception to the unknown-state rule. `ModelCache` skips the listing (repair is off) and the folders look installed, so it does not announce up front; the SDK download runs and the component is announced only if the SDK reports a transfer, as for a complete model. With a manifest naming a missing file, or an empty model folder, it is still announced at once.
- **Complete** (manifest present, every file exists): silent, unless the SDK starts transferring bytes, i.e. an upstream update; then it is announced at that moment. The signal is the SDK's own progress callback (`WhisperKit.download(progressCallback:)`, `ModelDownloader.resolveRepo(progressCallback:)`). Verified in v1.1.1 (`HubApi.swift`): `HubFileDownloader.download` returns before reporting for a file that is up to date, and reports (with the throughput in `.throughputKey`) only while bytes move; `snapshot` also reports once at the very end, every file complete, whether or not anything transferred, so `ModelCache.showsTransfer` counts a report only if a file is still incomplete or a throughput is present. SpeakerKit's complete path validates offline and never reports.

The engine's status machine returns to its earlier state (`needsDownload`, which also means "not loaded", or `ready`) when a download finishes or is cancelled (a cancelled call that started at an error ends at `needsDownload`), so `.downloading` never sticks and models still loaded stay `ready`; models already on disk load straight from `needsDownload`. `TranscriptionService` still delays showing the download subtitle (`DownloadPhaseGate`), which smooths genuinely short downloads.

**On-disk sizes:**

| Model | Identifier in `whisperkit-coreml` | Size | WER / QoI | Notes |
|-------|----------------------------------|------|-----------|-------|
| **Whisper large-v3 (Sept 2024, quantized)** | `openai_whisper-large-v3-v20240930_626MB` | **~626 MB** | -- | **V1 choice (ArgMax-recommended).** Non-turbo large-v3, quantized. Smaller download than turbo variants. |
| Whisper large-v3-turbo (full-precision) | `openai_whisper-large-v3_turbo` | ~3.1 GB | 2.41% / 99.8% | 809M params, full f16 weights. Best accuracy in the turbo family, but triggers `promptTokens` empty-output bug (Gotcha #16). |
| Whisper large-v3-turbo (quantized) | `openai_whisper-large-v3_turbo_1307MB` | ~1.3 GB | 2.6% / 97.7% | Mixed-bit quantized turbo variant. |
| Whisper large-v3-turbo (aggressive quant) | `openai_whisper-large-v3_turbo_1049MB` | ~1.0 GB | 4.81% / 91% | Noticeable accuracy drop. |
| Whisper large-v3-turbo (QLoRA compressed) | `openai_whisper-large-v3_turbo_954MB` | ~954 MB | -- | QLoRA compressed encoder+decoder variant. |
| **SpeakerKit Pyannote v4 (community-1)** | (in `speakerkit-coreml` repo) | **~33 MB** | -- | Includes segmenter + embedder + clusterer CoreML models. |

All WhisperKit models are in the [`argmaxinc/whisperkit-coreml`](https://huggingface.co/argmaxinc/whisperkit-coreml) HuggingFace repo (30.8 GB total repo). Only the selected variant is downloaded. SpeakerKit models are in [`argmaxinc/speakerkit-coreml`](https://huggingface.co/argmaxinc/speakerkit-coreml) (33.1 MB total repo).

**First-run download UX:**
- Initial model loading may take 15-90 seconds because CoreML compiles the models on-device after the first download.
- Subsequent loads are "near-instant thanks to the OS-level compiled model cache" (Apple's `.mlmodelc` compilation cache).
- The download for the full-precision turbo model (~3.1 GB) will take several minutes depending on connection speed; the quantized `_1307MB` variant is faster to download and may be a better default. SpeakerKit's ~33 MB model downloads quickly.
- Biscotti should show a progress UI on first run ("Downloading speech models...") with the option to retry on failure. The SDK supports progress callbacks.

**Sources:**
- [Managing Models (Argmax Docs)](https://app.argmaxinc.com/docs/guides/managing-models)
- [HuggingFace Hub cache documentation](https://huggingface.co/docs/huggingface_hub/en/guides/manage-cache)

---

### 3. Transcript Output Shape

WhisperKit's `transcribe()` returns `[TranscriptionResult]`. SpeakerKit's `diarize()` returns `DiarizationResult`. They are merged via `diarization.addSpeakerInfo(to: transcription)`.

**WhisperKit types** (from [Models.swift](https://github.com/argmaxinc/WhisperKit/blob/main/Sources/WhisperKit/Core/Models.swift)):

```swift
// TranscriptionResult (reference type, thread-safe with @TranscriptionPropertyLock)
public class TranscriptionResult {
    public var text: String
    public var segments: [TranscriptionSegment]
    public var language: String
    public var timings: TranscriptionTimings
    public var seekTime: Float?
}

// TranscriptionSegment (value type, Hashable + Codable + Sendable)
public struct TranscriptionSegment {
    public var id: Int
    public var seek: Int
    public var start: Float          // seconds
    public var end: Float            // seconds
    public var text: String
    public var tokens: [Int]
    public var tokenLogProbs: [[Int: Float]]
    public var temperature: Float
    public var avgLogprob: Float
    public var compressionRatio: Float
    public var noSpeechProb: Float
    public var words: [WordTiming]?  // populated when wordTimestamps=true
    public var duration: Float       // computed: end - start
}

// WordTiming (value type, Codable + Sendable)
public struct WordTiming {
    public var word: String
    public var tokens: [Int]
    public var start: Float          // seconds
    public var end: Float            // seconds
    public var probability: Float
    public var duration: Float       // computed
}
```

**SpeakerKit types** (from [SpeakerKit source](https://github.com/argmaxinc/argmax-oss-swift/tree/main/Sources/SpeakerKit)):

```swift
// DiarizationResult (value type, Sendable)
public struct DiarizationResult {
    public let speakerCount: Int
    public let totalFrames: Int
    public let frameRate: Float
    public private(set) var segments: [SpeakerSegment]
    public var timings: (any DiarizationTimings)?
    // Public since v1.1.0 (was internal in v1.0.0 — see section 6 erratum):
    public private(set) var speakerCentroidEmbeddings: [Int: [Float]]
    // centroidCosineDistance(between:and:) -> Float  (range 0.0-2.0)
    // nearestSpeakerCentroid(to:) -> (speakerId: Int, distance: Float)?
    // Methods (public):
    // addSpeakerInfo(to:strategy:) -> [[SpeakerSegment]]
}

// SpeakerSegment (value type, Identifiable + Sendable)
public struct SpeakerSegment {
    public let id: UUID
    public let speaker: SpeakerInfo
    public let startTime: Float
    public let endTime: Float
    public let frameRate: Float
    public var startFrame: Int       // computed
    public var endFrame: Int         // computed
    public let transcription: TranscriptionSegment?
    public let speakerWords: [SpeakerWordTiming]
    public var text: String          // computed from speakerWords
}

// SpeakerInfo (enum, Hashable + Codable + Sendable)
public enum SpeakerInfo {
    case noMatch
    case multiple([Int])
    case speakerId(Int)              // cluster ID (0-based integer)
    // Computed:
    // speakerId: Int?
    // speakerIds: [Int]
    // description: "Speaker 1", "Multiple Speakers: [1, 2]", etc.
}

// SpeakerWordTiming (value type)
public struct SpeakerWordTiming {
    public let wordTiming: WordTiming
    public let speaker: SpeakerInfo
}
```

**Merging transcription + diarization:**
```swift
let speakerSegments: [[SpeakerSegment]] = diarization.addSpeakerInfo(to: transcription)
```
Two matching strategies:
- `.subsegment` (default): splits transcription segments at word gaps, assigns speakers to sub-segments. Uses `betweenWordThreshold` (default 0.15s) to split on pauses.
- `.segment`: assigns one speaker to each full transcription segment.

The result is `[[SpeakerSegment]]` -- an array of groups, where each group is an array of `SpeakerSegment` that includes the `speaker: SpeakerInfo`, timing info, and `speakerWords: [SpeakerWordTiming]` for word-level speaker attribution.

**Important note on word timestamps:** The free SDK provides word-level timestamps via `DecodingOptions(wordTimestamps: true)`, but these are Whisper's native word timestamps, not forced-alignment quality. The blog notes: "You lose word-level forced alignment in the open-source path." The word timestamps are still useful and good enough for matching with diarization, but they are not as precise as what the Pro SDK provides.

---

### 4. Custom Vocabulary Support

**Finding: Full custom vocabulary is Pro-only. A partial workaround exists for the free SDK.**

The Argmax Pro SDK supports up to 3,000 custom keywords that operate at runtime without model retraining. This is described as exceeding "most cloud APIs limited to a few hundred."

**Free SDK workaround via `promptTokens`:**
WhisperKit's `DecodingOptions` exposes:
- `promptTokens: [Int]?` -- "conditioning prompt for decoder" (equivalent to OpenAI Whisper's `initial_prompt`)
- `prefixTokens: [Int]?` -- "initial prefix for decoder"

The established workaround (from OpenAI Whisper community) is to set `promptTokens` to a tokenized string listing domain-specific terms. For example:
```swift
// Tokenize a prompt like: "Meeting about Biscotti App with Acme Corp. Participants: Sam, Jordan."
let promptText = "Transcript of a meeting about Biscotti App with Acme Corp. Participants: Sam, Jordan."
let promptTokens = tokenizer.encode(text: promptText)
let options = DecodingOptions(promptTokens: promptTokens)
```

This biases the decoder toward recognizing listed terms. It is not as reliable as the Pro SDK's custom vocabulary (which uses a separate vocabulary-matching pass), but it measurably helps with proper nouns, company names, and technical terms.

**Limits of the workaround:**
- The Whisper prompt window is ~224 tokens (about 100-150 words); you cannot list thousands of terms.
- It is a soft bias, not a guarantee -- the model may still mishear uncommon words.
- No word-level boosting or scoring; it is all-or-nothing on the prompt context.

**⚠️ Silent total-failure mode — FIXED in v1.1.0 (hardware-validated in v1.0.0, Project A.5 — Apple silicon, macOS 15):**
In argmax-oss-swift v1.0.0, certain prompts made WhisperKit return an **entirely empty transcript** (zero segments, no error). Observed triggers: uppercase terms (e.g. `NASA`), certain term orderings/combinations even when lowercase. Root cause (confirmed in [PR #514](https://github.com/argmaxinc/argmax-oss-swift/pull/514)): the decode loop's early-exit checks (EOT during prefill, first-token confidence) honored throwaway tokens from the forced prompt, causing immediate segment termination. **Fixed in v1.1.0** — the EOT check ignores prefill steps, and the first-token confidence check is anchored at the first real decoded token.

**Mitigations (defense-in-depth, less critical now that root cause is fixed):**
- **Guard against empty output:** if a vocab-conditioned pass returns zero segments, **re-run without the prompt** — still a good safety net even with the fix.
- **Cap/curate** the term set; treat the prompt as best-effort.
- The Pro custom-vocabulary API (a separate vocabulary-matching pass, not prompt conditioning) avoids this class of issue entirely.

**Recommendation:** Use the `promptTokens` approach in the free SDK. Build the API to accept a `[String]` vocabulary list, format it into a natural-language prompt, tokenize it, and pass it as `promptTokens`. This lets us swap to Pro's custom vocabulary later with no API change for callers. See Gotcha #16. The blanking bug is **fixed in argmax-oss-swift v1.1.0** ([PR #514](https://github.com/argmaxinc/argmax-oss-swift/pull/514)) — the `make test-ai` custom-vocab test (`customVocabWordMatch`) is re-enabled and **passes on hardware** (2026-08-23). `VocabularyFormatter` preserves original term casing (the v1.0.0 lowercasing workaround was removed after on-hardware verification confirmed mixed case works with v1.1.0 and that lowercasing actually degraded accuracy — see Gotcha #16). The empty-output re-run guard (mitigation b) remains deferred — less critical now that the root cause is fixed, but still a good defense-in-depth measure.

**Sources:**
- [OpenAI Whisper prompt vs prefix discussion](https://github.com/openai/whisper/discussions/117)
- [Suggesting vocab for accuracy (Whisper community)](https://github.com/openai/whisper/discussions/328)
- [WhisperKit Configurations.swift source](https://github.com/argmaxinc/whisperkit/blob/main/Sources/WhisperKit/Core/Configurations.swift)

---

### 5. Input Streams: 1 vs 2

**Finding: The SDK takes a single merged `[Float]` audio array. It does not support time-aligned separate streams.**

Both `whisperKit.transcribe(audioArray:)` and `speakerKit.diarize(audioArray:)` accept a single `[Float]` array (16 kHz PCM). There is no API for providing two separate streams (mic + system audio) to aid diarization.

**Recommendation:**
- **Record** mic and system audio as separate streams (per audio research R1) for maximum flexibility.
- **Merge** the streams into a single mono mixdown before feeding to the SDK.
- **Use the known stream provenance** as a heuristic to identify "me": if the mic-only stream has audio energy at a timestamp where SpeakerKit identifies a speaker transition, the speaker active on the mic stream is likely "me." This is post-processing logic in Biscotti, not an SDK feature.
- Store both the separate streams and the merged file so we can re-process later if the SDK adds multi-stream support.

---

### 6. Diarization Labels & Cross-File Speaker ID

**Speaker labels:** SpeakerKit assigns integer cluster IDs (0-based) via `SpeakerInfo.speakerId(Int)`. The `description` property renders these as "Speaker 0", "Speaker 1", etc. There are also `.noMatch` and `.multiple([Int])` cases. The labels are **per-file** -- they are assigned by clustering within a single audio file and are not consistent across files.

**Cross-file speaker identification:**
- SpeakerKit exposes `speakerCentroidEmbeddings: [Int: [Float]]` on `DiarizationResult` — these are **256-dim** raw centroid embedding vectors for each speaker cluster, unnormalized (plain arithmetic mean of per-window embeddings). Cosine distance range is `[0, 2]`. Zero-magnitude vectors return the sentinel `1.0`, not an error — guard against them explicitly.
- `DiarizationResult.centroidCosineDistance(between:and:)` computes cosine distance between two embedding vectors (range 0.0-2.0).
- `DiarizationResult.nearestSpeakerCentroid(to:)` returns `(speakerId: Int, distance: Float)?` (not `Int?` as previously documented).
- **PLDA centroid embeddings (evaluated and removed):** SpeakerKit internally computes PLDA-projected per-window vectors via the `PldaProjector` CoreML model (pyannote-v4/W32A32), used for VBx clustering. Biscotti previously exposed these via a fork (`speakerPLDACentroidEmbeddings`), but on-hardware evaluation showed PLDA centroids did not outperform raw centroids for cross-recording matching. The fork dependency and all PLDA code paths were removed; Biscotti now uses only raw (256-dim) centroids from the public SDK.
- With `.trainableOnly` centroid source, a speaker whose windows are all heavily overlapped gets **no key at all** in the centroid dictionary — still present in `segments`. Use `if let`, never `[id]!`.
- **Embedding space versioning:** the embedder model version/variant (e.g. `pyannote-v3/W8A16`) is chosen at runtime by OS version. Embeddings from different spaces cannot be compared. Every stored embedding must be stamped with its space key.

> **ERRATUM (verified in E3 against argmax-oss-swift v1.0.0; UPDATE: resolved in v1.1.0):** `speakerCentroidEmbeddings`, `centroidCosineDistance(between:and:)`, and `nearestSpeakerCentroid(to:)` were **not** public API on `DiarizationResult` in v1.0.0. **In v1.1.0, speaker centroid embeddings are now available from a public interface** ([PR #463](https://github.com/argmaxinc/argmax-oss-swift/pull/463)). Cross-file speaker matching via centroid embeddings is now feasible.

**Recommendation for Biscotti (implemented):**
- Biscotti stores raw (256-dim) centroid embeddings from every diarization result as `Voiceprint` rows on `TranscriptRecord`. Stored as `Data` (little-endian Float32) because SwiftData cannot materialize `[Float]` from on-disk stores in SPM modules. (PLDA 128-dim embeddings were previously stored alongside raw but were removed after evaluation showed they did not improve matching accuracy.)
- The `VoiceprintMatching` module compares new speakers against the stored corpus using cosine distance, with confidence levels (high/medium/low/ambiguous/none). A `<voiceprint_matches>` report is passed to the LLM for speaker-name inference.
- `voiceprint-cli backfill` re-runs diarization on existing meetings to populate voiceprints retroactively. `voiceprint-cli metrics` evaluates matching accuracy via leave-one-meeting-out cross-validation.
- SpeakerKit uses the public `argmaxinc/argmax-oss-swift` release (`from: "1.1.1"`). No fork is required.

---

### 7. Isolation & Lifecycle

#### Isolation Architecture: XPC Service (Recommended)

**Why XPC over alternatives:**

| Approach | Crash Isolation | Memory Isolation | Main Thread Safety | Complexity |
|----------|----------------|------------------|--------------------|------------|
| **XPC Service** | Full process boundary; crash kills only XPC | Separate address space; memory spike only affects XPC | Guaranteed (separate process) | Medium |
| Background actor | None; crash takes down app | Shared address space; spike affects app | Depends on discipline | Low |
| Subprocess (Process/posix_spawn) | Full | Full | Guaranteed | High (no typed IPC, manual serialization) |

**XPC is the right choice** because:
1. CoreML can throw C++ exceptions that bypass Swift `try/catch` -- in the same process, this is a hard crash. In an XPC service, `launchd` restarts the service transparently.
2. Whisper large-v3-turbo can use significant RAM during inference (estimates below -- to be measured in E3). If the system is under memory pressure, the OS can terminate the XPC service (SIGKILL from Jetsam/memory daemon) without touching the host app. The host sees an `interruptionHandler` callback and can retry.
3. XPC services live in `Contents/XPCServices/` inside the app bundle. They get their own entitlements, can be non-sandboxed even if the host is sandboxed, and are managed by `launchd` (auto-launch on first message, auto-terminate when idle).
4. `NSXPCConnection` provides typed Swift interfaces via `@objc` protocols, making the IPC nearly as clean as a direct function call.

> **WARNING: XPC + WhisperKit/CoreML is UNTESTED.** No public documentation or community reports confirm that WhisperKit and CoreML inference work correctly inside an XPC service. Potential issues include: (a) Neural Engine (ANE) access from an XPC service process -- ANE scheduling may behave differently; (b) the CoreML compiled-model cache (`mlmodelc`) uses paths tied to the calling process's container, which may differ for the XPC service; (c) entitlement requirements for CoreML/ANE from a helper process are undocumented; (d) HuggingFace Hub cache access paths may need explicit configuration. **This MUST be validated early in E3 -- build a minimal XPC + WhisperKit proof-of-concept before building the full library.** If XPC proves unworkable, the fallback is a background Swift actor in-process (loses crash isolation but retains memory isolation via unloading).

**XPC design for Biscotti:**

```
Biscotti.app
├── Contents/
│   ├── MacOS/Biscotti          (main app process)
│   └── XPCServices/
│       └── BiscottiTranscriber.xpc   (ML worker)
│           ├── Info.plist
│           └── BiscottiTranscriber    (executable)
```

The XPC service hosts WhisperKit + SpeakerKit. The main app sends audio file URLs and receives transcript results. The connection protocol:

```swift
@objc protocol TranscriberServiceProtocol {
    func processAudio(
        at fileURL: URL,
        modelName: String,
        customVocabulary: [String],
        reply: @escaping (Data?, Error?) -> Void  // JSON-encoded TranscriptResult
    )
    func downloadModels(
        modelName: String,
        reply: @escaping (Error?) -> Void
    )
    func unloadModels(
        reply: @escaping () -> Void
    )
    func healthCheck(
        reply: @escaping (Bool) -> Void
    )
}
```

Note: `NSXPCConnection` requires `@objc` protocols. Our `TranscriptResult` (Codable) is serialized to JSON `Data` for transport across the XPC boundary, then decoded on the app side. This is a clean separation -- the app never imports WhisperKit/SpeakerKit directly.

**Error recovery:** The host app sets an `interruptionHandler` on the `NSXPCConnection`. If the XPC service crashes:
1. The handler fires.
2. The connection remains valid -- the next message auto-relaunches the service.
3. The app retries the `processAudio` call (or shows an error to the user if it fails again).

#### Memory Lifecycle

**Can STT and diarization run one at a time?**
Yes. WhisperKit and SpeakerKit are independent frameworks with separate models:
- WhisperKit loads the Whisper encoder + decoder CoreML models.
- SpeakerKit loads the Pyannote segmenter + embedder CoreML models.

They share nothing. You can:
1. Load WhisperKit, transcribe, unload.
2. Load SpeakerKit, diarize, unload.
3. Merge results.

This is the recommended approach for memory-constrained devices (8 GB RAM Macs). On 16+ GB Macs, both can be resident simultaneously for speed.

**Peak memory estimates (ESTIMATES -- must be measured in E3):**

The numbers below are derived from public benchmarks and model parameter counts, not from our own profiling. Actual peak memory will depend on audio length, batch size, and CoreML scheduling. E3 must measure these on real hardware.

| Component | Model Params | On-Disk | Estimated Inference Peak | Notes |
|-----------|-------------|---------|-------------------------|-------|
| WhisperKit (`large-v3_turbo`, full f16) | 809M | ~3.1 GB | **~2-3 GB** (estimate) | Full-precision f16 weights; 809M params at 2 bytes/param = ~1.6 GB just for weights, plus activations/KV cache. Public benchmarks cite ~6 GB VRAM on GPU/fp16 (CUDA) but CoreML's unified memory + ANE scheduling is different; expect lower. The previous `large-v3` (1550M params, full) peaked at ~3-4 GB in PyTorch, ~1.5 GB in CoreML quantized. Turbo has ~half the params, so scaling suggests ~1-2 GB for quantized, ~2-3 GB for full f16. |
| WhisperKit (`large-v3_turbo_1307MB`, quantized) | 809M | ~1.3 GB | **~1-1.5 GB** (estimate) | Mixed-bit quantized; substantially lower than full f16. Better fit for 8 GB Macs. |
| SpeakerKit (Pyannote v4 community-1) | small | ~33 MB | **~50-150 MB** (estimate) | 33 MB on disk; embedding computation adds overhead proportional to audio length |
| **Sequential peak** (STT then diarize with unload) | - | - | **~2-3 GB** (full) / **~1-1.5 GB** (quantized) | Whichever stage has the higher peak |
| **Both resident** | - | - | **~2.5-3.5 GB** (full) / **~1.5-2 GB** (quantized) | Not recommended on 8 GB Macs |

**Model load/unload API:**
- WhisperKit: `WhisperKitConfig(load: false)` creates without loading; models load lazily on first `transcribe()`. No explicit `unload()` -- set the `WhisperKit` instance to `nil` to release.
- SpeakerKit: `PyannoteConfig(load: false)` for lazy loading. `diarizer.unloadModels()` explicitly unloads. `diarizer.loadModels()` explicitly loads.

**First-load compilation:** CoreML compiles `.mlpackage`/`.mlmodel` files on-device the first time. This takes 15-90 seconds for Whisper large-v3-turbo (less than full large-v3 due to fewer decoder layers, but the encoder is identical). The compiled `.mlmodelc` is cached by the OS and subsequent loads are near-instant.

**Minimum hardware floor:**
- 8 GB Apple Silicon Mac (M1 base): The full-precision `large-v3_turbo` (~3.1 GB) is a tight fit; public guidance says "large-v3-turbo (1.6 GB model [the original PyTorch checkpoint]) is the largest you should comfortably run" on 8 GB. **Use the quantized `_1307MB` variant on 8 GB Macs**, run STT then diarization sequentially, and unload between. Measure actual headroom in E3.
- 16 GB Apple Silicon Mac: comfortable. Full-precision turbo + SpeakerKit can both be resident simultaneously.
- Intel Macs: **not supported**. CoreML's Neural Engine acceleration requires Apple Silicon. WhisperKit targets arm64 only.
- macOS 15+ required (per our baseline; WhisperKit technically supports macOS 14+).

#### Composing with the processAudio API

Inside the XPC service (pending XPC validation in E3), the flow is:

```swift
actor TranscriberWorker {
    private var whisperKit: WhisperKit?
    private var speakerKit: SpeakerKit?

    func processAudio(fileURL: URL, modelName: String, vocabulary: [String]) async throws -> TranscriptResult {
        // 1. Load audio
        let audioArray = try AudioProcessor.loadAudioAsFloatArray(fromPath: fileURL.path)

        // 2. Load/reuse WhisperKit
        if whisperKit == nil {
            let config = WhisperKitConfig(model: modelName)  // e.g. "large-v3_turbo"
            whisperKit = try await WhisperKit(config)
        }

        // 3. Transcribe
        let options = DecodingOptions(
            wordTimestamps: true,
            promptTokens: formatVocabularyPrompt(vocabulary)
        )
        let transcriptionResults = try await whisperKit!.transcribe(audioArray: audioArray, decodeOptions: options)

        // 4. Load/reuse SpeakerKit (can coexist or unload WhisperKit first on 8GB)
        if speakerKit == nil {
            speakerKit = try await SpeakerKit()
        }

        // 5. Diarize
        let diarization = try await speakerKit!.diarize(audioArray: audioArray)

        // 6. Merge
        let speakerSegments = diarization.addSpeakerInfo(to: transcriptionResults)

        // 7. Package into our TranscriptResult
        return TranscriptResult(from: speakerSegments, diarization: diarization)
    }

    func unloadModels() async {
        whisperKit = nil
        await speakerKit?.unloadModels()
        speakerKit = nil
    }
}
```

The actor runs inside the XPC service process. The main app never loads WhisperKit or SpeakerKit. The XPC service can be idle-terminated by `launchd` when not in use, freeing all model memory.

---

### 8. WhisperKit Live Audio Input (Addendum)

**Does WhisperKit support direct/live audio-buffer input?**

Yes, partially:
- **File-based:** `transcribe(audioPath:)` -- loads and processes a complete file.
- **Float-array-based:** `transcribe(audioArray: [Float])` -- accepts pre-loaded 16 kHz PCM float arrays. This is the primary API for custom audio pipelines.
- **Streaming/live:** The CLI supports `--stream` for microphone input. Programmatically, WhisperKit accepts a `SegmentDiscoveryCallback` to receive incremental results during transcription. The Pro SDK's local server provides a WebSocket-based real-time streaming API.

**Tradeoffs for Biscotti:**

| Approach | Pros | Cons |
|----------|------|------|
| **Capture to file, process after** (current plan) | Lightweight recorder; can re-transcribe with better models; no ML memory during meeting; rock-solid recording | No live transcript; delay after meeting ends |
| **Feed live audio buffers to WhisperKit** | Near-real-time transcript during meeting | ~2-3 GB RAM during entire meeting (full turbo); NPU/GPU load during meeting may cause thermal throttling; model crash takes down recorder; can't easily re-transcribe; diarization doesn't support streaming in free SDK |

**Recommendation:** Stick with the capture-to-file approach. The "lightweight, never-crashing recorder" goal conflicts directly with keeping a multi-GB ML model resident and running inference during the meeting. The WhisperKit streaming capability is documented here for future reference -- if Biscotti ever wants a "live captions" feature (P2+), it could run WhisperKit streaming in a separate XPC service that is independent of the recorder, but this is not V1.

---

## Recommendation

### Models
- **STT (V1):** `openai_whisper-large-v3-v20240930_626MB` via WhisperKit (free SDK). Quantized Sept 2024 large-v3, ~626 MB on disk. ArgMax-recommended model. A single model is used regardless of RAM (sequential loading still used on low-RAM Macs).
- **Diarization (V1):** Pyannote v4 (community-1) via SpeakerKit (free SDK). ~33 MB model, ~1 second for 4 minutes of audio. Fully on-device, CC-BY-4.0 licensed. Matches SotA error rates per Argmax's Interspeech 2025 benchmarks across 13 datasets.

**Future upgrade paths** (not V1):
- **Diarization -- Precision-2:** pyannoteAI's commercial [Precision-2](https://huggingface.co/pyannote/speaker-diarization-precision-2) model claims ~37% better accuracy than community-1. It is available on-device through the [Argmax Marketplace](https://www.argmaxinc.com/blog/pyannote-argmax) as a SpeakerKit-compatible drop-in ("same familiar APIs, no code changes required"). However, it is paid (pricing not public; contact Argmax) and its default cloud API path sends audio to pyannoteAI servers, which conflicts with Biscotti's privacy goals. The on-device Marketplace variant is the only privacy-compatible option. Rejected for V1 due to cost and licensing complexity; revisit post-V1 if community-1 accuracy proves insufficient.
- **Diarization -- Sortformer:** nvidia/sortformer-v2-1 via Argmax Pro SDK. "Generational accuracy leap" per Argmax. Pro-only.
- **STT -- Parakeet V3:** Via Argmax Pro SDK. 9x faster than Whisper, competitive accuracy. Swap requires only a config change in `ArgMaxProcessor`.

### Isolation Architecture
- **XPC service** (`BiscottiTranscriber.xpc`) bundled in `Contents/XPCServices/` -- **pending validation in E3** (see warning in section 7).
- `NSXPCConnection` with `@objc` protocol for typed IPC.
- `interruptionHandler` for crash recovery.
- The main app imports only `ArgMaxKit` (our wrapper library), never WhisperKit/SpeakerKit directly.
- **Fallback if XPC proves unworkable:** background Swift actor in-process (loses crash isolation, retains thread safety).

### Refined API Design

**Public API (ArgMaxKit library, used by main app):**

```swift
/// Configuration for the processor
public struct ProcessorConfig: Sendable, Codable {
    public let sttModel: String          // e.g. "large-v3_turbo" or "large-v3_turbo_1307MB"
    public let sttModelRepo: String      // e.g. "argmaxinc/whisperkit-coreml"
    public let enableWordTimestamps: Bool // default true
    public let diarizationStrategy: DiarizationStrategy // .subsegment (default) or .segment

    public static let `default` = ProcessorConfig(
        sttModel: "large-v3_turbo",
        sttModelRepo: "argmaxinc/whisperkit-coreml",
        enableWordTimestamps: true,
        diarizationStrategy: .subsegment
    )
}

public enum DiarizationStrategy: String, Sendable, Codable {
    case subsegment  // split at word gaps, assign speakers
    case segment     // one speaker per transcription segment
}

/// The main entry point. Manages XPC connection to the ML worker.
public actor ArgMaxProcessor {
    public init(config: ProcessorConfig = .default) throws

    /// Download models if not already cached. Call on first launch.
    /// Reports progress via the callback.
    public func ensureModelsDownloaded(
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws

    /// Process an audio file and return a rich transcript.
    public func processAudio(
        _ file: URL,
        customVocabulary: [String] = []
    ) async throws -> TranscriptResult

    /// Explicitly unload models from memory (XPC service stays alive but idle).
    public func unloadModels() async throws

    /// Check if the XPC service is responsive.
    public func isAvailable() async -> Bool
}
```

**TranscriptResult (rich, Codable, stored in Meeting data model):**

```swift
public struct TranscriptResult: Sendable, Codable, Identifiable {
    public let id: UUID
    public let createdAt: Date
    public let modelVersion: String              // e.g. "large-v3_turbo"
    public let language: String                   // detected language code
    public let speakerCount: Int
    public let segments: [TranscriptSegment]
    public let embeddingSets: [SpeakerEmbeddingSet]  // raw (256-dim) centroid embeddings per speaker
    public let speakerSpeechDurations: [Int: TimeInterval]  // sum of each speaker's diarized time ranges
    public let processingDuration: TimeInterval   // how long transcription took
}

public struct TranscriptSegment: Sendable, Codable, Identifiable {
    public let id: UUID
    public let speakerID: Int?                   // nil if .noMatch
    public let speakerLabel: String              // "Speaker 0", "Unknown", etc.
    public let startTime: TimeInterval           // seconds from audio start
    public let endTime: TimeInterval
    public let text: String
    public let confidence: Float                 // avgLogprob from Whisper
    public let noSpeechProbability: Float
    public let words: [TranscriptWord]?          // word-level detail if enabled
}

public struct TranscriptWord: Sendable, Codable {
    public let word: String
    public let startTime: TimeInterval
    public let endTime: TimeInterval
    public let probability: Float
    public let speakerID: Int?                   // from SpeakerWordTiming
}
```

This captures everything the SDK provides in a clean Codable shape suitable for SwiftData storage. The `embeddingSets` field contains raw (256-dim) centroid embeddings per speaker, each tagged with an embedding space key (see section 6). `speakerSpeechDurations` records how long each speaker talked, used as a quality weight for voiceprint matching. The `modelVersion` field supports the re-transcription use case (re-process with a newer model and compare).

---

## Risks & Gotchas

1. **CoreML first-compilation delay.** The first time a model loads on a device, CoreML compiles it on-device (15-90 seconds for large-v3-turbo). This happens once and is cached, but users will see a significant wait on first use. Mitigate with a clear "Preparing speech models..." UI and background pre-compilation during onboarding.

2. **Memory pressure on 8 GB Macs.** The full-precision `large-v3_turbo` has 809M parameters and ~3.1 GB on disk; inference peak memory is estimated at ~2-3 GB (to be measured in E3). On an 8 GB Mac with a browser and Zoom open, this will likely cause memory pressure. The XPC service may be killed by the system. Mitigate: (a) default to the quantized `_1307MB` variant on 8 GB Macs; (b) run STT and diarization sequentially, not simultaneously; (c) unload models immediately after processing. All peak-memory figures in this doc are estimates -- **E3 must measure actual usage on 8 GB and 16 GB hardware.**

3. **XPC + CoreML: standard isolation, a few integration details to confirm during implementation.** XPC services and subprocess isolation are a mature, well-understood macOS mechanism — crash isolation (helper dies, host survives) and memory isolation (separate address space and accounting) are precisely what XPC is designed for, and running CoreML inside a helper/extension process is common practice. This is *not* a feasibility unknown and does not warrant a standalone proof-of-concept. The residual items are narrow integration details to verify while building the production processor, not architecture risks: (a) **ANE access from the helper** — CoreML chooses CPU/GPU/ANE and ANE is system-mediated; confirm the helper gets ANE (worst case it falls back to GPU = slower, not broken); (b) **model cache path under sandbox** — the ~3 GB model needs a container-accessible cache directory (standard sandbox-container handling); (c) **memory under pressure on 8 GB** — see Gotcha #2; the real question is whether the OS jetsam-kills the helper mid-transcription, which is a *measurement* (handle restart-on-kill gracefully regardless). Fallback if any prove troublesome: in-process background actor.

4. **XPC protocol limitations.** `NSXPCConnection` requires `@objc` protocols with Foundation types. Our `TranscriptResult` must be serialized to `Data` (JSON) for transport. This adds some overhead but is negligible for transcript-sized payloads. Swift Distributed Actors are an alternative but are less battle-tested for XPC.

5. **No custom vocabulary on free SDK.** The `promptTokens` workaround helps but is limited to ~224 tokens and is a soft bias. If custom vocabulary accuracy is critical for Biscotti's value proposition, the Pro SDK may be necessary. Cost/licensing for Pro should be evaluated.

6. **Word timestamps are approximate.** The free SDK's word timestamps come from Whisper's built-in mechanism, not forced alignment. They are adequate for diarization matching and UI highlighting, but not sample-accurate. The Pro SDK offers forced alignment.

7. **Speaker labels are per-file.** "Speaker 0" in meeting A is not the same as "Speaker 0" in meeting B. Cross-file matching via centroid embeddings is custom application logic. **Now implemented** using the `VoiceprintMatching` module: raw (256-dim) centroids are stored per transcript, compared via cosine distance with configurable thresholds. The `voiceprint-cli backfill` tool populates voiceprints from existing meetings; `voiceprint-cli metrics` measures accuracy. Embedding space versioning is enforced (voiceprints from different model versions cannot be compared).

8. **No offline model bundling (easily).** Models are downloaded from HuggingFace on first use. If the user is offline during first launch, transcription will not work. We should detect this and prompt the user to connect. Bundling the SpeakerKit model (~33 MB) in the app is feasible; the STT model (1.3-3.1 GB) is too large to bundle.

9. **Mixed licensing.** The `argmax-oss-swift` package itself is MIT-licensed, but it vendors HuggingFace Hub Swift and Tokenizers sources under their original Apache-2.0 license inside ArgmaxCore. The free SpeakerKit community model is CC-BY-4.0 (attribution required). Pyannote Precision-2 (if pursued) has commercial licensing via Argmax Marketplace or pyannoteAI. Parakeet Pro models use `argmax-fmod-license`.

10. **SDK is rapidly evolving.** v1.0.0 shipped May 2026 with significant API changes (WhisperKit renamed, TranscriptionResult became a class, deprecated overloads). Pin to a specific version and expect to manage SDK updates carefully.

11. **Full-precision turbo download size.** The full `large-v3_turbo` is ~3.1 GB -- a non-trivial first-run download. The quantized `_1307MB` variant cuts this to ~1.3 GB with only a minor accuracy trade (2.6% vs 2.41% WER). Consider defaulting to the quantized variant and offering the full-precision model as an opt-in "high quality" mode in settings.

12. **Precision-2 upgrade requires commercial license.** If V1 diarization accuracy proves insufficient, upgrading to pyannote Precision-2 via Argmax Marketplace is the privacy-compatible path but requires paid licensing (pricing not public). The cloud API path sends audio off-device and is incompatible with Biscotti's privacy goals.

13. **Segment-level confidence is unpopulated (found in Phase 11 V3).** In the free SDK v1.0.0, every transcript segment's `confidence` (and `noSpeechProbability`) came back as `0`, while per-**word** `probability` values were meaningful (ranging ~40%–100%). Any confidence-based UI or filtering must aggregate word-level probabilities; do not rely on segment `confidence`.

14. **Whisper emits trailing hallucinated segments past the audio length (found in Phase 11 V3).** On a 25.1s clip, the final emitted segment was a low-confidence "Thank you" timestamped at **52.5s** — well beyond the audio. This is a well-known Whisper end-of-audio hallucination. The production pipeline must **drop or clamp segments whose start/end exceed the actual audio duration**, and consider filtering very-low-confidence trailing single-word segments, before persisting or displaying transcripts.

15. **CLI/tooling: keep machine-readable output on stdout, diagnostics on stderr (found & fixed in Phase 11 V3).** The ArgMaxKit CLI originally printed its banner and progress lines to stdout ahead of the `--json` payload, making redirected output unparseable. Fixed by routing all diagnostics/errors to stderr. A reminder for any production tooling or export path: machine-readable output must not be interleaved with human-readable status text.

16. **Custom-vocab `promptTokens` blanking bug — FIXED in argmax-oss-swift v1.1.0 (found 2026-06, Project A.5; fixed 2026-07, [PR #514](https://github.com/argmaxinc/argmax-oss-swift/pull/514)).** In v1.0.0, setting `DecodingOptions.promptTokens` for vocabulary biasing could make WhisperKit return **zero segments with no error** — a total, silent failure. Triggers: uppercase terms, certain term orderings/combinations even when lowercase. Root cause: the decode loop's early-exit checks (EOT during prefill, first-token confidence) honored throwaway tokens from the forced prompt, causing immediate segment termination. **Fixed in v1.1.0** — the EOT check now ignores prefill steps, and the first-token confidence check is anchored at the first real decoded token. The `customVocabWordMatch` AI test is re-enabled and **passes on hardware** (`make test-ai`, 2026-08-23, Apple M4). On-hardware verification (v1.1.0) confirmed: (a) mixed-case vocab works reliably — the lowercasing workaround has been removed from `VocabularyFormatter`; (b) lowercasing was in fact *degrading* accuracy: it caused a residual first-token interaction where lowercase "nasa" as the first prompt term was systematically dropped, and it forced all transcript output to lowercase (Whisper mirrors prompt casing); (c) with natural casing, recognition probabilities improved substantially (0.98-1.0 vs 0.38-0.90 lowercased); (d) **misspelled prompt terms propagate into the transcript** — our test fixture had a "gnocci" typo (correct: "gnocchi"), and with lowercase prompting the model reproduced the misspelling verbatim; with properly-cased "Gnocchi" the model produced the correct spelling. This was observed in `transcribe-cli` runs on a 63-second reference clip (sample size: 5 runs per configuration). Implication for the deferred `Vocabulary` module: user-entered terms are treated fairly literally, so typos in the custom vocabulary carry a real cost. The empty-output re-run guard (mitigation b) remains deferred — less critical now that the root cause is fixed, but still a good defense-in-depth measure.

---

## Open Questions for the Team

### For the ArgMax Team

We have been building Biscotti, a macOS meeting recorder that uses the free `argmax-oss-swift` SDK for post-meeting transcription with WhisperKit + SpeakerKit. Before we finalize the implementation, we would appreciate confirmation on a few points:

**Confirm this approach sounds good:**
> We plan to use `openai_whisper-large-v3_turbo` for STT and Pyannote v4 (community-1) via SpeakerKit for diarization, processing audio files after meetings end (not real-time). We want to run both in an XPC service for crash isolation (has anyone tested WhisperKit/CoreML inside an XPC service?). We capture mic + system audio as separate streams, merge to mono for SDK input, and use the mic stream to heuristically identify "me." We would like to store speaker centroid embeddings and use cosine distance to match speakers across meetings, but we found that `speakerCentroidEmbeddings` is not exposed as public API in v1.0.0 (see section 6 erratum) -- is there a way to access these, or is this planned? Custom vocabulary is passed via `promptTokens`. Does this approach sound reasonable, and are there any pitfalls you would flag?

**Specific questions:**

1. **Sequential vs. parallel model loading:** Is there a recommended order for running WhisperKit then SpeakerKit on the same audio? Any benefit to loading both simultaneously versus sequentially? Does unloading WhisperKit before loading SpeakerKit cause any issues with the audio processor?

2. **Centroid embedding access and stability:** We could not find `speakerCentroidEmbeddings` as public API on `DiarizationResult` in v1.0.0 (see section 6 erratum). Is there a supported way to access per-speaker centroid embeddings for cross-file matching? If so: how stable are they across different audio conditions (different microphones, noise levels, recording quality)? Is cosine distance the right metric, and what threshold would you suggest for "same speaker" matching?

3. **promptTokens for vocabulary:** Are there best practices for formatting the `promptTokens` to maximize recognition of specific terms (company names, people's names)? Any gotchas with the token limit? **Critically:** we see `promptTokens` *silently blank the entire transcript* (zero segments, no error) for certain inputs — uppercase terms, and certain term orders/combinations even when lowercase (see Gotcha #16 for reproducers). Is there a required normalization (lowercase? a token-validation/"lookup" step?), a documented constraint, or a more robust vocab-biasing path on the free SDK? At minimum, should this surface an error rather than empty output?

4. **XPC compatibility (critical):** Has WhisperKit / SpeakerKit been tested inside an XPC service? Any known issues with CoreML inference (especially ANE scheduling, model cache paths) from a helper process? We plan to run non-sandboxed for now but want to confirm this is a viable isolation strategy before building on it.

5. **Model update strategy:** When a new/better Whisper model appears in `argmaxinc/whisperkit-coreml`, what is the recommended update path? Can we safely download a new model variant alongside the old one, or should we delete old models first?

6. **8 GB Mac guidance:** What is your recommended model for an 8 GB M1 MacBook Air? Is the full-precision `large-v3_turbo` (~3.1 GB) realistic, or should we default to `large-v3_turbo_1307MB` (quantized) on those machines?

7. **Pro SDK migration path:** If we later move to Pro for Parakeet + Sortformer + custom vocabulary, how much of our WhisperKit/SpeakerKit integration code can we reuse? Is the Pro API a superset of the free API?

8. **pyannote Precision-2 (future interest):** We are shipping V1 with the free community-1 model but may want to upgrade to Precision-2 via Argmax Marketplace post-launch. For planning purposes: what is the pricing/licensing model for the on-device Marketplace version? Does the "no code changes required" claim mean we literally just change a config line, or are there additional setup steps?

### For the Biscotti Team

1. **Diarization accuracy bar:** V1 ships with Pyannote v4 community-1. If real-world testing reveals insufficient speaker separation (e.g., frequent misattribution in 3+ speaker meetings), Precision-2 via Argmax Marketplace is the upgrade path -- but requires commercial licensing. Monitor diarization quality in V1 to decide if/when to pursue this.

2. **Pro SDK budget (custom vocabulary + Parakeet):** Custom vocabulary is Pro-only. If vocab accuracy is critical for user value (e.g., correctly spelling "Acme Corp" in every transcript), we should evaluate Pro licensing cost vs. the `promptTokens` workaround.

3. **Full-precision turbo vs quantized as default:** The team chose `large-v3_turbo` (full, ~3.1 GB). On 8 GB Macs this is a tight fit. Should we: (a) always use full-precision and accept that 8 GB Macs may struggle, (b) auto-detect available RAM and select quantized `_1307MB` on 8 GB machines, or (c) default to quantized everywhere and offer full-precision as an opt-in? E3 memory measurements will inform this.

4. **Cross-file speaker matching UX:** The embedding-based matching is feasible but imperfect. How do we handle mismatches? Suggest a "Speaker Management" UI where users can review and correct assignments, or keep it fully automatic with LLM-based name-matching as the primary approach (P2)?

5. **First-launch model download:** Should we download models during onboarding (explicit step with progress bar), or lazily on first transcription attempt? Onboarding is better UX but delays first use. The 3.1 GB download for full-precision turbo makes this more important than it was for the 626 MB model.
