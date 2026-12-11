---
status: complete
---

# Phase 1: Word Builder Bare-Boundary Fix and Conformance Test

## Overview

Fix `FluidWordBuilder` to handle bare boundary tokens (Parakeet emits `" "` before digits, producing "about5" instead of "about 5"). Add a comprehensive doc comment that lists the documented differences from FluidAudio's `buildWordTimings`. Write a conformance test that runs both implementations on the same fixture and asserts boundary parity except for the documented differences.

## Steps

1. **Port the `pendingBoundary` fix** to `FluidWordBuilder.swift` from the explore branch (`scosman/parakeet_vocab_explore`, commit `8c17f26`). When `stripLeadingBoundary` leaves an empty string on a boundary token, set `pendingBoundary = true` so the next non-empty token starts a new word.

2. **Add a doc comment** to `FluidWordBuilder` listing the documented differences from FluidAudio's `buildWordTimings(from:)`:
   - `<unk>` is skipped (FluidAudio skips only `<blank>`, `<pad>`, and empty).
   - A new-word token that holds only punctuation is appended to the previous word (no punctuation-only words).
   - Word end = last speech piece's end, not trailing punctuation.
   - Probability = mean of speech-piece confidences, clamped [0.01, 1.0]; 1.0 when none reported.
   - Monotonic start and end times.

3. **Create `Fixtures/parakeet_token_patterns.json`**: a synthetic token-stream fixture with real Parakeet token shapes: bare `" "` + digits, decimals (`"."` + `"5"`), `" -"` (punctuation-only boundary), `" '"` (punctuation boundary), acronyms with dots (`"U"`, `"."`, `"S"`, `"."`), contractions, a leading punctuation token, and `<unk>`.

4. **Add FluidAudio dependency to `TranscriptionTests`** in `Package.swift`: `.product(name: "FluidAudio", package: "FluidAudio")`.

5. **Write `FluidWordBuilderConformanceTests.swift`**: load the fixture, run both `FluidWordBuilder.words(from:)` and FluidAudio's `buildWordTimings(from:)`, and assert that word boundaries match except for the documented differences.

6. **Add new test cases to `FluidWordBuilderTests.swift`**: bare boundary + digits, bare boundary + decimals, `" -"` and `" '"` as new-word tokens, and `<unk>` skipping.

## Tests

- `FluidWordBuilderTests.bareBoundaryBeforeDigits`: bare `" "` then `"5"` starts a new word "5", not "about5".
- `FluidWordBuilderTests.bareBoundaryBeforeDecimals`: `" "` then `"3"` then `"."` then `"5"` → "3.5" as a separate word.
- `FluidWordBuilderTests.dashPunctuationBoundaryAppendsToExisting`: `" -"` appends to previous word.
- `FluidWordBuilderTests.apostrophePunctuationBoundaryAppendsToExisting`: `" '"` appends to previous word.
- `FluidWordBuilderTests.unknownTokenSkipped`: `<unk>` is skipped.
- `FluidWordBuilderConformanceTests.boundariesMatchFluidAudio`: fixture-driven comparison of word boundaries between our builder and FluidAudio's `buildWordTimings`.
