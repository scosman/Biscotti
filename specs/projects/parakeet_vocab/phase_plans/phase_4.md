---
status: complete
---

# Phase 4: STTLab and Eval Tooling

## Overview

Wire STTLab to the production vocabulary boosting pipeline so `fluid run` and `fluid boost` produce app-identical results with diagnostics, add `vocab export` for assembling real meeting vocabularies, and port the eval scripts from the explore branch with a production-tier scoring mode.

## Steps

### 1. FluidRunner: write boost diagnostics from `fluid run`

In `FluidRunner.run`, after getting the transcript back from `FluidSTT.transcribe`, write `<mid>.boost.json` from `FluidTranscript.boostDecisions`. The diagnostics file contains count-only fields: windows, decisions with word indices, tier, fit, originalScore, minProbability, originalFrequency, and term index (resolved from the raw per-meeting vocabulary, not the filtered list, so `extract.py` indices align).

File: `experiments/STTLab/Sources/STTLabHome/FluidRunner.swift`

- Add a `BoostDiagnostics` struct (Codable) with per-decision events and summary counts.
- After a successful transcription, build diagnostics from `transcript.boostDecisions` and write to `<mid>.boost.json`.
- Remove `--vocab-cbw` and `--vocab-min-similarity` from FluidCommand (not in production API).

### 2. FluidBoostRunner: production pipeline with `--gate` option

New file: `experiments/STTLab/Sources/STTLabHome/FluidBoostRunner.swift`

Port the explore branch's offline boost runner, but rewire it to use the production `FluidVocabularyBooster.boost` instead of `boostExperiment`. Load saved tokens, rebuild words with `FluidWordBuilder`, load CTC via `FluidModelStore.loadBoostingModels`, and call `FluidVocabularyBooster.boost` with `gate: .production` or `.off`. Same diagnostics file format. Remove `--mode`, `--window`, `--ctc` and CTC-threshold flags from the CLI.

CLI: `sttlab fluid boost --from TAG --tag-suffix S --vocab-json FILE [--gate production|off] [--meeting MID...]`

### 3. FluidCommand: register boost subcommand

File: `experiments/STTLab/Sources/sttlab/FluidCommand.swift`

Add `FluidBoostCommand` to the `fluid` subcommands. Remove the explore-branch parameters (`--vocab-cbw`, `--vocab-min-similarity`).

### 4. VocabularyService: add `assembledVocabulary(meetingID:forceCalendarEnabled:)` entry point

File: `Packages/BiscottiKit/Sources/Vocabulary/VocabularyService.swift`

Add a method that always includes custom vocabulary (user terms) and, when `forceCalendarEnabled` is `true`, includes calendar-derived terms (attendees, companies, uncommon calendar words) regardless of the `calendarVocabularyEnabled` settings toggle. The `forceCalendar` parameter propagates through `buildInputs` so `VocabularyAssembler.assemble` sees `calendarEnabled = true` when calendar context is present. Test added to verify attendee/company terms appear with `forceCalendarEnabled: true` when `calendarVocabularyEnabled == false`.

### 5. STTLab Package.swift: add Vocabulary dependency

File: `experiments/STTLab/Package.swift`

Add `.product(name: "Vocabulary", package: "BiscottiKit")` to STTLabHome's dependencies.

### 6. VocabExportCommand: `sttlab vocab export`

New files:
- `experiments/STTLab/Sources/STTLabHome/VocabExporter.swift` (logic)
- `experiments/STTLab/Sources/sttlab/VocabCommand.swift` (CLI)

Reads `selection.json` (meetingID -> meetingUUID), opens the Biscotti store via `StoreReader.openScratchStore` (shared helper, extracted from the duplicate scratch-copy logic), assembles vocabulary per meeting via `VocabularyService.assembledVocabulary(meetingID:forceEnabled:)`, appends `--extra` terms, deduplicates, and writes `{mid: [terms]}`.

Register `VocabCommand` in `STTLabCLI.swift`.

### 7. Eval scripts: port from explore branch

Copy `extract.py`, `judge_prompt_template.md`, `score.py`, and `README.md` from the explore branch to `experiments/STTLab/scripts/vocab_eval/`.

Add `--tiers-from-events` mode to `score.py` that reads each swap's tier from the boost event diagnostics (instead of re-deriving from thresholds) and prints the production row plus a "no gate" comparison.

## Tests

- `VocabularyServiceTests.forceCalendarEnabled`: verifies that `assembledVocabulary(forceCalendarEnabled: true)` includes attendee/company terms when `calendarVocabularyEnabled == false`, and that `effectiveVocabulary` still respects the toggle.
- Existing `calendarToggleOff` test confirms `effectiveVocabulary` returns user terms only (unchanged behaviour).

## Parity check (functional spec §10.3)

Ran `sttlab fluid boost --gate production` and `--gate off` on m01 (17 explore events) and m03 (40 explore events) with the jargon-only list (31 terms) against saved Ultra tokens (`parakeet-ultra-v2`). Compared with explore run `parakeet-ultra-v2+g-w30`.

| Meeting | Explore events | Prod decisions (H/L) | Off decisions | Shared positions | Score match | Tier match |
|---------|---------------|---------------------|---------------|-----------------|-------------|------------|
| m01     | 17            | 13 (3H/10L)         | 16            | 16 of 16        | 16/16       | 13/13      |
| m03     | 40            | 12 (6H/6L)          | 21            | 21 of 21        | 21/21       | 12/12      |

- **Scores**: exact match on all shared positions (replacementScore, originalScore, minProbability: max delta 0.000000 on both meetings). The 28-vs-31 term difference in the CTC vocabulary context does not change scores for the shared terms.
- **Tiers**: 100% match -- applying production thresholds to explore events produces the same HIGH/LOW assignment for all 25 gated decisions.
- **Explore-only events (m01: 1, m03: 19)**: every one is on a term with fewer than 4 letter/digit characters (3 such terms at indices 12, 18, 19 in the 31-term jargon list). Production's `filterTerms` removes these before CTC rescoring (the explore's `boostExperiment` passed the unfiltered list). Even without `filterTerms`, the production gate's `minTermLength = 4` would reject them. Zero explore-only events on terms with 4+ letter/digit characters; zero overlapping ranges among the explore-only set. No effect on HIGH/LOW decisions for shipped terms.
- **Conclusion**: parity confirmed. The production pipeline reproduces explore scores exactly for all terms that pass `filterTerms`. The event-count gap is entirely from short terms the production pipeline correctly excludes.
