---
status: complete
---

# UI Design: Fluid v2

Behaviour: `functional_spec.md` §7. Base design: `../apple_speech_engine/ui_design.md`. Everything there stays unless this doc changes it. **No new components, tokens or layouts.** Each Fluid model (Cohere Nano and Parakeet Ultra) is a new instance of each existing pattern — four engines total. Code values win over this doc where they already exist (`SpeechEngineRowBuilder`, `SpeechModelSheet`, `SettingsVocabularySection`, onboarding `ModelDownloadRow`).

UI integration happens only after the model lock (functional spec §9, stage 6). Model-specific values are written as `{placeholders}` and filled in from the lock results. Parakeet and Cohere examples are given for each.

## 1. Placeholders

| Placeholder | Meaning | Parakeet example | Cohere Nano example |
|---|---|---|---|
| `{Name}` | Display name everywhere (sheet, Settings, onboarding, Re-transcribe, alerts) | Parakeet | Cohere Nano |
| `{Tech}` | Technical model name for the footer line | Parakeet TDT 0.6B | Cohere Transcribe 2.0 Nano |
| `{Size}` | Total download size of the Fluid component, rounded to 10 MB. One number, no breakdown (it includes the boosting model once that ships). | 630 MB | 510 MB |
| `{N}` | Speed vs Whisper from the test (median real-time factor ratio, rounded to a whole number) | e.g. 20 | e.g. 5 |
| `{LangCount}` | Number of languages the model covers (§2.7) | 25 | 14 |

`{Name}` never includes "FluidAudio" or a version number.

## 2. Speech to Text Model Sheet

### 2.1 Chrome changes
| Item | Today | New |
|---|---|---|
| Description | "Choose the model used to transcribe your meetings. Both run entirely on your Mac." | "Choose the model used to transcribe your meetings. All run entirely on your Mac." |
| Rows | Apple Speech, Whisper | **Cohere Nano, Parakeet Ultra, Apple Speech, Whisper** (fixed order, §2.5) |
| Width | 520 | 520 (unchanged) |

The sheet grows by two rows (about 260 pt). It still fits on a 13" laptop without scrolling. If it doesn't fit (small display, large text), the rows scroll inside the sheet while the header and Done stay fixed. That scroll behaviour is the only layout addition.

### 2.2 Cohere Nano and Parakeet Ultra rows

Each Fluid model gets its own row. Same row anatomy as the other two (Apple UI design §2.1): badge, name line + selection control, 2×2 trait grid, progress/failure, footer line. The table below uses `{Name}` as a placeholder for either model's display name.

| Element | Content |
|---|---|
| Badge | "Recommended" when it is the recommended engine (functional spec §8.6) |
| Name | `{Name}` |
| Traits (left→right, top→bottom) | ✓ "Most accurate"* · ✓ "{N}× faster" · ✓ "{LangCount} languages, auto-detection" + help tag (§2.7) · – "No custom vocabulary" ~~(✓ "Custom vocabulary" once boosting ships, functional spec §6.2)~~ *Vocabulary boosting gate failed 2026-12-10; Ultra ships without custom vocabulary. See `results/vocabulary.md`.* |
| Technical line | "{Tech} · {Size}" |
| Progress | Determinate bar + "Downloading… N%" when the engine reports a fraction; indeterminate + "Downloading…" otherwise (functional spec §4.5) |
| Failure | "Download failed: {message}" + **Retry** (existing) |
| Insufficient disk | Existing warning chip; Download disabled |
| Primary action | Not downloaded → **Download**; downloading → none; failed → **Retry**; downloaded → **Delete** (disabled while a job is running) |
| Availability | Every supported macOS version. No unavailable state. |

\* "Most accurate" appears only if the test shows the locked model beats Whisper on both WER and mistakes that matter. Otherwise this trait slot uses the model's best measured strength, chosen at the lock (for example "Strong with background voices").

### 2.3 Trait copy across four engines

With four engines, relative claims must stay true. Speed is always stated relative to Whisper, the slowest engine:

| Engine | Today | New |
|---|---|---|
| Whisper | ✓ "Better with jargon & rare words" · ✓ "Any of 100 languages" · ✓ "Custom vocabulary" · – "5× slower" | ✓ "High accuracy" · – "Slowest -- 15x" · ✓ "99 languages, auto-detection" + help tag · ✓ "Custom vocabulary" |
| Apple Speech | ✓ "5× faster" · ✓ "Built in, no download" · – "1 language" + locale pop-up · – "No custom vocabulary" | ✓ "Good accuracy" · ✓ "Fast -- 65x" · – "{N} languages, manual selection" + help tag · ✓ "Built in, no download" / "Built into macOS". Locale pop-up below the grid (§2.7). Traits hidden when unavailable. |
| {Name} | — | §2.2 |

