---
status: complete
---

# Phase 10: UI

## Overview

Builds the SwiftUI views, copy, and remaining UI pieces for the four-engine sheet, language help tags, sidebar upgrade prompt, generalized vocabulary alerts, onboarding integration, re-transcribe submenu, and licence attribution data.

## Steps

1. **New file: `SpeechEngineLanguages.swift`** (Transcription package). Fixed language code lists per engine: `whisper` (99 codes from WhisperKit), `cohere` (from FluidModelCatalog), `parakeet` (from FluidModelCatalog). Public API exposes `[String]` per engine.

2. **New type: `LanguageTraitInput`** (ModelManagementUI). Struct with `codes: [String]` and `mode: .auto | .manual(defaultCode:) | .unavailable`. Added to `SpeechEngineSnapshot` as `languages: [SpeechEngine: LanguageTraitInput]`.

3. **New file: `LanguageListFormatter.swift`** (ModelManagementUI). Pure formatting: `traitText(_:)` returns "25 languages, auto-detection" etc. `helpText(_:displayLocale:)` builds the full help tag per UI design SS2.7: priority ordering, common list, all-languages list, short-list form, Apple default marking.

4. **Update `SpeechEngineRowBuilder`**: Wire language trait input through. Apple traits: replace hardcoded "Manual selection" with language count + help tag (or just "Manual selection" when unavailable). Whisper/Fluid traits: add help tag to the language trait. Remove `hasLocalePicker` from Apple's grid trait. Add `localeLine` below the trait grid for Apple's "Language:" + picker (shown only when available).

5. **Update `SpeechModelSheet` / `SpeechEngineRowView`**: Render `.help()` on traits that have it. Move locale picker from inline grid cell to its own "Language:" line below the trait grid. Generalize the vocabulary alert message to substitute engine name from `pendingAction`. Remove Phase 10 TODOs.

6. **Update `SpeechModelSheetViewModel`**: Add `turnOffVocabularyMessage` computed property using `pendingAction.engine`. Build `LanguageTraitInput` values in the snapshot.

7. **Update `SettingsVocabularySection`**: Rename alert title from "Requires Whisper Transcription" to "Requires {VocabEngine}" using `SpeechEngineDisplay.name(viewModel.vocabularyEngine)`. Rename button text to "Switch to {VocabEngine}". Remove TODO.

8. **Update `SettingsViewModel`**: Rename `showRequiresWhisperAlert` to `showRequiresVocabularyEngineAlert`. Add `vocabularyEngine` passthrough. Remove TODO.

9. **Sidebar upgrade prompt**: Add a small, quiet prompt view to `AppShellView` sidebar (above Settings row). Shows when `showUpgradePrompt` is true. Clicking calls `handleUpgradePromptTapped()` and navigates to Settings with the speech model sheet open. Add `showUpgradePrompt` and `handleUpgradePromptTapped()` to `AppShellViewModel`.

10. **Licence attribution data**: Add `ModelLicenseInfo` constants in `SpeechEngineDisplay` with licence names and URLs for Parakeet (CC-BY-4.0), Cohere (Apache-2.0), FluidAudio (Apache-2.0), WhisperKit/SpeakerKit (MIT). No licence files added; just code constants for the future licence screen.

11. **Fix `appleTraits`**: Replace hardcoded "Manual selection" with the language-count line from `LanguageListFormatter`, using `SpeechEngineLanguages` via the snapshot.

## Tests

- `LanguageListFormatterTests`: both list forms (>16 and <=16), boundary at 16/17, Apple default ordering and marking, "and" join for 2 and 3 items, unranked languages, unavailable mode.
- `SpeechEngineRowBuilderTests` (extended): help text attached to language traits for all four engines; Apple locale line present when available, absent when unavailable; Apple language count correct.
- `SpeechModelSheetViewModelTests` (extended): turnOffVocabularyMessage uses pending engine name.
- `SpeechEngineLanguagesTests`: whisper count is 99, cohere count is 14, parakeet count is 25, no duplicates.
- Settings vocabulary alert: title and button text use vocabulary engine name.
