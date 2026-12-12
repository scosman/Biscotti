---
status: complete
---

# Phase 2: Production Booster and Model Store

## Overview

Rewrite `FluidVocabularyBooster` as the production pipeline with a two-tier gate (HIGH replaces, LOW writes `(a/b)` markers), windowed rescoring (one token per word), and punctuation-aware text application. Update `FluidModelStore` for CTC model lifecycle (presence, download with weighted progress, load). Wire the booster into `FluidSTT.assembleTranscript`. Re-enable `SpeechEngine.parakeet.supportsCustomVocabulary`. Comprehensive unit tests for all pure logic.

## Steps

1. **FluidModel catalog** (`FluidModel.swift`): Add `boostingEstimatedBytes: Int64` field. Set Parakeet Ultra's `boostingRepo = "FluidInference/parakeet-ctc-110m-coreml"`, `boostingFolder = "parakeet-ctc-110m-coreml"`, `boostingRevision = "accdafd8cf8a2ff1cabe3c11e54416b405d409aa"`, `boostingEstimatedBytes = 100_000_000`. Update `with(melChunkContext:)` to carry the new field.

2. **FluidModelStore** (`FluidModelStore.swift`):
   - `isPresent`: decouple from CTC — check primary files only. Remove the D10 coupling (the `if model.supportsVocabularyBoosting` guard on CTC presence).
   - `boostingModelPresent`: make public. Check for `CtcModels.modelsExist(at:)` plus the revision marker.
   - `ensureBoostingModel`: fix download bug (use `CtcModels.download(to:, variant: .ctc110m)` instead of `AsrModels.download(version: .tdtCtc110m)`). Write revision marker.
   - `loadBoostingModels(model, status:) -> CtcModels?`: ensure + load, return nil on failure.
   - `ensureDownloaded` for Parakeet: after primary, download CTC. Progress: map primary to `[0, w]` and CTC to `[w, 1]` where `w = estimatedDownloadBytes / (estimatedDownloadBytes + boostingEstimatedBytes)`. Remove the TODO comment.

3. **FluidVocabularyBooster** (`FluidVocabularyBooster.swift`): Full rewrite.
   - Types: `Gate`, `Tier`, `Candidate`, `Decision`, `Output`.
   - Pure functions: `filterTerms`, `makeWindows`, `originalFrequency`, `classify`, `resolveOverlaps`, `apply`.
   - Model-bound: `boost(words:samples:terms:ctcModels:gate:)`.
   - Delete: old `boost(words:tokens:...)`, `boostExperiment`, `TokenMode`, `ExperimentOptions`, `ExperimentDiagnostics`, `ExperimentEvent`, `mapReplacements`, `normalizeForCompare`, `rescoreWordWindow` (experiment version). Keep `splice` and `splitReplacementText` as `apply` uses them internally.

4. **FluidSTT** (`FluidSTT.swift`):
   - `assembleTranscript`: replace old booster call with new pipeline per architecture §3. Add `gate` parameter (SPI, default `.production`).
   - `FluidTranscript`: add SPI `boostDecisions: [FluidVocabularyBooster.Decision]` field.
   - Remove `vocabThresholds` parameter from `transcribe` and `assembleTranscript`.

5. **SpeechEngine** (`SpeechEngine.swift`): `supportsCustomVocabulary` returns `true` for `.parakeet`.

6. **Unit tests**: New `FluidVocabularyBoosterTests` covering filterTerms, makeWindows, originalFrequency, classify (every threshold edge), resolveOverlaps, apply (HIGH with punctuation, LOW markers, multi-word, out-of-range). Updated FluidModelStoreTests for decoupled presence, boostingModelPresent. SpeechEngine test updates.

## Tests

- `filterTermsDropsShortTerms`: terms < 4 letters/digits dropped
- `filterTermsDeduplicatesCaseInsensitive`: first spelling kept
- `filterTermsKeepsOriginalCasing`: exact text preserved
- `makeWindows30sLimit`: windows respect 30s max
- `makeWindowsLargestGapCut`: cut at largest gap in last third
- `makeWindowsSingleLongWord`: one word per window edge case
- `makeWindowsEmpty`: no words => no windows
- `originalFrequencyCountsHighConfidenceMatches`: normalized, >= 0.9
- `classifyHighTier`: meets all HIGH criteria
- `classifyLowTier`: not HIGH, meets LOW criteria
- `classifyDrop`: probability >= 0.99 -> dropped
- `classifyMissingFit`: nil fit fails fit rule
- `classifyShortTerm`: < 4 chars dropped
- `resolveOverlapsFirstWins`: overlapping decisions resolved
- `applyHighWithTrailingPunctuation`: punctuation preserved
- `applyHighMultiWordTerm`: time spread by character count
- `applyLowMarkerText`: `(original/term)` format correct
- `applyLowSpanTiming`: single word spanning original range
- `applyLeadingPunctuation`: leading punctuation preserved
- `applyProbabilityMinimum`: min probability over span
- `applySeveralDecisions`: multiple decisions applied correctly
- `applyOutOfRangeGuard`: out-of-range decision skipped
- `isPresentDecoupledFromCTC`: Parakeet present without CTC model
- `boostingModelPresentChecksFiles`: requires model files + revision
- `parakeetSupportsCustomVocabulary`: engine capability test
