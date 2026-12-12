---
status: complete
---

# Architecture: Parakeet Custom Vocabulary

Small project. Everything fits here; no component docs. Reference code: branch `scosman/parakeet_vocab_explore`. Commit `8c17f26` has the `FluidWordBuilder` fix and the experiment booster (`FluidVocabularyBooster.boostExperiment`, `makeWindows`, `ExperimentDiagnostics`). Port the logic; do not copy the experiment API (raw mode, CTC variants and aliases go away).

## 1. Files touched

| Area | File | Change |
|---|---|---|
| Word builder | `Packages/Transcription/Sources/Transcription/Fluid/FluidWordBuilder.swift` | Bare-boundary rule (`pendingBoundary`, from the explore branch); doc comment lists the documented differences from FluidAudio |
| Booster | `.../Fluid/FluidVocabularyBooster.swift` | Rewritten as the production pipeline (§2) |
| Orchestration | `.../Fluid/FluidSTT.swift` | `assembleTranscript` calls the new booster (§3) |
| Catalog | `.../Fluid/FluidModel.swift` | Ultra gets the CTC fields; `boostingEstimatedBytes` |
| Store | `.../Fluid/FluidModelStore.swift` | CTC presence, download, delete, progress weight (§4) |
| Engine | `.../Transcription/SpeechEngine.swift` | `supportsCustomVocabulary` = Whisper and Parakeet |
| Policy | `Packages/BiscottiKit/Sources/TranscriptionService/SpeechEnginePolicies.swift` | `vocabularyEngine` fallback order (functional spec §7.3) |
| UI | `.../ModelManagementUI/SpeechEngineRowBuilder.swift` | Per-engine vocabulary trait and help text |
| Prompts | `.../Intelligence/IntelligencePrompts.swift` | `(A/B)` sentence (functional spec §8) |
| Manual tests | `.../ManualTestKit/Scripts/TranscriptionScript.swift`, `ManualTestApp/Results/manual_test_results.json` | 1 action (`tx_fluid_parakeet_vocab`: full transcript + per-term analysis) + 1 humanQuestion (`tx_fluid_parakeet_vocab_ok`). Also covers the CTC loaded-model success path on hardware (real `.mlmodelc` files). |
| CTC upgrade unit tests | `Packages/Transcription/Tests/TranscriptionTests/FluidModelStoreTests.swift` (`FluidModelStoreCTCTests`) | Download invoked when CTC absent; nil for non-boosting model; nil on download failure (§4.7); no-op for Cohere. CTC-present skip and loaded-model success need real models → covered by `tx_fluid_parakeet_vocab`. |
| STTLab | `experiments/STTLab/Sources/...` | `fluid boost` uses production; `--gate off`; `vocab export` (§5) |
| Eval scripts | `experiments/STTLab/scripts/vocab_eval/` | From the explore branch; `score.py` production-tier mode |
| Docs | `CLAUDE.md`, `specs/projects/fluid_v2/results/vocabulary.md` (dated note), `SpeechEngine` doc comments | "Only Whisper supports custom vocabulary" text updated |

## 2. `FluidVocabularyBooster` (production)

Pure parts are `public` and unit-tested. The model-bound part takes injected CTC models.

```swift
public enum FluidVocabularyBooster {
    /// Gate thresholds. Values from specs/projects/parakeet_vocab/results.md §4
    /// (method: eval_method.md). Change only with a new judged evaluation.
    public struct Gate: Sendable, Equatable {
        public var minTermLength = 4
        public var highMaxProbability: Float = 0.9
        public var highMinFit: Float = 0
        public var lowMaxProbability: Float = 0.99
        public var lowMinFit: Float = -1.5
        public var lowMaxOriginalFrequency = 5
        public static let production = Gate()
        /// STTLab only: every candidate is HIGH (for tuning runs).
        @_spi(STTLab) public static let off: Gate
    }

    public enum Tier: String, Sendable, Codable { case high, low }

    public struct Candidate: Sendable, Equatable {   // one rescorer result, our word indices
        public var wordRange: Range<Int>
        public var term: String
        public var fit: Float?                       // replacementScore
        public var originalScore: Float
    }

    public struct Decision: Sendable, Equatable {
        public var candidate: Candidate
        public var tier: Tier
        public var minProbability: Float
        public var originalFrequency: Int
    }

    public struct Output: Sendable {
        public var words: [FluidWord]
        public var applied: Bool                     // pipeline ran (spec §3.2)
        public var decisions: [Decision]             // for STTLab diagnostics
        public var windows: Int
        public var rescoreSeconds: Double
    }

    // Pure
    public static func filterTerms(_ vocabulary: [String]) -> [String]                 // spec §3.1
    public static func makeWindows(words: [FluidWord], maxSeconds: Double) -> [Range<Int>]
    public static func originalFrequency(words: [FluidWord]) -> (Range<Int>) -> Int   // spec eval_method §6
    public static func classify(_ c: Candidate, words: [FluidWord],
                                frequency: Int, gate: Gate) -> Decision?
    public static func resolveOverlaps(_ d: [Decision]) -> [Decision]                  // sorted, first wins
    public static func apply(_ d: [Decision], to words: [FluidWord]) -> [FluidWord]   // spec §5 text rules

    // Model-bound
    static func boost(words: [FluidWord], samples: [Float], terms: [String],
                      ctcModels: CtcModels, gate: Gate = .production) async -> Output
}
```

