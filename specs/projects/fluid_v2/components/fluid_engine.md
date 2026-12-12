---
status: complete
---

# Component: Fluid Engine (`Packages/Transcription`)

The Fluid branch of `InProcessTranscriptionEngine`: model catalog, files on disk, the FluidAudio adapters, and the pure conversion from FluidAudio tokens to the WhisperKit `[TranscriptionResult]` that the shared assembly path consumes. See `../architecture.md` for package setup (§2), shared types (§3) and the engine flow (§5).

## 1. Files

All new files go in `Sources/Transcription/Fluid/`. Pure types are `public` for STTLab, as the Apple bridge types are. Types that touch FluidAudio are `@_spi(STTLab) public` (§12) or internal.

| File | Type | Pure? | Stage |
|---|---|---|---|
| `FluidModel.swift` | `FluidModel`, `FluidModelFamily`, `FluidModelCatalog` | yes | 1 |
| `FluidModelStore.swift` | `FluidModelStore` (paths, presence, download, delete) | no | 1 |
| `FluidSTT.swift` | `FluidSTT` (entry point), `FluidFamilyAdapter` protocol | no | 1 |
| `ParakeetTDTAdapter.swift` | `ParakeetTDTAdapter` | no | 1 |
| `FluidToken.swift` | `FluidToken`, `FluidWord`, `FluidTranscript` | yes | 1 |
| `FluidWordBuilder.swift` | tokens → words | yes | 1 |
| `FluidSegmenter.swift` | words → segments (`Parameters`) | yes | 1 |
| `FluidResultBridge.swift` | segments → `[TranscriptionResult]` | yes | 1 |
| `FluidLanguageLabeler.swift` | text → language code | yes (recogniser injected) | 1 |
| `CohereAdapter.swift`, `CohereChunker.swift`, `CohereLoopGuard.swift` | Cohere family | adapter no, others yes | 3 |
| `FluidVocabularyBooster.swift` | boosting splice | splice yes | 5 |

## 2. Model Catalog

```swift
public enum FluidModelFamily: String, Sendable { case parakeetTDT, cohere }

public struct FluidModel: Sendable, Equatable, Identifiable {
    public let id: String                 // == method id, e.g. "parakeet-ultra-v2"
    public let family: FluidModelFamily
    public let repo: String               // "FluidInference/parakeet-ultra-coreml"
    public let folderName: String         // FluidAudio's folder: "parakeet-ultra"
    public let revision: String           // pinned HF commit SHA (recorded in stage 1)
    public let estimatedDownloadBytes: Int64
    public let languages: [String]        // ISO 639-1 codes, from the model card
    // Parakeet TDT only
    let asrVersion: AsrModelVersion?          // .ultra / .v3   (internal, FluidAudio type)
    let encoderPrecision: ParakeetEncoderPrecision?  // .int8 / .int8V2
    let melChunkContext: Bool?                // nil = FluidAudio default
}

public enum FluidModelCatalog {
    public static let all: [FluidModel]       // parakeetUltraV2, cohereNanoV1 (after Phase 6; v1 and v3 deleted)
    public static func model(forMethodID id: String) -> FluidModel?
    // fluidCurrent removed (Option B: two engines). Use model(forMethodID:) with the per-engine method.
    public static var parakeetUltra: FluidModel { model(forMethodID: TranscriptionMethod.parakeetUltraV2.id)! }
    public static var cohereNano: FluidModel { model(forMethodID: TranscriptionMethod.cohereNanoV1.id)! }
    static let revisionOverrides: [String: String]   // repo → revision, from `all`
}
```

