---
status: complete
---

# Phase 3: App Re-enable

## Overview

Re-enables Parakeet custom vocabulary across the app layer: the `vocabularyEngine` 3-tier fallback, model-sheet traits, alert copy, `IntelligencePrompts` `(A/B)` sentence, manual-test steps, and doc/comment updates. `SpeechEngine.parakeet.supportsCustomVocabulary` was already set to `true` in Phase 2.

## Steps

1. **`SpeechEnginePolicies.vocabularyEngine` 3-tier fallback** (functional spec S7.3): change the fallback order to recommended-if-capable, then Parakeet (always runnable on Apple Silicon), then Whisper. Add a `canRunParakeet` parameter (defaults to `true` on Apple Silicon, injectable in tests).

2. **`SpeechEngineRowBuilder.fluidTraits`**: Parakeet row changes from "No custom vocabulary" (minus) to "Custom vocabulary" (check) with help text "Works for English meetings." Cohere keeps "No custom vocabulary."

3. **`IntelligencePrompts`**: add one sentence to both `analysisSystem` and `summaryTaskInstructions`:
   > Some words in the transcript are written as (A/B): the speech engine was unsure whether the speaker said A or B. Use the context to pick the likely one, and never write the (A/B) form in your output.

4. **Manual-test steps**: add `tx_fluid_parakeet_vocab` and `tx_fluid_parakeet_ctc_upgrade` as humanQuestion steps in `TranscriptionScript.swift`. Add `not-run` entries in `manual_test_results.json`.

5. **Doc/comment updates**: update `TranscriptionEngine.swift` processAudio doc comment, `CLAUDE.md` (two "only Whisper" references), and `specs/projects/fluid_v2/results/vocabulary.md` (dated note about parakeet_vocab restoring boosting).

## Tests

- `SpeechEnginePolicyTests.vocabularyEngineFallsBackToWhisper`: update to test 3-tier fallback (recommended not capable + Parakeet not capable -> Whisper; recommended not capable + Parakeet capable -> Parakeet).
- `SpeechEngineManagerTests.vocabularyEngineIsWhisper`: update -- with 16 GB RAM (recommended=Cohere), Parakeet is capable, so vocabularyEngine should return Parakeet, not Whisper.
- `SpeechEngineRowBuilderTests`: add test for Parakeet "Custom vocabulary" trait with help text.
- `SettingsVocabularyEngineTests`: update tests that assert Whisper is the vocab engine when it should now be Parakeet (on the default 16 GB fixture).
- `IntelligencePromptsTests`: add test that the (A/B) sentence appears in `analysisSystem` and `summaryTaskInstructions`.
