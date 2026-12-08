# FluidAudio v0.17.7 → v0.18.6: Batch ASR API and Output Shape

Method: both tags were cloned read-only (`v0.17.7` = `503b4bd`, 2026-10-07; `v0.18.6` = `c95fd7a`, 2026-12-08) and diffed. Signatures below are copied from source. File paths are relative to `Sources/FluidAudio/`. This builds on the October deep dive in `specs/research/stt-engine-swap/fluidaudio/batch-api-and-output.md`, which stays correct except where noted.

There are 171 commits between the two tags ([compare](https://github.com/FluidInference/FluidAudio/compare/v0.17.7...v0.18.6)).

---

## 1. Is there a common API across model families? No.

Every model family still has its own manager type and its own result type. I found no shared batch protocol in v0.18.6. The only public ASR protocols are streaming ones (`StreamingAsrManager`, `StreamingAsrTokenTimestampProvider`, `StreamingAsrRawTokenProvider`, `StreamingAsrEouProvider` in `ASR/Parakeet/Streaming/StreamingAsrManager.swift`) and `ParakeetLanguageModelConfig`.

| Family | Entry type | Batch call | Result type | Word/token timings |
|---|---|---|---|---|
| Parakeet TDT (v2, v3, ultra, redux, phonon2, **phonon25, bark3, bark3Clean** new) | `actor AsrManager` | `transcribe(_:decoderState:language:)` ([Float] / URL / buffer) | `ASRResult` | `tokenTimings: [TokenTiming]?` |
| Parakeet Unified EN, **Nemotron Unified 0.6B** (new, same manager) | `actor UnifiedAsrManager` | `transcribe(_:)` → `String`; `transcribeWithTimings(_:)`; **`transcribeDetailed(_:)` → `ASRResult` (new)** | `String` / `TranscriptionWithTimings` / `ASRResult` | `[TokenTiming]` (emission-only) |
| Cohere Transcribe 03-2026 / **2.0 / 2.0 Nano** (new) | `actor CoherePipeline` | `transcribe(audio:models:…)`, `transcribeLong(audio:models:…)` | `CoherePipeline.TranscriptionResult` | **none** (text + `tokenIds` only; see #1237) |
| Canary, SenseVoice, Paraformer, **Nemotron 3.5 Transcribe Lite**, **LFM3-Audio** (new) | separate actors | `transcribe(audio:)` etc. | `String` or family-specific structs | varies; out of scope |

What this means for Biscotti (inference): a FluidAudio engine that wants to offer both a Parakeet model and a Cohere model needs two code paths inside the XPC service, with separate loaders, result mapping and download code. Nothing in the library abstracts them.

---

## 2. Parakeet TDT batch path (`AsrManager`): additive only, source-compatible

I extracted every `public` declaration under `ASR/Parakeet/SlidingWindow`, `ASR/Parakeet/AsrTypes.swift`, `ASR/Parakeet/Unified`, `ASR/Cohere`, `Shared`, `ModelNames.swift` and `ModelRegistry.swift` at both tags and diffed them. Only five lines disappear, and each is replaced by a version that adds a defaulted parameter:
- `ASRResult.withRescoring(text:detected:applied:)` gains `replacements:` (defaults to `nil`)
- `AudioConverter.init(targetFormat:debug:)` and `init(sampleRate:debug:)` gain `resamplerQuality:` (defaults to `.balanced`)
- `VocabularyRescorer.RescoringResult` becomes `Codable`
- `ANEMemoryError` becomes `LocalizedError`

**Code written against the v0.17.7 batch API should compile unchanged on v0.18.6.** I did not compile it; this comes from the declaration diff. The four `transcribe` overloads are unchanged, except that the `[Float]` overload gains a defaulted `reuse:` parameter:

```swift
// ASR/Parakeet/SlidingWindow/TDT/AsrManager.swift @ v0.18.6
public func transcribe(_ audioSamples: [Float], decoderState: inout TdtDecoderState,
                       language: Language? = nil, reuse: BatchWindowReuseContext? = nil) async throws -> ASRResult
public func transcribe(_ url: URL, decoderState: inout TdtDecoderState, language: Language? = nil) async throws -> ASRResult
public func transcribeDiskBacked(_ url: URL, decoderState: inout TdtDecoderState, language: Language? = nil) async throws -> ASRResult
public func transcribe(_ audioBuffer: AVAudioPCMBuffer, decoderState: inout TdtDecoderState, language: Language? = nil) async throws -> ASRResult
```

New public surface on `AsrManager` and `ASRConfig`:
- **`setWindowHandler(_:)` and `WindowProgress { index, windowCount, startSeconds, endSeconds, text }`.** These report each finished long-form window *before* the seam merge, and "Windows can finish out of order". This gives per-window partial text. It is not needed for Biscotti's batch job, but it could drive a richer progress UI.
- **`BatchWindowReuseContext`** (#1178, v0.18.5): "Windows byte-identical to ones decoded earlier through the same context are not decoded again". This is meant for preview-then-final passes over a growing recording. Not relevant to Biscotti's one-shot job.
- **`ASRConfig.seamTimingRealignment` (default `true`, #975, v0.18.0).** This affects timings, so it matters for SpeakerKit alignment. From [LongTranscription.md "Seam Timing"](https://github.com/FluidInference/FluidAudio/blob/v0.18.6/Documentation/ASR/LongTranscription.md): in the last ≈0.9 s of a 14.88 s window, start bias is "≈ −190 ms", end bias is "≈ −300 ms", and "≈ 55 %" of words are off by more than 160 ms. Before the fix, "the matched-token merge kept the left window's copy, timing included … A word at the end of one window followed by a word from the next then shows a gap that is not in the audio". The merge now takes a seam token's timing from the window that heard it away from its own edge. **Relevance (inference):** a fake gap of 0.15 s or more at every 15 s seam would trigger SpeakerKit's 0.15 s `.subsegment` split. v0.18.x removes a source of spurious segment breaks that v0.17.7 had.
- **`ASRConfig.seamGapRepairMinGapSeconds` default lowered from 1.5 s to 0.5 s** (#1061). Seam-gap repair now probes "every inter-word gap". This is a quality change for long-form decoding. The Parakeet subtopic owns its accuracy effect.
- **`ASRConfig.resamplerQuality` (default `.balanced`, #1134, v0.18.4).** "`transcribe(url)` and `transcribe(samples)` now resample the same way". Before this, the two input paths could give different transcripts for the same file.
- **`AudioConverter` handles files over 4 GiB and converts while reading** (#1021, v0.18.2). Before this, long files hit a buffer cap. This only matters for the URL path on very long or high-rate inputs.

Model versions added to `AsrModelVersion`: `.phonon25`, `.bark3` and `.bark3Clean`. All are v3-family, with the same contract and output. Bark 3.0 is "English, verbatim"; Bark 3.0 Clean "drops fillers, false starts and repeated words". Per its doc comment, Bark "emits `<unk>` for quotation marks; transcripts drop it". The Parakeet subtopic evaluates them. New multifunction **encoder ladder** (`AsrModels.encoderLadder`, `EncoderLadderFunction`): shorter encoder functions for windows under 15 s. Per the code, it loads only on macOS 15+, and only for encoders that ship `enc_<N>ms` functions (introduced with Phonon-2, #1019).

The default `version:` on `AsrModels.download/load` is **still `.v3`**.

### Docs still lag the source

[Documentation/ASR/GettingStarted.md @ v0.18.6](https://github.com/FluidInference/FluidAudio/blob/v0.18.6/Documentation/ASR/GettingStarted.md) lines 42, 48 and 70 still show `asrManager.configure(models:)` and `transcribe(samples, source: .system)`. [README.md](https://github.com/FluidInference/FluidAudio/blob/v0.18.6/README.md) line 373 still shows `transcribe(samples)`. None of these compile against `AsrManager`, as in October. The doc examples in [CustomVocabulary.md "Usage Example"](https://github.com/FluidInference/FluidAudio/blob/v0.18.6/Documentation/ASR/CustomVocabulary.md) *do* use the real `decoderState:` signature. Another doc/code mismatch: CustomVocabulary.md says terms "should be at least 4 characters (configurable via `minTermLength`)", but `CustomVocabularyContext.init` defaults `minTermLength: Int = 3`.

---

## 3. Output shape: unchanged for TDT

`ASRResult` and `TokenTiming` (`ASR/Parakeet/AsrTypes.swift`) have the same fields as in v0.17.7, plus one new field:

```swift
/// The rescoring decision behind each applied replacement, aligned 1:1 with `ctcAppliedTerms`. …
/// Each decision's `tokenRange` indexes this result's `tokenTimings`, and its `wordRange` the words
/// `buildWordTimings(from:)` groups from them. `nil` when boosting is not configured.
public let ctcReplacements: [VocabularyRescorer.RescoringResult]?
```

- **Still no word-level struct with confidence.** `public struct WordTiming { word, startTime, endTime }` and `buildWordTimings(from:)` are unchanged. The rescorer has an internal `VocabularyRescorer.WordTiming` with `minConfidence`, but that field is `var minConfidence: Float?` with **internal** access, so hosts cannot read it. The October conclusion stands: Biscotti does its own token→word grouping and confidence.
- **Still no detected language** on `ASRResult`. The `language:` parameter is still a script-filter hint ("Silently ignored for v2 / tdtCtc110m / tdtJa"). #1092 (v0.18.x) documents that "a v3 language hint is script-scoped".
- **Still no segments and no no-speech probability.**
- `TokenTiming` is unchanged: 80 ms grid, linear softmax confidence, `▁` turned into a leading space. One small change: `<unk>` emissions are now dropped from both text and timings, along with their parallel timestamp, confidence and duration entries (`AsrManager+TokenProcessing.swift` `droppingUnknownTokens`: "Fine-tunes such as Underdog Bark emit it where the training text had a character the vocabulary lacks (quotation marks)"). Text and timings stay aligned.

**Unified:** the new `transcribeDetailed(_:) -> ASRResult` gives Unified the same result type as TDT (text, confidence, duration, processingTime, tokenTimings, and the `ctc*` vocabulary fields). The October finding "no `ASRResult`/confidence" for Unified is now **outdated**. The timings are still emission-only, and there is still no progress stream and no URL or disk-backed input.

**Cohere:** `TranscriptionResult { text, tokenIds, encoderSeconds, decoderSeconds, totalSeconds, cappedWindows }`. There are **no timings and no detected-language output**, even when `language: nil` asks 2.0 to detect. The language decision is internal to the prompt (`<|unklang|>`) and is not returned. Input is `[Float]` only, and there is no progress callback.

---

## 4. Progress, cancellation, errors

| | TDT `AsrManager` | Unified | Cohere |
|---|---|---|---|
| Progress | `transcriptionProgressStream` (unchanged; "Only one session is supported at a time"), plus new `setWindowHandler` | none | none |
| Cooperative cancellation | yes. `Task.checkCancellation()` in `ChunkProcessor` (5 sites, up from 2), `AsrManager+Pipeline`, `TdtDecoderV3`, `DualDecodeArbitration`. Already present in v0.17.7 | none found in `ASR/Parakeet/Unified` | **new in v0.18.6** (#1239): checked between decode steps and before each concurrent window |
| Errors | `ASRError` / `AsrModelsError` unchanged | same | `CohereAsrError` (separate enum) |

The October research did not cover cancellation. On v0.17.7, TDT batch was already cancellable through Swift task cancellation, and it still is. Biscotti's XPC `cancel` can map to `Task.cancel()` on the task running `transcribe` (inference from the call sites; not exercised).

---

## Sources

- FluidAudio source at [v0.17.7](https://github.com/FluidInference/FluidAudio/tree/v0.17.7) and [v0.18.6](https://github.com/FluidInference/FluidAudio/tree/v0.18.6), cloned 2026-12-08. Files: `ASR/Parakeet/AsrTypes.swift`, `ASR/Parakeet/SlidingWindow/TDT/{AsrManager,AsrModels,ChunkProcessor}.swift`, `ASR/Parakeet/Unified/{UnifiedAsrManager,UnifiedConfig}.swift`, `ASR/Cohere/CoherePipeline.swift`, `ASR/Parakeet/Streaming/StreamingAsrManager.swift`.
- [Documentation/ASR/LongTranscription.md @ v0.18.6](https://github.com/FluidInference/FluidAudio/blob/v0.18.6/Documentation/ASR/LongTranscription.md): "Seam Timing" section (measured bias table).
- [FluidAudio releases v0.18.0–v0.18.6](https://github.com/FluidInference/FluidAudio/releases), fetched 2026-12-08: release-note summaries cited per item.
- `git log v0.17.7..v0.18.6` (commit subjects with PR numbers), from the clone.
