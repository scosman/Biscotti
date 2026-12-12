# Cohere Transcript Mode: Verbatim vs Clean

Comparison of Cohere Transcribe 2.0 Nano in verbatim (default) and clean mode on 3 STTLab meetings (same model revision `98f452ae`). Clean mode removes fillers, stutters, false starts and some discourse markers.

## Word counts

| Meeting | Speakers | Audio | Verbatim words | Clean words | Removed | % removed |
|---------|----------|-------|---------------|-------------|---------|-----------|
| m01     | 2        | 32 min | 4,685         | 4,512       | 173     | 3.7%      |
| m03     | 3        | 34 min | 8,049         | 7,679       | 370     | 4.6%      |
| m09     | 10       | 154 min | 12,764        | 11,868      | 896     | 7.0%      |

## Removal breakdown (automated diff)

| Category | m01 | m03 | m09 |
|----------|-----|-----|-----|
| um/uh/hmm (pure filler) | 61 | 113 | 389 |
| "you know" pairs | ~35 | ~80 | ~75 |
| "I mean" pairs | ~12 | ~10 | ~12 |
| Stutter dedup | ~7 | ~17 | ~46 |
| Other (false starts, hedges, discourse markers) | ~58 | ~150 | ~374 |
| **Total removed** | **173** | **370** | **896** |

## LLM analysis summary (3 Sonnet judges, one per meeting)

- **Filler removal:** 100% of um/uh/hmm removed in all 3 meetings. No fillers remain in clean mode.
- **Discourse markers:** "you know", "I mean", "I guess", "kind of", "sort of" removed. Severity: low (hedges/uncertainty markers, meaning clear without them).
- **False starts and stutters:** repeated words from false starts/stutters are deduplicated to a single occurrence. Severity: none.
- **Real content dropped (LLM pass):** The automated LLM judges found no dropped clauses. A small number of medium-severity removals: hedges like "I guess" that signal speaker uncertainty (the sentence reads fine without them, but the nuance of tentativeness is lost). See "Deeper check" below for a word-level follow-up.
- **Readability:** Clean mode is noticeably easier to read, especially in m09 (10 speakers, frequent fillers). Sentences flow more naturally.
- **Names/numbers/decisions:** No instances of altered or dropped names, numbers, or decisions in any of the 3 meetings.

## Outcome

The app default stays **verbatim**. Clean mode is a viable alternative (more readable, no dropped clauses), but verbatim preserves speaker hesitation patterns that an LLM summarizer can interpret. A future user preference could expose both modes.

The `--transcript-mode verbatim|clean` override is available in `sttlab fluid run` for future comparisons.

## Deeper check (2026-12-11)

Word-level alignment of the same 3 meetings found no dropped clauses, but 39 word substitutions (clean is a separate decode, so part of this is decode variance):

| Meeting | Substitutions | High severity | Medium severity |
|---------|--------------|---------------|-----------------|
| m01     | 5            | —             | —               |
| m03     | 4            | —             | —               |
| m09     | 30           | 6             | 10              |

Most high/medium substitutions are in noisy audio in m09. Some substitutions favour clean (clean correct where verbatim was wrong).

---

**Decision (user, 2026-12-11):** app default switched to **clean**. The catalog entry now sets `cohereTranscriptMode: "clean"`. STTLab `--transcript-mode verbatim` still overrides to verbatim for comparison runs. To be reconsidered after the full private report.
