# Parakeet Family in FluidAudio (v0.18.6)

## Bottom Line

**Use Parakeet Ultra (`AsrModelVersion.ultra`) for the Parakeet family in the live test.** Use **Parakeet TDT v3 with the `int8V2` encoder** as the runner-up / control.

- **Why Ultra:**
  - It is better than v3 on meeting and long-form audio in every source that measured both: FluidAudio's 1-hour file 13.5 % vs 16.5 %, and an independent 18.8-hour full-meeting corpus where it was better on 22 of 27 files.
  - It is far more robust with a second talker in the background (11.7 % vs 45.2 % WER).
  - It has the same API and decode path as v3, so every v3-family seam fix applies to it.
  - It is CC-BY-4.0.
- **Every other variant fails a hard requirement or loses on evidence:**
  - **v2:** worse on long-form audio in FluidAudio, and it misses the v3-only seam fixes.
  - **Bark 3.0:** the license changed to CC BY-NC on 2026-11-05, and its punctuation and casing are unreliable.
  - **Unified EN:** emission-only word ends, sparse punctuation on meetings, and the NVIDIA Open Model License.
  - **Phonon-2, Phonon-2.5, Redux and Orukeet:** worse or unproven English accuracy.
- **Chunk seams, the main October risk, are much better.** All named seam bugs are closed, and five more long-form fixes landed in v0.18.0–v0.18.4 (including seam word timings). Residual garbles and duplicates are documented, but nothing open is correctness-tier.

## Key Findings

- **Three new TDT variants since v0.17.7:** `.bark3`, `.bark3Clean` (v0.18.0) and `.phonon25` (v0.18.1; ANE default v0.18.6). There is also a documented, enum-less Orukeet (CC BY-SA). No new *NVIDIA* Parakeet. [variants-catalog.md](./variants-catalog.md)
- **Ultra vs v3 on meetings (independent):**
  - **MimicScribe**, 16 full AMI meetings + 11 Earnings-21 calls, content basis: Ultra 13.63 % vs v3 14.14 % in the same pipeline (AMI 20.68 vs 21.72). The gain is all deletions (−886 words). Measured on a v0.15.6-based FluidAudio fork.
  - **TypeWhisper**, through FluidAudio 0.17.5 on 400 AMI clips: 7.57 vs 7.72. With a quieter second voice: **11.7 % vs 45.2 %**. "it was transcribing the other voice."
  - [accuracy-evidence.md](./accuracy-evidence.md)
- **v2 is out:**
  - Short-form AMI on the leaderboard favours v2 (9.09 vs 9.42).
  - On full-length meetings and calls, v2 through FluidAudio is **3.1 points worse than v3**, all deletions. Two runtimes agree on the direction (MimicScribe).
  - FluidAudio's end-aligned final window, pending-mark flush, empty-window recovery and leading-span repair are v3-family only: "`TdtDecoderV2` has none".
- **Long-form numbers (FluidAudio, M5 Pro):**
  - 1-hour Earnings-22: v3 16.5 % / 335×, **Ultra 13.5 % / 457×**, Phonon-2 16.7–17.2 % / 480–649×. Bark: speed only.
  - New in November: v3 on 11.1 h of Earnings-22 (Rev references): 13.09 % (no-mel default) vs **12.72 % with `melChunkContext: true`**. The docs now advise mel context "For English conversational or interview recordings (calls, meetings, talks)" (v3-only measurement).
  - These were not re-run after the v0.18.x seam fixes. I could not retrieve the leaderboard's long-form tab or Ultra's new short-form row (HF datasets returned 401).
