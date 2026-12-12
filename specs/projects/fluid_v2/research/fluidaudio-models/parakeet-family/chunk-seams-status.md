# Chunk-Seam Bugs: Status at v0.18.6 (vs v0.17.7)

Researched 2026-12-08. October's research ([batch-api-and-output.md §3](../../../../../research/stt-engine-swap/fluidaudio/batch-api-and-output.md)) named long-form quality at the 15 s chunk seams as the main open risk. This doc reports what changed. Sources:

- the v0.18.6 [LongTranscription.md](https://github.com/FluidInference/FluidAudio/blob/v0.18.6/Documentation/ASR/LongTranscription.md);
- `git log v0.17.7..v0.18.6` with the commit messages;
- the FluidAudio issue list as rendered by GitHub. I fetched [`issues?q=is:issue seam`](https://github.com/FluidInference/FluidAudio/issues?q=is%3Aissue+seam) on 2026-12-08. The GitHub API was not available in this session.

## Bottom line

- **Every seam bug named in October is closed.** That includes dropped clauses at low-SNR seams #758, all-blank final window #747, glued words #683, cross-seam token scrambles #825, and false-capital duplicates #706.
- **Five more seam or long-form fixes landed after v0.17.7**, all for the v3 family (so they also cover Ultra):
  - seam word timing (#975 / issue #971);
  - dropped *opening* speech (#1056);
  - short mid-window and seam gaps (#1061 / issue #1059);
  - lost sentence-final periods at pause seams (#1111 / issue #1110);
  - different transcripts from the URL and samples overloads (#1134 / issue #1112).
- **No open seam bug turned up in the issue search.**
- FluidAudio's own docs still list **known limitations**: seam garbles from mismatched tokenization, occasional duplicated boundary words, and a whole-file energy gate. They also say failures "shift with model recompilation".
- **The risk is reduced, not gone.** It is now a quality-tier risk (an occasional word or garble per 15–20 minutes), not a correctness-tier one (multi-second holes). This rests on FluidAudio's own validation corpora plus MimicScribe's finding of "Runs of 10+ consecutive words lost … 0 in 8.5 hours" in an Ultra-based pipeline, which adds its own recovery layers. Biscotti's 16-meeting STTLab run is the real test.

## 1. Status of the bugs named in October

| Issue | Failure | October status (v0.17.7) | v0.18.6 status | Fixing PR / release |
|---|---|---|---|---|
| #683 | Glued / hybrid seam words ("worksks", "ye,ah") | fixed | **closed**. Splice-safe token IDs, plus PR #759's "a seam may produce a glued word in the worst case, but it must never delete real content" | #688, #759 (≤ v0.17.7) |
| #706 | "…the meeting Meeting was…" false-capital duplicates | fixed | **closed** | #708 |
| #747 | Final window decodes all-blank on quiet audio; transcript ends early, no error | fixed | **closed**. The final window is backfilled with real audio and ends at the last speech frame. **v3-family only**: "v2/tdtCtc110m keep the zero-padded layout" | (≤ v0.17.7) |
| #758 | Multi-second clear speech dropped at low-SNR seams (crosstalk, soft speech) | fixed by seam-gap repair (gaps ≥ 1.5 s) | **closed, and extended.** Repair now probes gaps ≥ 0.5 s with a short window ±0.8 s around the gap. The probe budget scales with length (12/min, floor 32) | #761, then **#1061 (v0.18.2)** |
| #825 | Subwords/words reordered across a seam | fixed | **closed** | #830 |
| #909 | Whole window decodes empty on clear speech (v3 knife-edge on length) | fixed (3-step retry ladder) | **closed**. Retry is gated on `isV3Family`, so Ultra gets it too (`AsrManager+Pipeline.swift`: "Demonstrated on parakeet-tdt-0.6b-v3 only; the other models keep the plain path") | (≤ v0.17.7) |
| #954 | Window merge duplicates / loses words on long audio; mel vs no-mel disagree | open in October | **closed 2026-11-01**, the same day docs commit `623c0bc5` (#1095) landed. That commit says "Neither v3 path is better on every recording (#954)" and advises mel context for English conversational audio. I infer the issue was closed with guidance rather than a code fix; I did not read the issue thread | #1095 (v0.18.2) |

## 2. New fixes since v0.17.7 (all v3 family)

| Release | Commit / PR | Issue | What it fixes (quotes from the commit or docs) |
|---|---|---|---|
| v0.18.0 | `def9e7d1` #975 | #971 | **Seam word timing.** "Word end time truncated ~0.5s, opening an inter-word gap that is not silence." The merge kept the left window's copy of a seam token, decoded in the last ~1 s of its window where ends run ~300 ms early. It now takes timing from the copy "decoded farther from an edge". On by default (`ASRConfig.seamTimingRealignment = true`). This bug is directly relevant to Biscotti's 0.15 s word-gap split; see [timings-and-output-quality.md](./timings-and-output-quality.md). |
| v0.18.2 | `8ff96513` #1056 | — | **Dropped opening speech.** "The batch chunker's post-merge repair checks gaps between tokens, but never checks the span before the first token. Two public Earnings-22 windows lose their opening speech on both v0.17.7 and main". Example: the first word at 13.36 s unpatched vs 0.08 s patched, +33 words. The fix probes the leading span for v3-family models. |
| v0.18.2 | `b20d2098` #1061 | #1059 | **Short phrases dropped mid-window and at seams** in 0.5–1.4 s gaps that the old 1.5 s threshold never probed. Also lifts the flat 32-probe budget ("Seam-gap repair stops after 32 probes per file: long podcasts keep silent holes after ~28 min"). Drops concentrate in non-English speech: "English ×4: 0–4, mostly fillers"; Italian 16 per ten minutes. |
| v0.18.3 | `9c9f630b` #1134 | #1112 | **`transcribe(url)` vs `transcribe(samples)` gave different transcripts** above 30 s, because the two paths used different resamplers ("On a 180 s stereo recording, the two overloads gave 7 differing token hunks (Parakeet v3)"). Both now use `.balanced`. Note for the library subtopic: the commit leaves open that "AVAudioConverter keeps only the left channel when converting to mono unless `downmix = true` is set, and no path sets it." |
| v0.18.4 | `e000dfde` #1111 | #1110 | **Lost sentence-final periods at pause seams.** "The TDT model emits a sentence-final mark late … a median 0.32 s after its word and up to 3.3 s after it". A window ending in the pause never reached the mark. Interior windows with a quiet tail now flush pending tokens. "The flush is V3-family only; `TdtDecoderV2` has none." |
| v0.18.5 | `60bbdaf0` #1178 | — | Opt-in cache for byte-identical batch windows (performance; no quality change). |
| v0.18.0 | `793a2c5a` #1019 | — | Pause-cut windows (no overlap at a pause) for models with a multifunction encoder. **Only Phonon-2 ships one**, so Ultra and v3 still use the overlap chunker. On the 1-hour file: 17.20 → 16.68 % WER for Phonon-2. |

Streaming-only seam fixes (#1097, #1128, #1162, #1183/#1192, #1195/#1202) are in `SlidingWindowAsrManager`, which Biscotti's batch path does not use.

## 3. Known limitations FluidAudio still documents (v0.18.6)

All quotes are from [LongTranscription.md](https://github.com/FluidInference/FluidAudio/blob/v0.18.6/Documentation/ASR/LongTranscription.md), "Cost and Known Limitations" and nearby sections:

- **Seam garbles from mismatched tokenization:** "Seam **garbles** ("language in" → "languag ines") leave no token gap and are invisible to the pass … Garbles from the two windows tokenizing the same audio *differently* at the splice are a separate, still-open case."
- **Duplicated boundary words:** "Edge re-hearings with different tokenization can occasionally duplicate a boundary word (~1 per 15–20 min of dense conference speech)".
- **Whole-file energy gate:** "The adaptive gate's reference level is whole-file: a loud-body recording with a quiet gap clamps to the ceiling, so that gap is gated as if the whole file were loud." This is relevant to meetings where a remote participant is much quieter than the local mic. Inference: Biscotti records mic and system audio, so the mix level matters here.
- **Mel-context path, mid-file dead silence (#803):** "The dead-silence-at-window-end pathology also afflicts **mid-file** windows on the mel-context path … the mel-context path retains the limitation." The no-mel default avoids it. This is the trade-off against FluidAudio's own advice to use mel context for English meetings.
- **Short pauses before a sentence end:** "A sentence-final mark pending at a window that ends less than 0.48 s after its word is still lost".
- **Validation coverage:** "Repair validation corpora are English conference and quiet dictation audio".
- **Non-determinism across recompiles:** "Which seams fail depends on decoder state and shifts with model recompilation — the same file drops *different* spans after an e5rt/ANE recompile". Implication for the STTLab run: a model's WER on a meeting can move slightly between machines or OS updates. For contrast, MimicScribe reports byte-identical output across cold repeat runs on one machine ("27 of 27"), so on a fixed machine and compile, output should be stable.
- **Mid-window drops are partly the model:** the #1061 commit says "The palettized int8 encoder (#760) is one of the two mechanisms; `int8-v2` moves the errors around more than it removes them".
- **Background-talker capture (v3):** independent tests found v3 "was transcribing the other voice" with a second speaker 5 dB quieter (45.2 % WER vs Ultra 11.7 %, [TypeWhisper PR #6](https://github.com/TypeWhisper/typewhisper-benchmark/pull/6)). This is not a seam bug, but it is the same meeting-audio risk class.

## 4. Issues seen in the issue list (rendered 2026-12-08)

From [issues?q=is:issue seam](https://github.com/FluidInference/FluidAudio/issues?q=is%3Aissue+seam). Every seam issue on the page is **closed**: #1195, #1183, #1139, #1117, #1115, #1113, #1112, #1110, #1065, #1059, #1031, #1013, #971, #954, #912, #897, #855, #850, #825. The only open items there are #1180 (a feature request: a decode-time term hook) and #1007 (research).

The open-issues list page I could fetch showed only old, unrelated items (TTS, Sortformer, SPM versioning), so I could not enumerate all open ASR issues. GitHub search was the only method available, and its rendering may be cached.

## 5. What to configure and watch in the STTLab run

- Use a v3-family model: **Ultra**. v2 lacks the end-aligned final window, the pending-mark flush, empty-window recovery and leading-span repair.
- Keep `seamGapRepair = true` (the default) and `seamTimingRealignment = true` (the default).
- Try `melChunkContext: true` vs the default no-mel on the same meetings. FluidAudio recommends mel context for English conversation (measured on v3, Earnings-22: 12.72 % vs 13.09 %), but that path keeps the #803 limitation.
- Use `transcribe(url)` on ≥ v0.18.3, or pass samples Biscotti resamples itself. Watch the stereo→mono left-channel issue (library subtopic).
- Look for these in the transcripts: lost sentences after long silences, duplicated words at ~13 s intervals, and garbled words at seams. These are the documented residual classes.
