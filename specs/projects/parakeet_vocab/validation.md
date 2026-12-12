# Validation: Parakeet Custom Vocabulary (all 16 STTLab meetings)

Method: `eval_method.md`. Tools: `sttlab fluid boost` (production pipeline on saved Ultra tokens), `extract.py`, `score.py --tiers-from-events`. Private data in `~/STTLabData/run1/h2h-vocab-prod/`.

## Vocabulary

Per-meeting: real effective vocabulary from the Biscotti store (attendee names, company names, uncommon calendar words; 3-19 terms per meeting) plus the 31-term global jargon list from the explore work. After deduplication: 32-48 terms per meeting. Exported with `sttlab vocab export --extra`.

The store-derived vocabulary contains some low-quality terms: 25 unique email addresses (across 13 meetings) and at least one HTML attribute name. These pass the 4-character letter/digit filter but are unlikely to appear in speech. See the backlog item on vocabulary extraction quality.

## Run

- **Production boost** (`--gate production`): 390 decisions (183 HIGH, 207 LOW) across 16 meetings.
- **Gate-off boost** (`--gate off`): 530 decisions (all HIGH) for the no-gate comparison. 140 candidates dropped by the production gate were extracted and judged separately.
- **Span alignment**: the production booster passes one synthetic token per `FluidWord` to the rescorer, so `RescoringResult.wordRange` indexes our word list by construction (the Phase 8 splice bug from fluid_v2 cannot recur this way). The Phase 4 parity check matched production and explore event positions on 2 meetings, and no judged swap showed signs of misplaced replacement. No per-run span-mismatch counter was recorded (deviation from functional spec §10.3 wording).

## Rescore time

### Debug build

| Meeting | Audio (min) | Rescore (s) | Windows |
|---------|-------------|-------------|---------|
| m01     | 32          | 25.0        | 72      |
| m02     | 31          | 36.3        | 72      |
| m03     | 34          | 33.9        | 82      |
| m04     | 31          | 34.3        | 74      |
| m05     | 33          | 30.2        | 77      |
| m06     | 31          | 33.3        | 74      |
| m07     | 38          | 37.7        | 92      |
| m08     | 29          | 41.9        | 67      |
| m09     | 148         | 89.0        | 264     |
| m10     | 66          | 61.0        | 148     |
| m11     | 51          | 41.9        | 116     |
| m12     | 55          | 66.9        | 131     |
| m13     | 50          | 20.4        | 75      |
| m14     | 55          | 57.0        | 129     |
| m15     | 59          | 51.0        | 138     |
| m16     | 51          | 37.5        | 111     |
| **Total** | **13.2 hr** | **697 s** | **1722** |

Average: 53 s/hr (debug).

### Release build (sample)

| Meeting | Audio (min) | Rescore (s) | Peak memory (MB) |
|---------|-------------|-------------|-------------------|
| m01     | 32          | 3.1         | 228               |
| m06     | 31          | 3.6         | 226               |
| m09     | 148         | 9.9         | 666               |
| m12     | 55          | 6.7         | 373               |

Release is roughly 8x faster than debug. Longest meeting (m09, 148 min) rescores in 9.9 s, well within the 60 s / 60 min threshold. Peak memory scales with audio length; a 2.5-hour meeting used 666 MB.

## Method table (production tiers vs no gate, all 530 swaps judged)

| Method | Replaced: fixBig | fixSmall | bothWrong | bothOK | dmgSmall | dmgBig | Shown (a/b): n | fixBig | dmgBig | Score |
|--------|-----------------|----------|-----------|--------|----------|--------|---------------|--------|--------|-------|
| **Production gate** | 49 | 121 | 0 | 0 | 0 | 13 | 207 | 62 | 62 | **+564.5** |
| No gate (all 530 HIGH) | 129 | 207 | 4 | 2 | 19 | 169 | 0 | 0 | 0 | -559.0 |

The gate turns a net-negative result (-559) into a strong positive (+564.5). Of the 530 candidates, the gate drops 140 (which score -857 if forced HIGH), moves 207 to LOW markers, and keeps 183 as HIGH replacements.

