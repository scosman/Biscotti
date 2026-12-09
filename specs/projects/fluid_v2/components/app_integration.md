---
status: complete
---

# Component: App Integration (BiscottiKit, stage 6)

Built only after the lock. `{Name}`, `{Tech}`, `{Size}`, `{N}`, the vocabulary capability and the default are filled from the lock results (UI design §1). Until stage 6 the app never targets `.fluid`. Stages 1–5 change only the `.all` call sites (architecture §3.3).

## 1. Files Touched

| Module | File | Change |
|---|---|---|
| Transcription | `SpeechEngine.swift` | `.fluid` cases, `required(for:)` (stage 1) |
| Transcription | `FluidModel.swift` | `supportsCustomVocabulary` (false; true if stage 5 ships) |
| Transcription | `SpeechEngineLanguages.swift` (new) | language code lists per engine (§5) |
| Transcription | `TranscriberStatusMessage.swift` (new) | shared status strings (`preparingModel`) |
| TranscriptionService | `SpeechEngineManager.swift` | three engines (§2) |
| TranscriptionService | `SpeechEnginePolicies.swift` | recommended, vocabulary engine, delete fallback (§2.3) |
| TranscriptionService | `SpeechEngineDisplay.swift` (new) | names, technical line, size strings (§3) |
| TranscriptionService | `AppleSpeechProviding.swift` | `EngineDownloadState.preparing` |
| TranscriptionService | `TranscriptionService.swift` | `.required(for:)`, vocabulary by capability |
| AppCore | `AppCore.swift` | existing-user pin at launch (§2.4) |
| ModelManagementUI | `SpeechEngineRowBuilder.swift`, `SpeechModelSheetViewModel.swift`, `SpeechModelSheet.swift` | third row, generalized alerts, language help tags, locale line (§4) |
| ModelManagementUI | `LanguageListFormatter.swift` (new) | help tag text (§5) |
| OnboardingUI | `ModelRowState.swift` | per-engine size, disk, preparing (§6) |
| SettingsUI | `SettingsViewModel.swift`, `SettingsVocabularySection.swift` | "Requires {VocabEngine}" (§7) |
| MeetingDetailUI | `MeetingDetailViewModel.swift`, `ReTranscribeMenuBuilder.swift` | three items, engine from method id, vocabulary check by capability (§8) |
| App | licence notices | Parakeet / FluidAudio (architecture §2.4) |

## 2. `SpeechEngineManager` for Three Engines

### 2.1 State
- Add `public package(set) var fluid: EngineDownloadState = .notDownloaded`.
- Replace `hasEnoughDiskForWhisper: Bool` with `hasEnoughDisk: [SpeechEngine: Bool]` (whisper and fluid; apple is always true). The minimums: Whisper 750 MB (as today); Fluid `FluidModelCatalog.current.estimatedDownloadBytes`. Expose `func hasEnoughDisk(for: SpeechEngine) -> Bool`.
- `EngineDownloadState` gains `.preparing` (download done, warm-up running). Switches over it in the row builder and onboarding treat it like an indeterminate download, with the label "Preparing…".

### 2.2 Derived
```swift
public func isVocabularyCapable(_ e: SpeechEngine) -> Bool   // whisper: true; apple: false; fluid: FluidModelCatalog.current.supportsCustomVocabulary
public var target: SpeechEngine                               // selection, unless selection is .apple and Apple is unavailable → recommended
public func isReady(_ e: SpeechEngine) -> Bool                // + case .fluid: fluid == .downloaded
public var isAnyDownloadInFlight: Bool                        // + fluid (downloading or preparing)
public var summaryLabel: String                               // + .fluid: SpeechEngineDisplay.name(.fluid)
public func jobConfig() -> TranscriptionConfig                // + .fluid: .fluid()
public func jobComponents() -> Set<ModelComponent>            // .required(for: target)
public func effectiveCustomVocabulary(storedPreference: Bool) -> Bool   // storedPreference && isVocabularyCapable(target)
public var vocabularyEngine: SpeechEngine                     // SpeechEnginePolicy.vocabularyEngine(recommended:capable:)
```
- When Apple is selected but unavailable, the target falls back to `recommended` (today: Whisper). This is the same behaviour while Whisper is recommended.

### 2.3 Policies (pure, `SpeechEnginePolicies.swift`)
```swift
public enum SpeechEnginePolicy {
    public static let recommended: SpeechEngine = .whisper    // set to .fluid at stage 6 only if the lock passes (functional spec §7.5)
    public static let sheetOrder: [SpeechEngine] = [.fluid, .whisper, .apple]   // UI design §2.5
    public static func vocabularyEngine(recommended: SpeechEngine, capable: (SpeechEngine) -> Bool) -> SpeechEngine
        // recommended if capable, else .whisper
    public static func fallbackAfterDelete(deleted: SpeechEngine, recommended: SpeechEngine,
                                           isReady: (SpeechEngine) -> Bool) -> SpeechEngine?
        // recommended if != deleted and ready; else first ready in sheetOrder that isn't deleted; else nil (stay)
}
```