`{Whisper strength}`: keep "Better with jargon & rare words" only if the test still shows Whisper ahead of the locked model on technical terms. Otherwise use "Most mature" (it has the longest track record in Biscotti). Chosen at the lock.

### 2.4 Sheet alerts (generalized)

| Trigger | Title | Message | Buttons |
|---|---|---|---|
| Choose Model / Download on an engine **without** vocabulary support while effective custom vocabulary is on | Turn Off Custom Vocabulary? | "{Engine} doesn't support custom vocabulary. You need to disable it to switch models." (`{Engine}` = "Apple Speech" or `{Name}`) | **Cancel** · **Turn Off and Switch** (default) |
| {Name} Delete | Delete {Name}? | "This frees about {Size}. You can download it again anytime." + vocabulary sentence (§2.6) when it applies | **Delete** (destructive) · Cancel |
| Whisper Delete | Delete Whisper? | Unchanged, except the vocabulary sentence follows §2.6 | unchanged |

The `confirmationDialog` and `.alert` mechanics are unchanged.

### 2.5 Row order

Fixed: **Cohere Nano, Parakeet Ultra, Whisper, Apple Speech**, on every macOS version.
- The two Fluid models are first because they are the new engines and the intended defaults.
- Apple Speech is last: it is opt-in (macOS 26+ only) and manual-language-selection.
- The Recommended badge marks the default wherever it sits. The order never moves with the selection, so rows don't jump when the user changes models.

### 2.6 Delete fallback and its sentence

When the target is deleted, the target moves (functional spec §7.4): to the recommended engine if it is ready, else to another ready engine in row order, else it stays (and shows Download). If that move turns effective custom vocabulary off, the delete dialog adds:

> "Custom vocabulary turns off until you switch to a model that supports it."

This replaces today's "…until you switch back to Whisper." (which is wrong once there are four engines).

### 2.7 Language trait and help tag (all four engines)

Every row's language trait follows one pattern, so users can compare coverage at a glance:

| Engine | Trait text | Pro/tradeoff |
|---|---|---|
| {Name} | "{LangCount} languages, auto-detection" | ✓ pro |
| Whisper | "99 languages, auto-detection" | ✓ pro |
| Apple Speech | "{N} languages, manual selection" | – tradeoff |

**Help tag text.** For more than **16** languages: two paragraphs separated by a blank line, the top languages by popularity first, then the full list alphabetically. For 16 or fewer: one list in popularity order (see *Short lists* below).

Auto-detection engines ({Name}, Whisper):
```
Automatic language detection for {count} languages including {common}.

All languages: {all}.
```
Apple Speech:
```
You must select a language. {count} languages including {common}.

All languages: {all}.
```
Example (Whisper): "Automatic language detection for 99 languages including English, Spanish, French, German, Portuguese, Italian, Chinese, Japanese, Korean and Russian.\n\nAll languages: Afrikaans, Albanian, Amharic, …, Yoruba."