## Decision rules (eval_method.md section 8)

| Rule | Threshold | Measured | Result |
|------|-----------|----------|--------|
| 1. Total score > 0 | > 0 | +564.5 | PASS |
| 2. HIGH tier alone > 0 | > 0 | +406.0 | PASS |
| 3. HIGH big damage <= 10% | <= 10% | 7.1% (13/183) | PASS |
| 4. No term HIGH score < -20 | >= -20 | -40.0 (worst, by term text) | **FAIL** |
| 5. Judge agreement >= 85% | >= 85% | severity 98.8%, better 97.5% | PASS |

**Rule 4 fails.** One jargon term -- a compound brand name made of two common English words -- has 4 HIGH-tier swaps across 4 meetings, all judged `dmgBig` (HIGH score -40.0). It also has 8 LOW swaps (LOW score -6.0, total -46.0). The gate features (probability < 0.9, fit > 0, original frequency 0-1) cannot distinguish these false matches from real fixes, because the phonetics of the two common words genuinely match the brand name. All 4 HIGH swaps replaced correct baseline text (`baseline_error=none`, `said_term=no`).

Excluding this term, the remaining 35 terms score +610.5. No other term's HIGH score is below -18.0.

A rule that demotes all-common-word compounds to LOW was considered but not applied: in this data it would also demote several high-value compound terms that contribute significant positive score. That would be tuning on validation data, which the method prohibits without disclosure.

**Decision (user, 2026-12-11): ship as tuned; known limitation.** The compound-term risk is documented as a backlog item for a future guard tested on new judged data.

## Attendee-name results (store terms, separate from jargon)

14 swaps from 6 unique store terms.

| Tier | fixBig | fixSmall | dmgBig | Score |
|------|--------|----------|--------|-------|
| HIGH | 0 | 2 | 0 | +4.0 |
| LOW  | 1 | 4 | 7 | -2.0 |
| **Total** | **1** | **6** | **7** | **+2.0** |

Attendee names contribute a small positive score. The 7 LOW-tier big-damage events are false matches of common-word names; the LOW marker limits damage to -1 each. No HIGH big-damage from attendee names.

## Marker density (decisions per meeting)

| Meeting | Words | Decisions (H/L) |
|---------|-------|-----------------|
| m01     | 4665  | 13 (3/10)       |
| m02     | 6043  | 10 (4/6)        |
| m03     | 7991  | 12 (6/6)        |
| m04     | 6525  | 18 (9/9)        |
| m05     | 5039  | 24 (6/18)       |
| m06     | 6043  | 39 (23/16)      |
| m07     | 7062  | 34 (24/10)      |
| m08     | 5843  | 17 (7/10)       |
| m09     | 12576 | 30 (12/18)      |
| m10     | 11266 | 37 (17/20)      |
| m11     | 7616  | 20 (6/14)       |
| m12     | 11352 | 35 (19/16)      |
| m13     | 2099  | 0 (0/0)         |
| m14     | 11388 | 16 (10/6)       |
| m15     | 10293 | 46 (18/28)      |
| m16     | 5994  | 39 (19/20)      |

Average: 24 decisions per meeting (range 0-46). Average LOW markers: 13 per meeting (range 0-28).

## Judging

- 390 production-gated swaps, split into 3 batches of 130, judged by independent Sonnet sub-agents.
- 140 gate-dropped swaps (gate-off-only), judged by a separate Sonnet sub-agent.
- Second-judge overlap: 80 swaps from batch 0. Agreement on win/loss/tie:
  - Severity-derived (from `outcome()` in `score.py`): 79/80 = 98.8%.
  - Judges' `better` field: 78/80 = 97.5%.
- Both exceed the 85% target.

## Conclusion

Rules 1-3 and 5 pass. Rule 4 fails on one compound brand term (-40.0 HIGH score). The user decided to ship as tuned: the overall score is strong (+564.5), the limitation is structural (common-word compounds) and documented as a backlog item for a future guard. No tuning on validation data was applied.
