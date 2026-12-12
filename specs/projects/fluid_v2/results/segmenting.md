# Segment Tuning Results (Phase 5, A7)

## Summary

`FluidSegmenter.Parameters.tuned` values kept at 3.0 / 8.0 / 30.0 s (pauseSplitSeconds / sentenceSplitMinSeconds / maxSegmentSeconds). The values were tuned on Cohere Nano (`cohere-nano-v1` run, the current quality leader) at user request, not on Ultra / v3 as `sttlab_fluid.md` §6 originally planned. The reference transcript is MAI-Transcribe 2.5 (the current `home/reference` in the run 1 workspace; it replaced MAI-Transcribe 2 for Phase 5). Whisper is a separate row: Biscotti's current production engine, also compared against the reference.

## Method

Tool: `sttlab analyze prep` then `analyze final` (unjudged) with `--segment-params` for six parameter sets across all 16 meetings. The CLI has no meeting filter, so every set ran over the full corpus. Outputs went to `~/STTLabData/run1/segtune-cohere/<set>/` (outside the repo).

Four focus meetings were inspected separately: m01 (32 min, 2 speakers), m04 (31 min, 6 speakers), m10 (66 min, 4 speakers), m09 (69 min, 10 speakers). They showed the same pattern as the totals. m09 has no reference speaker agreement (no reference transcript with speaker labels).

## Results (all 16 meetings)

| Set (pause / sentence / max) | Segments | Median of per-meeting p90 length | Longest | Speaker turns | Speaker word agreement vs reference | vs Whisper |
|---|---|---|---|---|---|---|
| 2 / 5 / 20 s | 18,183 | 3.7 s | 16.0 s | 2,553 | 99.24% | 97.98% |
| 3 / 5 / 20 s | 18,231 | 3.7 s | 16.0 s | 2,553 | 99.26% | 97.99% |
| 2 / 8 / 30 s | 17,808 | 3.7 s | 16.0 s | 2,542 | 99.17% | 97.96% |
| **3 / 8 / 30 s (kept)** | **17,876** | **3.7 s** | **16.0 s** | **2,544** | **99.20%** | **97.99%** |
| 5 / 12 / 30 s | 17,571 | 3.8 s | 17.3 s | 2,534 | 99.15% | 97.95% |
| 3 / 12 / 40 s | 17,534 | 3.8 s | 17.3 s | 2,530 | 99.15% | 97.94% |
| Whisper (baseline) | 15,640 | 4.5 s | 20.9 s | 2,267 | 98.24% | -- |

"vs reference" = share of matched words where the Cohere speaker label agrees with the reference transcript's label. "vs Whisper" = the same comparison against Whisper's speaker labels.

Median segment length is about 1.0--1.3 s for every Fluid set (Whisper about 1.4 s). Median word count is about 5.

## Why the parameters have little effect

SpeakerKit `addSpeakerInfo` with the `.subsegment` strategy (default `betweenWordThreshold: 0.15` s, argmax-oss-swift `Sources/SpeakerKit/SpeakerInfo.swift`) runs after `FluidSegmenter` and splits segments again at every word gap >= 0.15 s. The FluidSegmenter splits (2--5 s gaps, sentence ends after 5--12 s, 20--40 s cap) are mostly overridden by SpeakerKit; they bind only in long runs with no pause.

`SegmentBuilder.buildSegments` maps SpeakerKit output 1:1, and storage keeps one record per segment. Meeting Detail shows one row per segment. Copy / MCP `getTranscript` (`TranscriptTextFormatting.render`) and the LLM text (`TranscriptFormatter.plain`) merge consecutive same-speaker segments into one paragraph. Paragraph breaks therefore follow speaker changes, the same as for Whisper today.

## Decision

Keep 3.0 / 8.0 / 30.0 s. Reasons:

- The differences between sets are small: 0.11 pp speaker agreement and about 4% segment count. These are within noise.
- 3 / 8 / 30 is mid-range among the tested sets.
- No value change means the existing STTLab reports (made with `.tuned`) need no `analyze final` re-run (§6 step 4 not needed).
- The rendered transcripts were not read (§6 step 2), because the numbers show the parameters barely change the output.
