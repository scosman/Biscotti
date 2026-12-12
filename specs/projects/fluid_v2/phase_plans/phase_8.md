---
status: complete
---

# Phase 8: Vocabulary Boosting for Parakeet Ultra

## Overview

Add FluidAudio vocabulary boosting (CTC rescoring) to Parakeet Ultra. The CTC model (Parakeet CTC 110M, ~98 MB) is always downloaded with the Parakeet component. After decoding, if the vocabulary is non-empty and the detected language is English, the engine runs `VocabularyBoostingSession.rescore` and splices replacements into the word list. A new `TranscriptResult.vocabularyApplied: Bool?` field records whether boosting ran. An STTLab A/B gate decides whether to ship it enabled.

## Steps

1. **FluidModel: boosting fields.** Add optional `boostingRepo: String?`, `boostingFolder: String?`, `boostingRevision: String?` to `FluidModel`. Update `with(melChunkContext:)` to carry them. Set them on the Parakeet Ultra catalog entry (repo `FluidInference/parakeet-ctc-110m-coreml`, revision recorded from HF).

2. **FluidModelCatalog: revision overrides.** Include the boosting repo in `revisionOverrides` when non-nil.

3. **FluidModelStore: download, presence, delete for the CTC model.** `ensureDownloaded` for Parakeet TDT also downloads the CTC model (same revision-marker pattern in a separate directory). `isPresent` checks both directories. `delete` removes both.

4. **FluidVocabularyBooster.swift (new, pure).** `splice` function: given the original `[FluidWord]` list and an array of replacements (each with `wordRange` and replacement text), produce an updated `[FluidWord]` list. Each replaced range becomes one or more words inheriting the original range's start/end, with times spread evenly by character count. Probability = minimum over the replaced words.

5. **FluidSTT: vocabulary parameter.** Add `vocabulary: [String]` parameter to `transcribe`. After decode + word building + language labelling, if language is `en`, vocabulary is non-empty, and model family is `.parakeetTDT`: load the CTC model, build a `VocabularyBoostingSession`, rescore, and splice replacements. Set `vocabularyApplied = true`. If language is not English or vocabulary is empty, set `vocabularyApplied = false`. Return the flag on `FluidTranscript`.

6. **InProcessTranscriptionEngine: pass vocabulary.** `runFluidSTT` passes `customVocabulary` to `FluidSTT.transcribe` for `.parakeet` engine. `.cohere` passes `[]`.

7. **TranscriptResult: `vocabularyApplied: Bool?`.** Optional field, default nil, backward compatible. Set in `assembleResult` from the Fluid transcript's flag.

8. **SpeechEngine: `supportsCustomVocabulary`.** A computed property: `true` for `.whisper` and `.parakeet`, `false` for `.apple` and `.cohere`. Used by Phase 9 (app logic) but defined here for correctness.

9. **Mark manual tests not-run** for `tx_*` steps in `manual_test_results.json`.

## Tests

- `FluidVocabularyBoosterTests`: single replacement; multi-word replacement; overlapping ranges; empty vocabulary; empty replacements; probability minimum; time spreading by character count.
- `FluidModelCatalogTests` (extend): boosting repo in revision overrides for Parakeet Ultra.
- `FluidModelStoreTests` (extend): presence check includes CTC directory; delete removes CTC directory.
- `SpeechEngineTests` (extend): `supportsCustomVocabulary` values for all four engines.
- `TranscriptResultTests` (extend or new): `vocabularyApplied` encodes/decodes, nil by default.