`boost` steps:

1. Create a `VocabularyBoostingSession(vocabulary: CustomVocabularyContext(terms: terms.map { CustomVocabularyTerm(text: $0) }), ctcModels:, thresholds: .default)`. If this throws, return the unboosted words with `applied = false`.
2. For each window from `makeWindows(maxSeconds: 30)`: slice the audio (±0.5 s, clamped). Build one `TokenTiming(token: " " + text, tokenId: -1, startTime: local, endTime: local, confidence: probability)` per word. Call `session.rescore(text: words joined by " ", tokenTimings:, audioSamples:)`.
3. Map each result with `shouldReplace`, a `wordRange` and a `replacementWord` to a `Candidate` (offset by the window start; the term is matched to the filtered list without regard to case; drop the result if there is no match or the range is out of bounds).
4. Then `classify`, `resolveOverlaps` and `apply`.

`apply` (pure):

- Split leading and trailing punctuation off the span (core = span text without the first word's leading punctuation and the last word's trailing punctuation).
- HIGH: the term's words via `splitReplacementText`, with the leading punctuation added to the first new word and the trailing punctuation to the last new word.
- LOW: one `FluidWord(text: lead + "(" + core + "/" + term + ")" + trail, start: span start, end: span end, probability: span min)`.

Delete: the legacy `boost(words:tokens:…)`, `boostExperiment`, `TokenMode`, `ExperimentOptions`, the alias syntax, and `mapReplacements`. Keep `splice` only if `apply` uses it; otherwise remove it and its tests.

`FluidAudio`'s debug logging prints replacement words. Leave FluidAudio's logger as is, and keep our own `Logger` lines count-only (no term or word text at info level or above).

## 3. `FluidSTT.assembleTranscript`

```
words = FluidWordBuilder.words(from: tokens)
(lang, conf) = FluidLanguageLabeler.label(...)
vocabularyApplied: Bool? = nil
if model.supportsVocabularyBoosting {
    let terms = FluidVocabularyBooster.filterTerms(vocabulary)
    if terms.isEmpty || lang != "en" { vocabularyApplied = false }
    else if let ctc = await FluidModelStore.loadBoostingModels(model, status:) {   // downloads if missing
        let out = await FluidVocabularyBooster.boost(words:, samples:, terms:, ctcModels: ctc, gate: gate)
        words = out.words; vocabularyApplied = out.applied; boostDiagnostics = out
    } else { vocabularyApplied = false }                      // CTC unavailable: log, continue
}
```

- `gate` is a parameter of `FluidSTT.transcribe` with default `.production` (SPI parameter for STTLab).
- `FluidTranscript` gains an SPI field `boostDecisions: [FluidVocabularyBooster.Decision]` (empty by default) so STTLab can write diagnostics. It is not sent over XPC.
- The CTC models are loaded per job and released with the job, like the main model.

## 4. `FluidModelStore` and `FluidModel`

