---
status: complete
---

# Phase 9: App Logic for Four Engines

## Overview

Wire the four-engine model (`.whisper`, `.apple`, `.cohere`, `.parakeet`) into BiscottiKit app logic: SpeechEngineManager state, recommendation policy, display data, download/delete actions, the `sttEngineChosenByUser` flag, the existing-user pin, TranscriptionService vocabulary routing, and all view-model logic for Settings, ModelManagement, MeetingDetail, and onboarding. Phase 10 builds the SwiftUI views; this phase delivers the testable logic layer only.

## Steps

### 1. DataStore: `sttEngineChosenByUser` field
- Add `sttEngineChosenByUser: Bool = false` to `AppSettings` (SwiftData model) and `AppSettingsData` (DTO).
- Wire through `settings()` read, `updateSettings()` write, and the DTO init.

### 2. `SpeechEnginePolicies.swift` — generalize policies
- Replace `SpeechEnginePolicy.recommended: SpeechEngine` (static `.whisper`) with `recommended(ramGB:) -> SpeechEngine` (>=16: `.cohere`, <16: `.parakeet`). Keep injectable RAM for tests.
- Add `sheetOrder: [SpeechEngine]` = `[.cohere, .parakeet, .apple, .whisper]`.
- Add `vocabularyEngine(recommended:capable:) -> SpeechEngine` — recommended if capable, else `.whisper`.
- Add `fallbackAfterDelete(deleted:recommended:isReady:) -> SpeechEngine?` — recommended if != deleted and ready; else first ready in sheetOrder that isn't deleted; else nil.

### 3. `SpeechEngineDisplay.swift` (new) — copy constants
- `name(_:)`, `technicalLine(_:)`, `sizeLabel(_:)`, `deleteFreesLabel(_:)`.
- Cohere: "Cohere Nano", "Cohere Transcribe 2.0 Nano · 510 MB", "510 MB".
- Parakeet: "Parakeet", "Parakeet TDT 0.6B · 630 MB", "630 MB".
- Whisper: "Whisper", "Whisper V3 Turbo · 626 MB", "626 MB".
- Apple: "Apple Speech", tech line unchanged, nil size.

### 4. `EngineDownloadState.preparing` — new case
- Add `.preparing` case. Update `isDownloading` to include `.preparing`.

### 5. `SpeechEngineManager` — four-engine state and actions
- Add `cohere: EngineDownloadState`, `parakeet: EngineDownloadState`.
- Replace `hasEnoughDiskForWhisper` with `hasEnoughDisk(for:) -> Bool` backed by per-engine disk map.
- Add `sttEngineChosenByUser: Bool` observable state, loaded in `refresh()`.
- Generalize `recommended` to call `SpeechEnginePolicy.recommended(ramGB:)`.
- Generalize `target` fallback: Apple unavailable → `recommended` (not hardcoded `.whisper`).
- `isReady(.cohere)` → `cohere == .downloaded`, likewise `.parakeet`.
- `isAnyDownloadInFlight` includes cohere and parakeet (and `.preparing`).
- `effectiveCustomVocabulary` uses `supportsCustomVocabulary` check.
- Add `isVocabularyCapable(_:) -> Bool` forwarding to `SpeechEngine.supportsCustomVocabulary`.
- Add `vocabularyEngine` computed property.
- `summaryLabel` for `.cohere`/`.parakeet`: `SpeechEngineDisplay.name(engine)`.
- `refresh()`: load cohere/parakeet presence, disk map, `sttEngineChosenByUser`.
- `download(_:)`: Fluid engines check disk, set state, download, warm-up (`.preparing` on status match), shutdown.
- Replace `deleteWhisper()` with `delete(_:)` handling whisper, cohere, parakeet. Uses `fallbackAfterDelete`.
- Add `writeSelectionChosen(_:)` that sets both selection and the flag.
- `persistTargetIfUnset()` does NOT set the flag.
- `pinExistingUserIfNeeded(onboardingComplete:)`: if recommended != .whisper, selection == nil, onboardingComplete, isReady(.whisper) → write `.whisper`. Does NOT set `sttEngineChosenByUser`.
- Sidebar prompt: `showUpgradePrompt: Bool` (target == .whisper && !sttEngineChosenByUser), `handleUpgradePromptTapped()` (set flag true, let UI open settings/sheet).

