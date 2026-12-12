---
status: complete
---

# Phase 5: Validation on All 16 STTLab Meetings

## Overview

Run the production vocabulary boosting pipeline on all 16 STTLab meetings with realistic per-meeting vocabularies (real store terms + 31-term jargon list), judge every swap with Sonnet sub-agents, score with the eval_method weights, apply the decision rules, and write `validation.md` (counts only).

## Steps

### 1. Extract the 31 jargon terms as a plain JSON array

The explore workspace has `vocab_global.json` as a dict `{mid: [terms]}`, but `vocab export --extra` expects a plain `[String]` array. Extract one meeting's term list.

### 2. Export per-meeting vocabulary

Run `sttlab vocab export --out <workspace>/vocab_full.json --extra <jargon_array.json>`. This opens the Biscotti store, assembles each meeting's real effective vocabulary (user terms, attendees, companies, uncommon calendar words), appends the jargon list, and deduplicates.

### 3. Run production boost on all 16 meetings

`sttlab fluid boost --from parakeet-ultra-v2 --tag-suffix +prod-vocab --vocab-json vocab_full.json --gate production`

### 4. Run gate-off boost on all 16 meetings

`sttlab fluid boost --from parakeet-ultra-v2 --tag-suffix +prod-vocab-off --vocab-json vocab_full.json --gate off`

### 5. Check diagnostics

Verify span alignment. The production booster passes one synthetic token per `FluidWord` to the rescorer, so `RescoringResult.wordRange` indexes our word list by construction (the Phase 8 splice bug from fluid_v2 cannot recur this way). Confirm with the Phase 4 parity check (production and explore event positions matched on 2 meetings) and inspect judged swaps for signs of misplaced replacement. No per-run span-mismatch counter was recorded (deviation from functional spec §10.3 wording).

### 6. Extract judge regions and batches

Production swaps: `extract.py --workspace <ws> --out <judging_dir> --vocab vocab_full.json --run prod=parakeet-ultra-v2+x-base:parakeet-ultra-v2+prod-vocab:parakeet --batch-size 118`

Gate-off-only swaps (the 140 candidates the production gate drops): `extract.py --workspace <ws> --out <off-only-dir> --vocab vocab_full.json --run off=parakeet-ultra-v2+x-base:parakeet-ultra-v2+prod-vocab-off:parakeet --batch-size 118`, then subtract the production keys to get the off-only regions.

The base tag `parakeet-ultra-v2+x-base` is the word list rebuilt from saved tokens without vocabulary (same `FluidWordBuilder` on the same tokens).

### 7. Judge all swaps with Sonnet sub-agents

Fill the judge prompt template with the glossary, spawn one Sonnet sub-agent per batch. A second judge on a random overlap of about 80 swaps for the agreement check.

### 8. Score

`score.py --tiers-from-events parakeet-ultra-v2+prod-vocab --gate-off-tag parakeet-ultra-v2+prod-vocab-off --workspace <ws> --dir <judging_dir> --base parakeet=parakeet-ultra-v2+x-base`

The no-gate score uses all 530 judged swaps (390 production + 140 gate-off-only, combined by region key).

### 9. Apply decision rules (eval_method.md section 8)

Check all five rules. If any fails, stop and report to the user.

### 10. Write `validation.md`

Counts only: method table, per-term counts (term index only, no text), attendee-name results, marker density, rescore time and peak memory per meeting.

## Decision

Rule 4 fails: one compound brand term scores -40.0 HIGH across 4 meetings. User decision (2026-12-11): ship as tuned; known limitation. The compound-term risk is documented as a backlog item for a future guard tested on new data.

## Tests

No new code or tests. This phase is a data-pipeline run + documentation.