- **`FluidModel` (Ultra entry):**
  - `boostingRepo = "FluidInference/parakeet-ctc-110m-coreml"`;
  - `boostingFolder = "parakeet-ctc-110m-coreml"` (must equal FluidAudio's `Repo.parakeetCtc110m.folderName`, because `CtcModels.load(from:)` resolves the folder from the parent directory);
  - `boostingRevision` = the HF commit recorded at implementation time (the same way as the other pins);
  - `boostingEstimatedBytes = 100_000_000`.
- **`isPresent(model)`:** checks the primary files only. Remove the D10 coupling, so an upgrade never shows Parakeet as not downloaded.
- **`boostingModelPresent(model)`:** files (`MelSpectrogram.mlmodelc`, `AudioEncoder.mlmodelc`, `vocab.json`, `tokenizer.json`, as `CtcModels.modelsExist` defines) plus the revision marker.
- **`ensureBoostingModel(model, progress:)`:** if not present, `CtcModels.download(to: boostingDirectory, variant: .ctc110m, progressHandler:)`, then write the revision marker. **Fix:** the current `downloadBoostingModel` downloads the wrong model (`AsrModels.download(version: .tdtCtc110m)`, the TDT-CTC hybrid).
- **`loadBoostingModels(model, status:) -> CtcModels?`:** `ensureBoostingModel` (status: "Downloading custom vocabulary model"), then `CtcModels.load(from: boostingDirectory, variant: .ctc110m)`. Returns nil on any error, and logs it.
- **`ensureDownloaded(model, progress:)`** (new Parakeet download): after the primary files, call `ensureBoostingModel`. Progress: map the primary handler to `[0, w]` and the CTC handler to `[w, 1]`, with `w = estimatedDownloadBytes / (estimatedDownloadBytes + boostingEstimatedBytes)`. Reuse `DownloadProgressThrottle` (monotonic). Remove the `TODO` about boosting progress.
- **Disk check:** `estimatedDownloadBytes + boostingEstimatedBytes` for Parakeet.
- **`delete(model)`:** already removes the boosting folder. Keep it.

App side (`SpeechEngineManager`, the download flow): no change. Parakeet readiness follows `isPresent`. The CTC model is the worker's concern (fetched in `FluidSTT` when boosting needs it).

## 5. STTLab

- **`FluidRunner` / `fluid run`:** passes `vocabulary` (already does) and writes `<mid>.boost.json` from `FluidTranscript.boostDecisions` (count-only: windows, decisions with word indices, tier, fit, originalScore, minProbability, originalFrequency, term index). Drop `--vocab-cbw` and `--vocab-min-similarity`.
- **`fluid boost`:** loads saved tokens, rebuilds words with `FluidWordBuilder`, loads CTC via `FluidModelStore.loadBoostingModels`, and calls `FluidVocabularyBooster.boost` with `--gate production|off`. Same diagnostics file. Remove `--mode`, `--window`, `--ctc` and the CTC-threshold flags.
- **`vocab export --out <file> [--extra <terms.json>]`:**
  - Reads `selection.json` (`meetingID` → `meetingUUID`) and the Biscotti store via `StoreReader`'s `DataStore`.
  - For each meeting, assembles the vocabulary as `VocabularyService.effectiveVocabulary` would *with custom vocabulary and calendar vocabulary on*: add a `VocabularyService` entry point `assembledVocabulary(meetingID:forceEnabled:)` that skips the two settings toggles.
  - Appends the extra list, removes duplicates, and writes `{mid: [terms]}`.
  - New STTLab dependency: `.product(name: "Vocabulary", package: "BiscottiKit")`.
- **`scripts/vocab_eval/score.py`:** add `--tiers-from-events`, which takes each swap's tier from the event (production gate) instead of re-deriving it, and prints the production row plus "no gate" (needs a `--gate off` run on the same tokens).

## 6. Testing

Unit tests (`make test`, no models):

- **`FluidWordBuilderTests`:** bare boundary + digits, decimals, `" -"`, `" '"`, leading punctuation, `<unk>`.
- **New `FluidWordBuilderConformanceTests`:** a fixture `Fixtures/parakeet_token_patterns.json` (synthetic text, real token shapes). Assert our boundaries equal `FluidAudio.buildWordTimings` except for the documented differences. The test target needs `.product(name: "FluidAudio", package: "FluidAudio")` added to `TranscriptionTests`' dependencies.
- **`FluidVocabularyBoosterTests`:**
  - `filterTerms` (length, duplicates, case kept).
  - `makeWindows` (30 s limit, largest-gap cut, single long word, empty).
  - `originalFrequency` (normalization, the 0.9 threshold, multi-word spans).
  - `classify` (each threshold edge for HIGH and LOW, a missing fit, short terms).
  - `resolveOverlaps`.
  - `apply` (HIGH with trailing punctuation, multi-word term timing, LOW marker text and timing, leading punctuation, probability minimum, several decisions, out-of-range guard).
- **`FluidModelStore` presence and delete tests:** Parakeet present without CTC; `boostingModelPresent`; delete removes both (temp directory).
- **`FluidSTT` gating logic:** a non-English label, empty terms after the filter, CTC unavailable → `vocabularyApplied == false`.
- **Policy and UI:** `supportsCustomVocabulary`, `vocabularyEngine` fallback order, row traits per engine, the alert message names both capable engines.
- **`IntelligencePrompts`:** the sentence appears in both system prompts.

AI tests (`make test-ai`, a human runs them): add `parakeetVocabularyBoostSmoke`. It transcribes the bundled 3-speaker sample with a term list that includes one invented term, and checks that the pipeline ran (`vocabularyApplied == true`) and that no `(…/…)` marker contains a term shorter than 4 characters. It needs the CTC model.

## 7. Risks

- **FluidAudio upgrades:** the conformance test catches changes to the grouping rule. A FluidAudio or CTC-model bump requires the `eval_method.md` validation again (CLAUDE.md already requires an STTLab re-run).
- **Vocabulary size:** the real per-meeting vocabularies can be larger than 31 terms. FluidAudio's size-based defaults change the similarity floor (≤ 10 terms: 0.50; ≤ 100: 0.55; > 100: 0.60). Validation (§10) uses real sizes. If the results differ a lot by vocabulary size, report it.
- **Attendee names** are a new term class. Common-word names ("Will", "Mark") are a risk; the 4-character filter and the probability gate are the guards. Validation reports names separately.
- **Rescore time** in release is not yet measured (functional spec §4.8).