### 2.4 Actions
- `download(_:)`: `.fluid` guards `hasEnoughDisk(for: .fluid)`, writes the selection, then `downloadFluidModel()`:
  - `fluid = .downloading(fraction: nil)`;
  - `transcriber.ensureModelsDownloaded([.fluid], status:)`, where the status closure sets `fluid = .preparing` when the message equals `TranscriberStatusMessage.preparingModel`;
  - `.downloaded` / `.notDownloaded` (cancel) / `.failed(message)`;
  - `transcriber.shutdown()`.
- `deleteWhisper()` is replaced by `delete(_ engine: SpeechEngine)` (whisper or fluid; apple has no delete). It runs the same guards and file delete, then, if the deleted engine was the target, `fallbackAfterDelete`. A non-nil result is written as the selection; nil leaves the selection (the row shows Download).
- `refresh()`: `fluid` from `transcriber.modelsPresent([.fluid])` (unless in flight), plus the disk map.
- **Existing-user pin** (functional spec §7.5, Apple §4.4 rule brought back): `func pinExistingUserIfNeeded(onboardingComplete: Bool)`. If `SpeechEnginePolicy.recommended != .whisper`, `selection == nil`, `onboardingComplete`, and `isReady(.whisper)`, write `.whisper`. `AppCore` calls it right after `speechEngines.refresh()` at launch. It's idempotent, because writing a selection makes it a no-op afterwards. New users never hit it: onboarding calls `persistTargetIfUnset()`, which writes Fluid.

## 3. `SpeechEngineDisplay` (copy constants)

```swift
public enum SpeechEngineDisplay {
    public static func name(_ e: SpeechEngine) -> String          // "Whisper", "Apple Speech", "{Name}"
    public static func technicalLine(_ e: SpeechEngine) -> String // "Whisper V3 Turbo · 626 MB", "{Tech} · {Size}"
    public static func sizeLabel(_ e: SpeechEngine) -> String?    // "626 MB", "{Size}", nil for Apple
    public static func deleteFreesLabel(_ e: SpeechEngine) -> String?
}
```
The Fluid values are set at the lock from the measured download. Whisper's existing literals ("626 MB" in the sheet, Settings and onboarding) move here so every view reads one place.

## 4. Speech to Text Model Sheet

### 4.1 Rows (`SpeechEngineRowBuilder`)
- `SpeechEngineSnapshot` gains `fluid: EngineDownloadState`, `hasEnoughDisk: [SpeechEngine: Bool]`, `vocabularyCapable: Set<SpeechEngine>`, `languages: [SpeechEngine: LanguageTraitInput]` (§5).
- `rows(_:)` returns rows in `SpeechEnginePolicy.sheetOrder`.
- `fluidRow` mirrors `whisperRow`: the same selection/progress/action logic, with Fluid's state and disk flag. `.preparing` maps to `Progress.indeterminate` with label "Preparing…" (new `Progress.preparing` case, rendered like indeterminate with that label).
- Traits per UI design §2.2–2.3. `Trait` gains `help: String?`, rendered with `.help(_:)` on the whole trait, and the locale picker flag is removed from the grid (UI design §2.7: the pop-up moves to its own "Language:" line under the Apple row, shown only when Apple is available).

### 4.2 Alerts (`SpeechModelSheetViewModel`)
- `pendingAppleAction` becomes `pendingAction: (engine: SpeechEngine, kind: .choose | .download)?`. The vocabulary guard applies to **any** non-vocabulary-capable engine while effective vocabulary is on (UI design §2.4). The alert text substitutes `SpeechEngineDisplay.name`.
- `showDeleteWhisper` becomes `deleteCandidate: SpeechEngine?`. `deleteMessage` uses `deleteFreesLabel(engine)` and adds "Custom vocabulary turns off until you switch to a model that supports it." when `vocabularyStoredOn`, the deleted engine is the target, and `fallbackAfterDelete` returns a non-vocabulary-capable engine (UI design §2.6).
- Description text: "All run entirely on your Mac." (UI design §2.1).

## 5. Language Help Tags

### 5.1 Data (`SpeechEngineLanguages`, Transcription)
```swift
public enum SpeechEngineLanguages {
    public static var whisper: [String]   // ISO 639-1 codes from WhisperKit's language table (99)
    public static var fluid: [String]     // FluidModelCatalog.current.languages
}
```
Apple languages come from `SpeechEngineManager.appleLocales`, reduced to distinct language codes. `LanguageTraitInput { codes: [String], mode: .auto | .manual(defaultCode: String) | .unavailable }`.