- **Seam status:**
  - Closed: #683 (glued words), #706, #747 (blank final window), #758 (dropped clauses at low SNR), #825, #909, #954.
  - New fixes: #975 seam word timing (v0.18.0); #1056 dropped opening speech and #1061 short-gap repair (v0.18.2); #1134 URL vs samples resampler mismatch (v0.18.3); #1111 lost periods at pause seams (v0.18.4).
  - Still documented: seam garbles from mismatched tokenization ("still-open"), a duplicated boundary word about every 15–20 min, a whole-file energy gate (quiet remote speaker), the mel-context mid-file silence limitation (#803), and failures that "shift with model recompilation".
  - [chunk-seams-status.md](./chunk-seams-status.md)
- **Word timings:**
  - TDT starts are within ±20 ms mid-window. Window tails run early, and #975 brings seam-tail end errors (> 160 ms) from 16–50 % down to 10–15 %.
  - **Trap for the glue code:** TDT emits sentence-final marks late (median 0.32 s, up to 3.3 s). Take a word's end from its last *non-punctuation* piece, as FluidAudio itself now does (#1195).
  - Unified's timings are still emission + 80 ms.
  - [timings-and-output-quality.md](./timings-and-output-quality.md)
- **Punctuation quality (new, independent):**
  - Ultra punctuates slightly less than v3 on meetings (sentence-end recall 82.8 vs 88.1 %, precision 77.0 vs 74.7 %).
  - Unified writes 9.5 sentence ends per 1,000 AMI words vs v3's 99.0.
  - Bark leaves 1 in 7 real-speaker clips with no capitals or punctuation, and glues digits to words.
  - FluidAudio's "v3: no punctuation" doc error is still there in v0.18.6.
- **Licenses (HF metadata, 2026-12-08):**
  - CC-BY-4.0: v2, v3, Ultra, Redux, Phonon-2, Phonon-2.5.
  - **Bark 3.0 / Clean upstream: CC BY-NC 4.0** (commit "Switch the license to CC BY-NC 4.0", 2026-11-05). FluidInference's earlier Core ML conversion still says CC-BY-4.0.
  - Unified: NVIDIA Open Model License upstream; the FluidInference conversion mislabels it CC-BY-4.0.
  - Orukeet: CC BY-SA 4.0.
- **Resources:**
  - Ultra is ~630 MB on disk and runs on the ANE (GPU is slower on long audio: 326× vs 457×).
  - No published Mac first-load compile time for v3 or Ultra. Published for others: Phonon-2 ~3 min (3 functions × ~55 s, M5 Pro), Redux ~7 min, Phonon-2.5 ~1 min (M3 Max). A fine-tune of Ultra compiles in ~27 s on an M1 Max (MimicScribe, proxy).
  - No published peak RAM for v3 or Ultra.
- **v3 default encoder:** the 6-bit LUT has known token corruption (#760). `encoderPrecision: .int8V2` is opt-in (568 MB), and MimicScribe measured it 0.38 points better. Ultra already ships int8.

**Recommended pick:** `.ultra`. Defaults otherwise, but A/B `melChunkContext: true` vs the no-mel default in the STTLab run.

**Runner-up / control:** `.v3` with `.int8V2`.

## Details

- [variants-catalog.md](./variants-catalog.md): every TDT variant plus Unified and Orukeet, with languages, license, size, OS floor, speed, compile time, memory notes, and a per-variant verdict. Read to see why each non-Ultra variant is excluded.
- [accuracy-evidence.md](./accuracy-evidence.md): leaderboard, model cards, FluidAudio long-form runs, and the independent MimicScribe (full meetings) and TypeWhisper (FluidAudio runtime, second-voice) results, each with caveats. Read before quoting any WER.
- [chunk-seams-status.md](./chunk-seams-status.md): bug-by-bug status table (October vs now), the five post-v0.17.7 fixes with releases, documented residual limitations, and what to configure and watch in STTLab.
- [timings-and-output-quality.md](./timings-and-output-quality.md): TDT timing contract and window-position bias, the #975 fix, the late-punctuation trap, `<unk>` dropping, Unified's emission-only ends, punctuation and number-format quality per variant.

## Open Questions / Gaps

- **No measurement of Ultra through FluidAudio v0.18.x on full-length meetings.** The independent full-meeting data uses older FluidAudio (a v0.15.6-based fork) and MimicScribe's own recovery pipeline. The STTLab run fills this.
- **Leaderboard:** could not fetch the current pinned short-form CSV (Ultra was added 26-11-2026) or the long-form CSV. HF dataset files returned 401 to Exa and Tavily, and huggingface.co is blocked from the shell here. The short-form copy I got predates 20-11-2026.
- **FluidAudio's 1-hour numbers** for v3 and Ultra were not re-run after the v0.18.2–v0.18.4 seam fixes.
- **mel-context vs no-mel for Ultra** is not measured anywhere. The advice to use mel context for English meetings comes from v3 runs.
- **Mac first-load ANE compile time and peak RAM for v3 and Ultra** are not published. Only proxies exist.
- **Bark license:** whether the October CC-BY snapshot that FluidInference converted stays redistributable after the NC switch is a legal question for the user. It is moot if Bark is excluded on punctuation anyway.
- **Open ASR issues:** I could not enumerate all open FluidAudio ASR issues (no GitHub API; the rendered list looked stale). Every seam-related issue I found is closed.

## Sources

- [FluidAudio v0.18.6](https://github.com/FluidInference/FluidAudio/tree/v0.18.6): source and `Documentation/` (Models.md, Benchmarks.md, Orukeet.md, ASR/ParakeetUltra.md, ParakeetRedux.md, Phonon2.md, Phonon25.md, Bark3.md, LongTranscription.md). Cloned 2026-12-08; the tag is dated 2026-12-08. Git history v0.17.7..v0.18.6 (171 commits), including commit messages for #975, #1019, #1056, #1061, #1111, #1134, #1178, #1202.
- [FluidAudio issues (seam search)](https://github.com/FluidInference/FluidAudio/issues?q=is%3Aissue+seam) and [#971](https://github.com/FluidInference/FluidAudio/issues/971): issue states as rendered 2026-12-08.
- [moondream/parakeet-ultra](https://huggingface.co/moondream/parakeet-ultra) card and `.eval_results` (2026-09-22); [Moondream blog: Introducing Parakeet Redux and Ultra](https://moondream.ai/blog/introducing-parakeet-redux-and-ultra) (2026-09-22).
- [LoyalAI (ex-ConwayResearch) Underdog-Bark-3.0](https://huggingface.co/LoyalAI/Underdog-Bark-3.0) card and [commit history](https://huggingface.co/api/models/LoyalAI/Underdog-Bark-3.0/commits/main) (NC switch 2026-11-05); [FluidInference/bark-3.0-coreml](https://huggingface.co/FluidInference/bark-3.0-coreml) README (2026-10-21).
- HF API metadata for FermionResearch/Phonon-2, Phonon-2.5, nvidia/parakeet-unified-en-0.6b, FluidInference/parakeet-unified-en-0.6b-coreml, and FluidInference/parakeet-ultra-coreml and parakeet-tdt-0.6b-v3-coreml commit lists. Fetched 2026-12-08.
- [Open ASR Leaderboard](https://huggingface.co/spaces/hf-audio/open_asr_leaderboard): `init.py` version changelog (to "07-12-2026") and the `english_short_latest.csv` `main` copy (pre-20-11-2026).
- [MimicScribe ASR bake-off](https://github.com/MimicScribe/benchmarks/blob/main/asr-bakeoff/RESULTS.md) (2026-09, updated to 2026-11) and [live-transcription results](https://github.com/MimicScribe/benchmarks/blob/main/live-transcription/results/RESULTS.md) (2026-11-30). Independent full-meeting evaluation; FluidAudio batch arms on a v0.15.6-based fork.
- [TypeWhisper benchmark PR #6](https://github.com/TypeWhisper/typewhisper-benchmark/pull/6) and [PR #7](https://github.com/TypeWhisper/typewhisper-benchmark/pull/7) (2026-10-21). Independent, FluidAudio 0.17.5, M5 Pro.
- Prior research: [specs/research/stt-engine-swap/fluidaudio/](../../../../../research/stt-engine-swap/fluidaudio/summary.md) (v0.17.7, 2026-10-21), confirmed and updated here.