| id | repo | folder | version | precision | est. bytes | languages | status |
|---|---|---|---|---|---|---|---|
| `parakeet-ultra-v2` | `FluidInference/parakeet-ultra-coreml` | `parakeet-ultra` | `.ultra` | `.int8` | 750 MB | 25 (bg, hr, cs, da, nl, en, et, fi, fr, de, el, hu, it, lv, lt, mt, pl, pt, ro, sk, sl, es, sv, ru, uk) | **locked** (melChunkContext on) |
| `parakeet-ultra-v1` | same | same | `.ultra` | `.int8` | 750 MB | same 25 | deleted in Phase 6 (testing only) |
| `parakeet-v3-v1` | `FluidInference/parakeet-tdt-0.6b-v3-coreml` | `parakeet-tdt-0.6b-v3` | `.v3` | `.int8V2` | 750 MB | same 25 | deleted in Phase 6 (not locked) |
| `cohere-nano-v1` (stage 3) | per FluidAudio release | per release | — | — | 600 MB | 14 (en, fr, de, es, it, pt, nl, pl, el, ar, ja, zh, vi, ko) | **locked** |

- Language lists are checked against each model card in stage 1 (Parakeet) and stage 3 (Cohere). They feed the language labeller (§8) and, after the lock, the UI help tag.
- `estimatedDownloadBytes` is the disk-check estimate (download plus headroom). The UI size string is set at the lock from the measured download.
- A `MethodResolutionTests`-style test asserts every catalog id resolves to `.cohere` or `.parakeet` (per family), ids are unique, and both locked models are in the catalog.

## 3. `FluidModelStore`

```swift
@_spi(STTLab) public enum FluidModelStore {
    public static func directory(for model: FluidModel) -> URL
        // ModelStorage.modelsDirectory/FluidInference/<folderName>
    public static func isPresent(_ model: FluidModel) -> Bool
    public static func ensureDownloaded(_ model: FluidModel,
                                        status: @escaping @Sendable (String) -> Void) async throws -> Bool  // true if it downloaded
    public static func delete(_ model: FluidModel) throws
}
```
- **Presence:** FluidAudio's own check (`AsrModels.modelsExist(at:version:encoderPrecision:)` for Parakeet), so a partial download reads as missing. `directoryContainsMLModel` isn't enough, because it passes on a single file.
- **Download:** set `ModelRegistry.revisionOverrides` (once, guarded by a static `let` initializer), then `AsrModels.download(to: directory(for:), version:, encoderPrecision:, progressHandler:)`. FluidAudio replaces the last path component with `folderName`; passing the final folder already makes that a no-op. Status: `status("Downloading speech-to-text model")`, the same string Whisper sends. FluidAudio's byte-weighted `DownloadProgress.fractionCompleted` is mapped (not forwarded raw): `ParakeetProgressMapper` re-bases Parakeet's 4 (or 3, fused) sequential per-call signals into one weighted 0→1 curve (network phase ≈85 % of the bar), and `rescaleCohereProgress` rescales Cohere's single-call fraction from its 0→0.5 cap to 0→1, before `DownloadProgressThrottle` (>= 1 % delta, monotonic, clamped [0, 1]) dedupes for XPC. The mapped fraction is forwarded through the XPC reverse channel (`reportDownloadProgress`) to the UI. *(Updated 2026-12-10, originally indeterminate/A1.)*
- **Revision check:** after a download, write `<dir>/.biscotti-revision` with the pinned SHA. `isPresent` also requires that file to match the catalog revision, so a revision bump triggers a re-download.
- **Delete:** `ModelStorage.removeDirectory(directory(for:))`. Stage 5 also deletes the CTC boosting model.
- FluidAudio's default cache (`~/Library/Application Support/FluidAudio/`) is never used by production code.

## 4. `FluidSTT` and the Family Adapters