### 5.2 Formatting (`LanguageListFormatter`, ModelManagementUI, pure)
```swift
enum LanguageListFormatter {
    static let priority: [String] = ["en","es","fr","de","pt","it","zh","ja","ko","ru","ar","hi","nl","pl","tr","sv","uk","vi","id","cs"]
    static let speakerRank: [String]   // remaining languages by total speakers (Ethnologue), fixed table
    static func traitText(_ input: LanguageTraitInput) -> String     // "25 languages, auto-detection" / "N languages, manual selection" / "Manual selection"
    static func helpText(_ input: LanguageTraitInput, displayLocale: Locale = .current) -> String
}
```
Rules (UI design §2.7):
- **Popularity order:** the priority list, then `speakerRank`, then the rest alphabetically. For Apple, the default language goes first, with " (default)".
- **> 16 languages:** "{intro} {count} languages including {first 10 by popularity}.\n\nAll languages: {all, alphabetical by localized name}."
- **≤ 16 languages:** "{intro} {count} languages: {all by popularity}."
- Lists join with ", " and the last two with " and " (no comma before "and").
- Intro: "Automatic language detection for" (auto) or "You must select a language." (Apple). Unavailable: "Apple Speech requires macOS 26 or later."
- Names come from `displayLocale.localizedString(forLanguageCode:)`, which gives language names only.

Unit tests: both list forms, the boundary at 16/17, Apple default ordering and marking, the "and" join for 2 and 3 items, unranked languages, unavailable.

## 6. Onboarding (`ModelRowState`)

- `downloadState` switch gains `.fluid`.
- `sizeCaption = SpeechEngineDisplay.sizeLabel(target)` ("System download" for Apple stays).
- Disk check: `hasEnoughDisk(for: target)`.
- `.preparing` shows the indeterminate bar with "Preparing…" (UI design §4).
- `persistTargetIfUnset()` is unchanged; it now writes `.fluid` for new users if Fluid is recommended.

## 7. Settings

- `requestCustomVocabularyEnabled`: show the alert when `enabled && !isVocabularyCapable(target)` (was `target == .apple`).
- `showRequiresWhisperAlert` becomes `showRequiresVocabularyEngineAlert`. Title "Requires {VocabEngine}", button "Switch to {VocabEngine}", and the message per UI design §3.2, using `vocabularyEngine`, `SpeechEngineDisplay.name/sizeLabel`, and the list of capable engine names.
- `switchToWhisperForVocabulary` becomes `switchToVocabularyEngine()`: choose or download `vocabularyEngine`.
- `SettingsVocabularySection` reads the generalized strings.

## 8. Meeting Detail

- `currentTranscriptEngine` = `TranscriptionMethod(id: newest.methodId).engine`. This removes the duplicated prefix check; unknown ids still map to Whisper.
- `ReTranscribeMenuBuilder.items` takes `[SpeechEngine: EngineDownloadState]`, `appleAvailability` and `currentEngine`, and returns items in `sheetOrder` (UI design §5), with the same enabled/disabled reasons. `.preparing` reads "(downloading…)".
- `reTranscribe(with:)`: `.fluid` → `.fluid()`.
- `shouldOfferReTranscribe`: `guard core.speechEngines.isVocabularyCapable(core.speechEngines.target)`.

## 9. `TranscriptionService`

- `executeJob`: components = `.required(for: config.engine)` for overrides; `engines.jobComponents()` otherwise.
- Vocabulary: `[]` unless `engines.isVocabularyCapable(config.engine)` (was `config.engine == .apple ? [] : …`).
- `ensureModelsReady(status:)` and `modelsArePresent()` use `.required(for: engines?.target ?? .whisper)`.

## 10. Tests (BiscottiKit, CI)

| Suite | Cases |
|---|---|
| `SpeechEngineManagerTests` (extended) | fluid readiness; target fallback when Apple unavailable → recommended; `jobConfig`/`jobComponents` for fluid; `effectiveCustomVocabulary` by capability; download success/fail/cancel/preparing transitions (fake `Transcribing` emitting the preparing status); delete with each fallback branch; pin: each of the four conditions false → no write, all true → `.whisper`, second call no-op |
| `SpeechEnginePolicyTests` | `vocabularyEngine`, `fallbackAfterDelete` table |
| `SpeechEngineRowBuilderTests` (extended) | UI design §6 checklist: Fluid row × state × target × recommended × boosting × disk; row order; help text attached |
| `LanguageListFormatterTests` | §5.2 |
| `ModelRowStateTests` (extended) | fluid target captions, disk, preparing |
| `SettingsViewModel` vocabulary tests (extended) | alert shown for apple and non-capable fluid; vocabulary engine substitution; switch action |
| `ReTranscribeMenuBuilderTests` (extended) | three items, order, reasons, current marker from method id |
| `TranscriptionService` tests (extended) | components and vocabulary per engine |