### 6. `TranscriptionService` — vocabulary by capability
- `executeJob` vocab: `engines.isVocabularyCapable(config.engine)` instead of `config.engine == .whisper`.

### 7. `AppCore` — existing-user pin
- After `speechEngines.refresh()`, call `speechEngines.pinExistingUserIfNeeded(onboardingComplete:)`.

### 8. `SpeechEngineRowBuilder` — four rows
- Extend `SpeechEngineSnapshot` with cohere/parakeet download states, `hasEnoughDisk: [SpeechEngine: Bool]`, `vocabularyCapable`, `sttEngineChosenByUser`.
- `rows(_:)` returns rows in `SpeechEnginePolicy.sheetOrder`, including `fluidRow` for each Fluid engine.
- Update Whisper traits (new spec: "99 languages, auto-detection", "Custom vocabulary", existing strength trait, "Slowest").
- Update Apple traits: language trait text from count + ", manual selection".
- Fluid rows: "Most accurate", speed trait, language trait, vocabulary trait.
- `.preparing` → new `Progress.preparing` case.

### 9. `SpeechModelSheetViewModel` — generalized alerts and actions
- `pendingAction: (engine: SpeechEngine, kind: PendingActionKind)?` replaces `pendingAppleAction`.
- Vocabulary guard applies to any non-vocabulary-capable engine.
- `deleteCandidate: SpeechEngine?` replaces `showDeleteWhisper`.
- Delete message uses `SpeechEngineDisplay.deleteFreesLabel` and vocabulary sentence.
- `tapChoose`/`tapDownload` guard vocabulary for all non-capable engines. Download/choose set `sttEngineChosenByUser` flag.

### 10. `ReTranscribeMenuBuilder` — four items
- Accept `[SpeechEngine: EngineDownloadState]` and `currentEngine: SpeechEngine?`.
- Build items in `SpeechEnginePolicy.sheetOrder`.
- `currentTranscriptEngine` uses `TranscriptionMethod(id:).engine`.
- Remove TODO placeholders.

### 11. `SettingsViewModel` — vocabulary generalization
- `requestCustomVocabularyEnabled`: guard when target is NOT vocabulary-capable (not just `.apple`).
- `switchToVocabularyEngine()` replaces `switchToWhisperForVocabulary()`.
- Alert title/message use `vocabularyEngine` and `SpeechEngineDisplay`.

### 12. `MeetingDetailViewModel` — engine from method id
- `currentTranscriptEngine` uses `TranscriptionMethod(id:).engine`.
- `shouldOfferReTranscribe` uses `isVocabularyCapable(target)`.
- Remove Fluid TODO placeholders in `reTranscribe(with:)`.

### 13. `OnboardingUI/ModelRowState` — Fluid targets
- `targetEngineState` returns `cohere`/`parakeet` download state.
- `transcriptionRowState` idle caption: `SpeechEngineDisplay.sizeLabel(target)`.
- `.preparing` → `.downloading(.indeterminate(status: "Preparing…"))`.
- Disk check: `hasEnoughDisk(for: target)`.

## Tests

- `SpeechEnginePolicyTests`: recommended by RAM, sheetOrder, vocabularyEngine, fallbackAfterDelete table.
- `SpeechEngineManagerTests`: cohere/parakeet readiness; target fallback when Apple unavailable → recommended; jobConfig/jobComponents for Fluid engines; effectiveCustomVocabulary by capability; download transitions including preparing; delete with fallback; pin conditions and idempotency; pin does NOT set chosenByUser; `showUpgradePrompt` conditions; `sttEngineChosenByUser` persistence; `writeSelectionChosen` sets the flag.
- `SpeechEngineRowBuilderTests`: Fluid row states, row order, preparing progress.
- `SpeechModelSheetViewModelTests`: generalized vocabulary guard, delete candidates.
- `ReTranscribeMenuBuilderTests`: four items, order, Fluid engine matching from method id.
- `SettingsVocabularyEngineTests`: alert for non-capable Fluid engines, vocabulary engine substitution.
- `MeetingDetailViewModel` re-transcribe: engine from method id, shouldOfferReTranscribe by capability.
- `OnboardingModelRowStateTests`: Fluid target captions, disk check, preparing state.
- `TranscriptionServiceEngineTests`: vocabulary per engine.