```swift
@_spi(STTLab) public struct FluidTranscript: Sendable, Codable {
    public var tokens: [FluidToken]        // raw, for STTLab
    public var words: [FluidWord]          // after FluidWordBuilder
    public var language: String            // "en" or "unknown"
    public var languageConfidence: Double?
    public var loadSeconds: Double, decodeSeconds: Double
}

protocol FluidFamilyAdapter: Actor {
    func load(_ model: FluidModel) async throws
    func transcribe(_ samples: [Float]) async throws -> [FluidToken]
    func unload() async
}

@_spi(STTLab) public enum FluidSTT {
    public static func transcribe(samples: [Float], model: FluidModel,
                                  status: @escaping @Sendable (String) -> Void) async throws -> FluidTranscript
    static func warmUp(_ model: FluidModel) async throws
}
```
`FluidSTT.transcribe`:
1. `FluidModelStore.ensureDownloaded(model, status:)`.
2. Pick the adapter by `model.family`, then `load` (timed). Load errors become `.modelLoadFailed`.
3. `transcribe(samples)` (timed). Empty tokens on audio whose RMS is above the silence floor become `.transcriptionFailed("no speech decoded")`. Silent audio is a valid empty transcript.
4. `unload()` always, including on throw and on cancellation (`defer`-style through `do/catch`, since `defer` can't `await`).
5. `FluidWordBuilder.words(from:)`, then `FluidLanguageLabeler.label(text:model:)`.

The engine then calls `FluidResultBridge.results(from:parameters: .tuned)`. Fluid is always unloaded before diarization, whatever the RAM, because the job process exits afterwards anyway.

```swift
public struct FluidToken: Sendable, Codable, Equatable {
    public var text: String     // raw piece, including "▁" boundary marker
    public var start: Double, end: Double   // absolute seconds
    public var confidence: Float?           // nil when the family has none
}
```

### 4.1 `ParakeetTDTAdapter`
```swift
actor ParakeetTDTAdapter: FluidFamilyAdapter {
    private var manager: AsrManager?
    func load(_ model: FluidModel) async throws {
        let models = try await AsrModels.load(from: FluidModelStore.directory(for: model),
                                              version: model.asrVersion!, encoderPrecision: model.encoderPrecision!)
        let manager = AsrManager(config: ASRConfig(melChunkContext: model.melChunkContext))
        try await manager.loadModels(models)
        self.manager = manager
    }
    func transcribe(_ samples: [Float]) async throws -> [FluidToken] {
        var state = TdtDecoderState.make(decoderLayers: await manager!.decoderLayerCount)
        let result = try await manager!.transcribe(samples, decoderState: &state, language: nil)
        guard let timings = result.tokenTimings else { throw TranscriptionError.transcriptionFailed("no token timings") }
        return timings.map { FluidToken(text: $0.token, start: $0.startTime, end: $0.endTime, confidence: $0.confidence) }
    }
    func unload() async { await manager?.cleanup(); manager = nil }
}
```
- All other `ASRConfig` values stay at FluidAudio 0.18.6 defaults (15 s windows, 4-way parallel chunks, seam repair and timing realignment on). The method id pins them, because the FluidAudio version is pinned.
- `language: nil` means automatic. The script filter isn't used, because we don't know the language up front.
- Cancellation: FluidAudio checks `Task.checkCancellation()` between chunks; the `CancellationError` propagates after `unload()`.
- `transcriptionProgressStream` is not used (no progress UI for jobs today).

## 5. `FluidWordBuilder` (tokens → words)

`public static func words(from tokens: [FluidToken]) -> [FluidWord]`, where `FluidWord { text: String /* no leading space */, start: Double, end: Double, probability: Float }`.

Algorithm (one pass):
1. Skip tokens whose text is empty, `<blank>`, `<pad>` or `<unk>`.
2. A token **starts a new word** if it begins with `▁` or whitespace, or no word is open. Strip one leading `▁`/space.
3. A piece is **speech** if it contains at least one Unicode letter or number; otherwise it's **punctuation**.
4. A new-word token that is pure punctuation (for example `▁,` or `▁-`) is **appended to the previous word's text** and does not open a word (no punctuation-only words reach SpeakerKit). If there's no previous word it's dropped.
5. For the open word, track: `text` (concatenated pieces), `start` = first piece's start, `speechEnd` = end of the last **speech** piece, `confidences` of speech pieces.
6. On flush: `end = speechEnd` (rule from functional spec §4.2; never a punctuation piece's end). `probability` = mean of speech-piece confidences if any are reported, clamped to `[0.01, 1.0]`; `1.0` if none are reported.
7. **Monotonic times:** `start = max(start, previous.start)`, `end = max(end, start)`. Seam realignment can rarely produce a token earlier than its predecessor; this stops negative-duration words.

Unit tests: boundary marker variants; multi-piece words; `don't` / `U.S.` / `3.5` (speech pieces inside); trailing `.`/`?`/`,` not extending `end` (late punctuation 0.32 s and 3.3 s cases); leading pure-punctuation token; missing confidences; non-monotonic input; empty input.

## 6. `FluidSegmenter` (words → segments)

FluidAudio returns one flat word list for the whole meeting. WhisperKit gives up to 30 s segments, and segment boundaries become paragraph breaks after speaker attribution (`addSpeakerInfo(.subsegment)` then splits segments further at speaker changes). So segmenting affects readability, not words or speakers.

```swift
public enum FluidSegmenter {
    public struct Parameters: Sendable, Codable, Equatable {
        public var pauseSplitSeconds: Double      // split at any gap ≥ this
        public var sentenceSplitMinSeconds: Double // split after sentence-final punctuation once the segment is at least this long
        public var maxSegmentSeconds: Double       // hard cap
        public static let tuned = Parameters(pauseSplitSeconds: 3.0, sentenceSplitMinSeconds: 8.0, maxSegmentSeconds: 30.0)  // tuned in Phase 5 (A7); see results/segmenting.md
    }
    public static func segments(_ words: [FluidWord], _ p: Parameters) -> [[FluidWord]]
}
```
Algorithm, word by word:
1. If the gap from the previous word's end to this word's start is ≥ `pauseSplitSeconds`, close the segment before this word.
2. After appending a word, if its text ends in sentence-final punctuation (`. ? ! …` and `。？！`, ignoring trailing quotes and brackets) and the segment spans ≥ `sentenceSplitMinSeconds`, close the segment.
3. If adding a word would make the segment exceed `maxSegmentSeconds`, split the open segment at the **best boundary** in it: the last sentence end, else the largest inter-word gap, else just before this word.
4. No empty segments. One word longer than the cap is its own segment.

Tuning (A7) is complete (Phase 5). The values were kept at 3.0 / 8.0 / 30.0 s after testing six parameter sets on Cohere Nano; see `results/segmenting.md`. Unit tests use explicit `Parameters`, so tuning only changed the doc comment.

## 7. `FluidResultBridge` (segments → WhisperKit types)

```swift
public enum FluidResultBridge {
    public static func results(from transcript: FluidTranscript, parameters: FluidSegmenter.Parameters) -> [TranscriptionResult]
}
```
- One `TranscriptionResult(text:segments:language:timings: TranscriptionTimings())`, as the Apple bridge does.
- Per segment: `TranscriptionSegment(id: i, seek: 0, start:, end:, text: words joined (each with a leading space), tokens: [], temperature: 0, avgLogprob: 0, compressionRatio: 0, noSpeechProb: 0, words: [WordTiming(word: " " + w.text, tokens: [], start: Float(w.start), end: Float(w.end), probability: w.probability)])`. Segment `start` = first word's start; `end` = last word's end.
- **Spaceless scripts (Cohere, stage 3):** if the transcript's language is `zh`, `ja` or `th`, word text gets no leading space and segment text joins with no separator (functional spec §5).
- The result's `language` = the transcript's label. The engine passes the same label into `assembleResult`.

## 8. `FluidLanguageLabeler`

```swift
public enum FluidLanguageLabeler {
    public static let minimumConfidence = 0.6
    public static func label(text: String, allowed: [String],
                             guesser: (String, [String]) -> [(code: String, p: Double)] = nlGuess) -> (code: String, confidence: Double?)
}
```
- `nlGuess` uses `NLLanguageRecognizer` with `languageConstraints` set to the model's languages and `languageHypotheses(withMaximum: 2)` on the first 20,000 characters.
- Result: the top hypothesis code normalized to ISO 639-1 (`zh-Hans`/`zh-Hant` → `zh`) if `p ≥ 0.6`, else `"unknown"`. Empty or whitespace text → `"unknown"`.
- 0.6 is checked on the 16 English meetings in stage 2 (all should label `en`); any miss is reported in the results.

## 9. Warm-up (A6)

In `InProcessTranscriptionEngine.ensureModelsDownloaded`, `.cohere` / `.parakeet` branches:

*Superseded 2026-12-09: `.fluid` branch replaced by per-engine branches (Option B). Each branch downloads and warms up its own model.*

```
// engine == .cohere → FluidModelCatalog.cohereNano; .parakeet → .parakeetUltra
let model = engine == .cohere ? FluidModelCatalog.cohereNano : FluidModelCatalog.parakeetUltra
let downloaded = try await FluidModelStore.ensureDownloaded(model, status:)
if downloaded {
    status("Preparing speech-to-text model")
    try? await FluidSTT.warmUp(model)      // load, then unload; failure is logged, not thrown
}
```
- Only after a fresh download, never on the per-job presence check (so jobs don't pay a second load).
- Warm-up failure is not a download failure: the job will surface a real load error with the normal copy.
- If stage 2 shows the compile isn't cached across processes (`sttlab_fluid.md` §3), the warm-up is removed in stage 4.

## 10. Cohere Adapter (stage 3; design confirmed against the released API)

FluidAudio has no Cohere word timings yet (#1237, PR #1240). This section fixes the behaviour. The adapter's FluidAudio calls are written against the release, and a short addendum to this doc records the API as built.
- **Chunking (`CohereChunker`, pure):** pause-aligned chunks of at most 20 s. Find quiet points from frame RMS over 30 ms frames. A cut goes at the lowest-energy frame within the last 5 s before the 20 s limit; if no frame is below the silence floor, cut at the minimum anyway. Chunks never overlap. Token times are offset by the chunk start.
- **Decode:** verbatim mode, `language: nil`, one chunk at a time (sequential; Cohere's decoder is autoregressive).
- **Loop guard (`CohereLoopGuard`, pure):** after each chunk, find any run of ≥ 8 words repeated ≥ 3 times consecutively. If found, split the chunk at its quietest point and re-decode both halves once. If a half still loops, keep the first occurrence of the run and log it.
- **Capped windows:** if the result reports the token cap was hit (`cappedWindows > 0` or the release's equivalent), re-decode the chunk as two halves and keep the result with more words that doesn't loop. Log the event.
- Words go through the same `FluidWordBuilder` if the release gives token pieces with a `▁` convention. If it gives words, a `FluidWord` mapping applies the same punctuation-end, probability and monotonic rules.
- Unit tests: chunk cut placement on synthetic energy curves; loop detection (exact, near-boundary, 7-word run not flagged); capped-window choice.

### 10.1. Cohere API Addendum (written against `4f2da07`/`f037511`)

Recorded 2026-12-09 from the FluidAudio source at `4f2da07` (upstream main). Now pinned to upstream `FluidInference/FluidAudio` at `21da845be254c736aa7f02e68e0b5e129f8deb6f` (upstream HEAD; includes PR #1247 autorelease pools + PR #1248 strided-copy alignment fix; see `fluidaudio_cohere_alignment_slow_path.md`). Re-pin to a tagged release (one that contains `21da845` or later) when one ships.

**Loading.**
```swift
CoherePipeline.loadModels(
    encoderDir: dir, decoderDir: dir, vocabDir: dir,
    model: .transcribe2Nano,   // 4-layer GQA decoder, 24-layer RoPE encoder
    wordTimestamps: true       // loads cohere_encoder_v3 + alignment head + tokenizer
)
```
Returns `CoherePipeline.LoadedModels` whose `.alignment` is non-nil when the v3 encoder, alignment head, and alignment tokenizer are present. The encoder prefers v3 (x*x squares fix for #1242) over v2 over v1. The decoder defaults to v4 (`cohere_decoder_cache_external_v4`, the x*x re-export); falls back to v3 with a warning if v4 is absent.

**Transcription.** `CohereAdapter` uses `transcribeLong` (not `transcribe`) with:
- `language: nil` — 2.0 Nano detects the language via `<|unklang|>`. Biscotti's `FluidLanguageLabeler` handles language labelling post-decode, constrained to the model's 14 languages.
- `transcriptMode: .verbatim` — keeps fillers and repetitions (the production transcript is verbatim).
- `chunking: .pauseAligned(maxSeconds: 20, searchSeconds: 10)` — non-overlapping chunks at quiet points, keeping each window within the 256-token decode budget. Audio <= 35 s decodes as one window regardless.
- `skipSilentWindows: false`, `maxConcurrency: 1` (defaults).

**Word timestamps.** The 2.0 word aligner (`CohereWordAligner`) runs host-side CTC forced alignment through the alignment head, then refines boundaries to 10 ms via the word boundary head. Results arrive as:
- `result.wordTimings: [WordTiming]?` — word, startTime, endTime per word.
- `result.tokenTimings: [TokenTiming]?` — same data with a leading `▁` on each word's `token` field, `tokenId: -1`, and `confidence` = mean CTC posterior. This is what `CohereAdapter` maps to `[FluidToken]`, so the tokens go through `FluidWordBuilder` like Parakeet.
- `result.alignmentError: String?` — non-nil when alignment partially failed (some words untimed).
- `result.cappedWindows: Int` — count of windows that hit the token budget without EOS.

**Chunking.** `CohereChunker` from the original design is not needed as a separate type: FluidAudio's `transcribeLong` with `.pauseAligned()` handles pause-aligned chunking internally (using `pauseAlignedChunks` with energy-based cut placement).

**Loop guard and re-decode.** `CohereLoopGuard` runs post-transcription in `FluidSTT.transcribe` (not per-chunk as originally designed). It checks the full word list for runs of >= 8 words repeated >= 3 times. When a loop is detected, `CohereRetryHelpers.retryLoop` splits the audio at the loop's midpoint and re-decodes both halves with fresh adapters (reusing the main `loadAndDecode` path for cancellation safety and logging). If the combined result has no loop, it replaces the original; otherwise the original is kept.

**Capped-window re-decode.** When `cappedWindows > 0`, `CohereRetryHelpers.retryCappedWindows` splits the audio at the midpoint and re-decodes both halves. FluidAudio's `cappedWindows` is a plain count — it exposes no window boundary positions or sample ranges — so the only option is a whole-file bisect at `samples.count / 2`. This costs a full second decode of the entire file, but capped windows are rare (observed on < 5 % of Cohere runs in Phase 5 hardware testing). The combined result is accepted only if it has no loop and at least as many words as the original (or strictly more words when the original had no loop either).

**Model files.** The Cohere 2.0 Nano repo (`FluidInference/cohere-transcribe-2.0-nano-coreml/q8`) ships:
- `cohere_encoder_v3.mlmodelc` (INT8, with alignment outputs)
- `cohere_decoder_cache_external_v4.mlmodelc` (FP16, 256-slot KV cache, x*x squares)
- `cohere_alignment_head.mlmodelc` (FP32, CTC + word boundary heads)
- `vocab.json` (16,384 SentencePiece tokens)
- `alignment_tokenizer.json` (BPE, 14,965 CTC classes)

`FluidModelStore.cohereModelsExist` checks for encoder (v3/v2/v1), decoder (v4/v3), and vocab. `FluidModelStore.ensureDownloaded` calls `ModelHub.download(.cohereTranscribe2NanoCoreml)` which fetches the `requiredModelsWithWordTimestamps` set.

## 11. Vocabulary Boosting (stage 5, only if a Parakeet model is locked)

- `FluidModel` gains `boostingRepo`/`boostingFolder`/`boostingRevision` (Parakeet CTC 110M). `FluidModelStore.ensureDownloaded` and `isPresent` include it (D10: always downloaded with the component).
- After decoding, if `vocabulary` is non-empty and the language label is `en`: build a `VocabularyBoostingSession` with the terms (FluidAudio drops terms under 3 characters), rescore, then **splice** `ctcReplacements` into the word list by `wordRange`. A replaced range becomes one or more words that take the first replaced word's start and the last one's end, with times spread evenly by character count. Probability = the minimum over the replaced words.
- `vocabularyUsed` is recorded app-side today (the terms the job sent), so the app can't know that boosting was skipped for a non-English meeting. Recording `[]` in that case (functional spec §6.2) needs the engine to report it: an optional `vocabularyApplied: Bool?` on `TranscriptResult`. That's an additive, XPC-visible payload field, so it goes to the user for review at the start of stage 5. If declined, the app records the sent terms even when boosting was skipped, and this is documented.
- The splice (`FluidVocabularyBooster.splice`, pure) is unit-tested on synthetic replacements; the session runs in AI tests and the STTLab A/B.
- The exact FluidAudio calls are confirmed against 0.18.6 at the start of stage 5. This stage is optional, so this doc doesn't pin them now.

**Addendum (2026-12-10): gate failed.** The STTLab A/B gate failed — boosting degrades WER (+0.41pp default thresholds, +0.13pp strict). See `results/vocabulary.md` for the full data. Boosting is disabled via nil catalog boosting fields (`boostingRepo`/`boostingFolder`/`boostingRevision` = nil on Ultra); Ultra downloads no CTC model. `SpeechEngine.parakeet.supportsCustomVocabulary = false`. The booster infrastructure (`FluidVocabularyBooster`, splice, `VocabularyBoostingSession` integration, STTLab CLI flags) is preserved for future threshold tuning. `vocabularyApplied` semantics as implemented: unsupported engine (including Ultra with boosting disabled) returns `nil`; supported engine that skipped boosting (non-English, empty vocabulary) returns `false`; pipeline ran returns `true`.

## 12. SPI Surface for STTLab

`@_spi(STTLab) public`: `FluidModelStore`, `FluidSTT.transcribe`, `FluidTranscript`. Plain `public` (pure): `FluidModel`, `FluidModelCatalog`, `FluidToken`, `FluidWord`, `FluidWordBuilder`, `FluidSegmenter`, `FluidResultBridge`, `FluidLanguageLabeler`. STTLab imports `@_spi(STTLab) import Transcription`. The app never imports the SPI.

## 13. CLI (`transcribe-cli`)

`--engine fluid` with optional `--method <id>` (default `parakeet-ultra-v2`; unknown id → error listing the catalog). *Superseded 2026-12-09:* `fluidCurrent` replaced by the per-engine defaults. Components: `[.speakerID]`, plus the method's component (`.cohere` or `.parakeet`) when the method is a locked model; other models download inside `FluidSTT` (`../architecture.md` §5.2). `CLITests` covers parsing.

## 14. Tests (this component)

| File | Covers |
|---|---|
| `FluidModelCatalogTests` | ids, engine derivation (`.cohere`/`.parakeet` per family), both locked models in catalog, revision table, language lists non-empty |
| `FluidWordBuilderTests` | §5 cases |
| `FluidSegmenterTests` | each rule; best-boundary choice; single long word; empty |
| `FluidResultBridgeTests` | leading spaces, probabilities, segment bounds, language passthrough, spaceless scripts |
| `FluidLanguageLabelerTests` | threshold, normalization, empty text, constraint passing (injected guesser) |
| `FluidModelStoreTests` | directory layout, presence with and without revision file, delete (temp `downloadBase`) |
| `SpeechEngineTests` / `XPCProcessRequestTests` (extended) | new cases round-trip; `required(for:)` |
| `CohereChunkerTests`, `CohereLoopGuardTests` (stage 3), `FluidVocabularyBoosterTests` (stage 5) | as above |
| `FluidAIModelTests` (`BISCOTTI_RUN_AI_TESTS`) | every catalog model end to end on the 3-speaker fixture through `InProcessTranscriptionEngine` |

`ModelStorage.downloadBase` is a static `let` today. `FluidModelStoreTests` needs a test seam: an internal `ModelStorage.overrideBase` task-local, read by `modelsDirectory`.