- **Popularity order** (one rule for every engine, so the sentences are comparable; skewed to our mostly European user base): first the fixed priority list, in order: English, Spanish, French, German, Portuguese, Italian, Chinese, Japanese, Korean, Russian, Arabic, Hindi, Dutch, Polish, Turkish, Swedish, Ukrainian, Vietnamese, Indonesian, Czech. Then the remaining languages by total speakers (L1 + L2, a fixed table in code taken from Ethnologue). A language in neither goes last, alphabetically.
- **`{common}`:** the engine's first **10** languages in popularity order. The last two are joined with " and " (no comma before "and").
- **Apple:** the user's current language (the saved Apple locale's language, Apple spec §6.2) is moved to the front of `{common}` and marked "(default)", e.g. "…including English (default), Spanish, …".
- **`{all}`** (more than 16 languages only): every supported language, alphabetical by localized display name, comma-separated, ending with a period. Language names only (no regions), in the user's UI language. Includes the languages already named in `{common}`.
- **Short lists:** if the engine supports **16 or fewer** languages, the help tag is one paragraph listing every language in **popularity order** (not alphabetical; 16 names are readable as is): "Automatic language detection for {count} languages: {list}." / Apple: "You must select a language. {count} languages: {list}." (no "including", no second paragraph; last two joined with " and "). For Apple the current language still goes first, marked "(default)". Example (Cohere, 14): "Automatic language detection for 14 languages: English, Spanish, French, German, Portuguese, Italian, Chinese, Japanese, Korean, Arabic, Dutch, Polish, Vietnamese and Greek."
- **Help tag** = the standard macOS tooltip (HIG "Offering help", SwiftUI `.help(_:)`), already used in the app (for example "Copy to Clipboard"). It is attached to the whole trait (marker and text). No icon, button or other new affordance; the trait looks the same as the others until hovered. macOS wraps long help tags; the full 99-language list for Whisper is intended (user decision).
- **Sources:** {Name} uses a fixed list per model (the model card's language list, kept with the method id in code). Whisper uses WhisperKit's language table (99; Cantonese `yue` removed because Whisper outputs `zh` for Cantonese). Apple uses the runtime supported locales, reduced to distinct languages; `{N}` is that count.
- **Apple unavailable** (macOS 15 or `isAvailable` false): the trait shows "Manual selection" with no count, since the runtime list can't be read. Help tag: "Apple Speech requires macOS 26 or later." Traits are hidden when unavailable (the trait grid renders nothing); the row itself is not dimmed.
- **Apple locale pop-up moves out of the grid.** "30 languages, manual selection" plus a pop-up doesn't fit in one grid cell at 520 pt width. The pop-up moves to its own line directly below the trait grid: "Language:" (`metadataFont`, `secondaryText`) + the existing `Picker` (`.menu`, `.small`). It shows only when Apple is available. Behaviour is unchanged.

## 3. Settings

### 3.1 AI Enhancements → Speech to Text Model row
Unchanged layout. `summaryLabel` gains `{Name}` (shown as-is, for example "Parakeet").

### 3.2 Custom Vocabulary
The toggle still shows effective custom vocabulary. The alert for turning it on while the target can't use vocabulary is generalized. `{VocabEngine}` = the recommended vocabulary-capable engine: `{Name}` if boosting has shipped and `{Name}` is recommended, else Whisper.

| Title | Message | Buttons |
|---|---|---|
| Requires {VocabEngine} | "Custom vocabulary works with {list}. Switching downloads {VocabEngine} ({size}) and uses it for new transcripts." *(already downloaded: "Custom vocabulary works with {list}. Switching uses {VocabEngine} for new transcripts.")* | **Cancel** · **Switch to {VocabEngine}** (default) |

`{list}`: "Whisper" before boosting ships; "{Name} and Whisper" after. Before boosting ships, this alert is today's alert word for word, except the title changes from "Requires Whisper Transcription" to "Requires Whisper". The title change is optional; keep today's title if you prefer.

## 4. Onboarding → Download Local AI Models

The card, rows, footer and `RecommendationLine` are unchanged. The Transcription row's model line reads "Model: {Name}" when {Name} is the target.

Trailing control for a {Name} target:

| State | Control |
|---|---|
| Not downloaded | Download pill + caption "{Size}" |
| Downloading | Determinate bar + "Downloading… N%" (or indeterminate + stage text, per §2.2) |
| Preparing (first-load compile, §4.1 below) | Indeterminate bar + "Preparing…" |
| Ready | `GrantedTag("READY")` |
| Failed / insufficient disk | Existing states |

### 4.1 Paying the first-load compile during onboarding
The Neural Engine compiles the model the first time it loads (tens of seconds; about 27 s for an Ultra fine-tune on an M1 Max). Without help, that cost lands on the user's first meeting, after they've waited for it to end. **Proposal:** right after the download finishes (in onboarding or the sheet), the engine loads the model once in the XPC service to trigger and cache the compile. The row shows "Preparing…" while that runs. If the warm-up fails, the row still goes to READY, and the job compiles as it would without warm-up. Adopted (architecture A6). Whether Core ML's compile cache survives across XPC processes is measured in the test phase. If it doesn't, the warm-up is dropped, and the first job absorbs the compile under the existing "Transcribing…" status (there's no job-level "Preparing…" stage; architecture A8).

## 5. Meeting Detail → Re-transcribe Submenu

Four items, in sheet order:

```
Re-transcribe ▸ │ Cohere Nano (current transcription)
                │ Parakeet Ultra
                │ Apple Speech (requires macOS 26)     ← disabled on macOS 15
                │ Whisper
```

- Each Fluid model's item text follows the existing rules: "{Name}", "{Name} (current transcription)", "{Name} (not downloaded)", "{Name} (downloading…)", "{Name} (download failed)".
- **This reorders Apple and Whisper** (today: Apple, then Whisper) to match the sheet.

## 7. Rough Notes (2026-12-09) — Not a Design

These notes record the user's rough pitch after the Phase 5 results. **The existing UI design (§§1–6) wins over these notes wherever they conflict.** The UI is built without a pre-build review (user decision 2026-12-09, autonomous run); the current code is the main guide; every UI decision is logged for the user's review at the Phase 11 stop.

### 7.1 Model-choice sheet pitches (four rows)

- **Cohere Nano:** recommended for 16 GB+ Macs. Pitched as the most accurate model, fast (about 50x real time), no custom vocabulary, {N} languages, {N} MB download.
- **Parakeet Ultra:** recommended for Macs with less than 16 GB RAM. Pitched as very accurate, extremely fast (about 250x real time), {N} languages, ~~custom vocabulary~~ no custom vocabulary (gate failed 2026-12-10, `results/vocabulary.md`), {N} MB download.
- **Apple Speech:** never recommended. Pitched as mid accuracy, fast (about 60x real time, unconfirmed), zero download, one language at a time, no custom vocabulary.
- **Whisper:** never recommended (the "long-tail language" pick). Pitched as high accuracy, slowest (15x real time), 99 languages, custom vocabulary.

Measured context (for reference only, not for display): Cohere about 70--75x with word timestamps after the FluidAudio strided-copy fix; Ultra about 268x; Whisper about 15x.

### 7.2 Sidebar upgrade prompt

~~For every user who has Whisper only by default (never chose it intentionally). Copy like "Upgrade to a more accurate model" (the final copy is designed in Phase 10). **No dismiss action** on the prompt. Clicking the prompt sets `sttEngineChosenByUser = true` and opens Settings → the model-choice sheet. The prompt shows when: selected engine is Whisper **and** `sttEngineChosenByUser == false`.~~ *Superseded 2026-12-10 by the generation rule.*

**Generation rule (implemented 2026-12-10).** The prompt shows when `sttEngineChosenInGeneration < currentModelGeneration` for **any** engine (not only Whisper). Text: "New models available". Stamped to `currentModelGeneration` when the model sheet opens (`onAppear`) or when onboarding's model-download step completes. App-made writes do not stamp. **No dismiss action.** Clicking opens Settings and the model-choice sheet. Apple users see no prompt. New users get the RAM-appropriate Fluid engine by default, so no prompt. ~~A Whisper user with custom vocabulary can still upgrade to Parakeet Ultra (which supports vocabulary).~~ *Ultra no longer supports vocabulary (gate failed 2026-12-10). A Whisper user with custom vocabulary who upgrades to Ultra loses vocabulary support; the existing "Turn Off Custom Vocabulary?" alert covers this.* See `functional_spec.md` §8.6 item 4 for the full rules.

**Sidebar prompt reverted to small size (2026-12-11).** The sidebar "New models available" row returns to its original small style (metaText font, spacingXS vertical padding, no explicit icon font size) now that the welcome alert carries the prominent upgrade copy.

### 7.3 Welcome alert (added 2026-12-11)

A native SwiftUI `.alert()` shown on the first main-window appearance after launch when the user has not yet seen the current model generation. Condition: `sttGenerationWelcomeShown < currentModelGeneration` AND `sttEngineChosenInGeneration < currentModelGeneration`. macOS renders the native alert with the app icon at the top, a bold title, body text, and standard buttons:

- **Title (bold):** "More accurate, faster transcription"
- **Body:** "New models make half the errors, or run up to 16× faster."
- **Primary button:** "See New Models" -- navigates to Settings and opens the Speech to Text Model sheet (same action as the sidebar upgrade prompt).
- **Secondary button:** "Not Now" (cancel role) -- closes the alert.

Both buttons dismiss the alert. The `sttGenerationWelcomeShown` setting is stamped to `currentModelGeneration` when the alert is presented (not on button tap), so it shows at most once per generation regardless of how the user dismisses it. New users never see it because onboarding stamps `sttEngineChosenInGeneration = currentModelGeneration`.

---

## 8. States Checklist (for tests)

- **Sheet Cohere Nano and Parakeet Ultra rows (each):** {not downloaded, downloading(fraction/nil), preparing, failed, ready} × {target, not target} × {recommended, not} × {boosting shipped, not (Parakeet only)}, plus insufficient disk.
- **Whisper row:** new traits ("Slowest", `{Whisper strength}`).
- **Language trait + help tag:** each engine; popularity order (priority list, then speaker count, then alphabetical); `{common}` = top 10, "and" join; Apple's current language moved first with "(default)"; `{all}` alphabetical (> 16 only); short list (≤ 16) single paragraph in popularity order; Apple unavailable (no count); Apple locale pop-up on its own line only when available.
- **Delete fallback:** delete {Name} or Whisper while target, with each combination of other engines ready, recommended and vocabulary-capable, and with vocabulary on or off (sentence shown or not).
- **Vocabulary alerts:** "Turn Off Custom Vocabulary?" for Apple and for {Name} (before boosting); "Requires {VocabEngine}" before and after boosting, downloaded or not.
- **Onboarding:** each {Name} target state in §4.
- **Re-transcribe:** four items × {ready, not downloaded, downloading, failed} plus Apple's OS states; current marker on each engine; empty method id → Whisper.
