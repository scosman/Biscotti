# Research: FluidAudio Model Shortlist for the Third STT Engine (fluid_v2)

Researched 2026-12-08 against FluidAudio v0.18.6 (tagged that day). Four subtopics; none failed. No FluidAudio code was compiled or run (Linux session, no Swift toolchain), so every API claim comes from reading the source.

## Bottom Line

**Take four arms into the 16-meeting STTLab test, in this order: Parakeet Ultra, Cohere Transcribe 2.0 Nano, Parakeet TDT v3 as a control, and NVIDIA Nemotron Unified 0.6B as a probe.**

- **Parakeet Ultra** is the only candidate that meets every hard requirement in FluidAudio today, with evidence behind it. It beats v3 on full meetings and long-form audio in every source that measured both, handles a second talker much better, is CC-BY-4.0, and can use FluidAudio's custom-vocabulary rescoring.
- **Cohere 2.0 Nano** has the strongest evidence on meeting accuracy and word timing. Independent word-start error is about 19 ms, against about 79 ms for Parakeet. But FluidAudio v0.18.6 returns **no timings** for it, so it cannot run in Biscotti until issue #1237 lands. An open PR (#1240, opened 2026-12-08) is the first sign of that work.
- **Nemotron Unified** is a new, permissively licensed model with a self-reported AMI gain over Parakeet. It shares the same emission-only word-end timings that excluded its English sibling, so treat it as a probe that has to pass a timing check, not as a contender.

Full Cohere 2.0 is a watch item: it costs about 4 GB for small English gains. Whatever wins, the FluidAudio engine needs one code path per model family, an exact version pin, a fix for word ends that land on punctuation, and pinned model revisions.

## Ranked Shortlist

| # | Model (FluidAudio entry point) | Why it's on the list | Blockers / what the test must answer |
|---|---|---|---|
| 1 | **Parakeet Ultra** (`AsrManager`, `.ultra`) | Better than v3 on full meetings in every source that measured both: FluidAudio's 1 h run 13.5 vs 16.5 %, and MimicScribe 13.63 vs 14.14 %, better on 22 of 27 files. Much more robust to a second voice (11.7 vs 45.2 %). TDT durations give real word ends. CC-BY-4.0. About 630 MB, int8, ANE. Custom vocabulary works. | No full-meeting measurement on v0.18.x, and FluidAudio's 1 h numbers predate the seam fixes. Punctuates slightly less than v3 (recall 82.8 vs 88.1 %). Silently drops `<unk>` characters (quotes, `&`). A/B `melChunkContext` in the test; that advice so far comes only from v3 runs. Mac first-load compile time and peak RAM are unpublished. |
| 2 | **Cohere 2.0 Nano** (`CoherePipeline`) | Independent meeting tests (Pipit): tcpWER 25.6 vs Parakeet 28.1 %, 96.5 vs 87.8 % of words under the right speaker. Word timing MAE 19.0 ms (FA-Bench). Apache-2.0, ungated. About 505 MB and about 80 MB RSS. | **No timings in v0.18.6. Hard gate on #1237 / PR #1240.** No custom vocabulary. Repetition loops on some meeting audio (needs a host loop guard). 256-slot token cap per window (watch `cappedWindows`). About 4–6× slower than Parakeet (about 40–60 s per hour, extrapolated). |
| 3 | **Parakeet TDT v3, `int8V2` encoder** (control) | Same API and decode path as Ultra, so it costs nothing extra. It anchors comparisons to the October research and published numbers. Use `int8V2` because the default 6-bit encoder has known token corruption (#760). | Loses to Ultra everywhere it has been measured, so it is not expected to win. |
| 4 | **Nemotron Unified 0.6B** (`UnifiedAsrManager`, `.nemotronMultilingual(.en)`) — probe | OpenMDW-1.1 (permissive). Self-reported AMI 7.91 vs v3 9.42; the harness reproduces v3's leaderboard numbers. Runs in FluidAudio today (#1071) with word timings and vocabulary boosting. | Word ends are RNNT emission estimates, not real ends. No meeting data on a Mac. Punctuation density unmeasured (its English sibling's was far too sparse). About 1.1 GB fp16. No progress reporting or cancellation. **Drop it if its word ends fragment SpeakerKit segments or its punctuation is sparse.** |

Excluded: Parakeet v2 (worse on long-form in FluidAudio, misses the v3-family seam fixes); Bark 3.0 (now CC BY-NC, unreliable punctuation and casing); Parakeet Unified EN (see Conflicts); Phonon-2/2.5, Redux, Orukeet (worse or unproven, or a share-alike license); Canary, SenseVoice, LFM3-Audio (no timings); Nemotron 3.5 Transcribe Lite (start times only, 26.4 % WER on an AMI meeting). Watch: full Cohere 2.0; Fluid Speech Pro and parakeet-ft-v1 (Parakeet fine-tunes; the second is relevant only if long-meeting dropouts show up).

## Key Findings

- **Parakeet chunk seams, October's main risk, are now a quality risk rather than a correctness risk.** Every seam bug named in October is closed, and five more long-form fixes shipped in v0.18.0–v0.18.4, including seam word timings (#975). What remains is an occasional duplicated or garbled word about every 15–20 minutes. ([Parakeet](./parakeet-family/research_summary.md))
- **TDT writes sentence-final punctuation late** (median 0.32 s, up to 3.3 s). Take each word's end from its last *non-punctuation* piece, as FluidAudio now does internally (#1195). Otherwise word ends stretch across pauses and break the 0.15 s split. ([Parakeet](./parakeet-family/research_summary.md))
- **Cohere 2.0's timings exist upstream but FluidAudio doesn't export them.** `CoherePipeline.TranscriptionResult` has text and token IDs only, and the published Core ML encoders lack the intermediate layers the timing heads need. #1237 proposes a contract: extra encoder outputs, a separate alignment-head model and host-side CTC Viterbi alignment. It is open and unassigned, and the maintainer has not commented. ([Cohere](./cohere-transcribe-2/research_summary.md))
- **FluidAudio's Cohere long-form default doesn't match upstream.** FluidAudio slides overlapping windows and merges them by token match; upstream cuts non-overlapping chunks at quiet points, and every good published result used quiet-point cuts. Use `.pauseAligned`, with about 20 s windows to stay clear of the token cap. ([Cohere](./cohere-transcribe-2/research_summary.md))
- **There is no common API across families.** TDT (`AsrManager` → `ASRResult`), Unified (`UnifiedAsrManager`, now with `transcribeDetailed` → `ASRResult`) and Cohere (`CoherePipeline` → its own result) each have their own manager and result type. Cancellation works on TDT and Cohere (Cohere's is new in v0.18.6) but not Unified. Only TDT reports progress. No family reports a detected language. ([Library](./library-and-vocabulary/research_summary.md))
- **Custom vocabulary works for Parakeet (TDT and Unified) but not Cohere.** It is a post-decode rescoring pass: `VocabularyBoostingSession.rescore` runs a second, 97.5 MB English CTC model over the whole audio. It drops terms under 3 characters (Biscotti allows 2), still makes wrong lookalike swaps, has only been measured on about 15 s clips, and leaves it to the host to patch word timings. ([Library](./library-and-vocabulary/research_summary.md))
- **The library changes fast.** Seven releases in six weeks. Patch releases change defaults on purpose. Every ASR model still downloads from unpinned Hugging Face `main`. ([Library](./library-and-vocabulary/research_summary.md))
- **The leaderboard moved.** The long-form tab was re-run with a new normalizer on 2026-10-26, so October's long-form numbers can't be compared with today's. Parakeet v3 now reads 12.60 and Whisper turbo 12.82 (from secondary sources). New open models that beat Parakeet on AMI are mostly 2 B or larger, have a non-commercial or revenue-capped license, or have no FluidAudio runtime. ([Landscape](./model-landscape/research_summary.md))

## Implications for the fluid_v2 Spec

- **One adapter per family behind one engine.** Build Parakeet TDT first (it covers Ultra and v3). Add Cohere as a second adapter once #1237 ships. Add a Unified adapter only if Nemotron survives the probe. The common glue, as in October: fold tokens into words, add a leading space, default word probability to 1.0, take word ends from the last non-punctuation piece, set `language` from settings or `NLLanguageRecognizer`, then call SpeakerKit `addSpeakerInfo`.
- **Pinning.** Pin FluidAudio to an exact version (`exact: "0.18.6"` or later; Cohere needs v0.18.6 or later for the IOSurface fix #1239). Pin each model repo with `ModelRegistry.revisionOverrides`. Treat every FluidAudio bump like a model change and re-run an STTLab subset.
- **Packaging.** Dropping the TTS and Diarizer code needs a tools-6.2 consumer manifest. `Packages/Transcription` and STTLab are at 6.0, a constraint from argmax-oss-swift v1.0.0. Biscotti is now on v1.1.0, but whether a 6.2 manifest resolves it is unconfirmed; one `make build` would tell. If it doesn't, the build links everything, and nothing extra needs signing: the Rust library is still static.
- **Cohere-specific glue, if Nano is picked:** a loop guard (Pipit's: when a window repeats an 8-word run three or more times, split it and decode again), `.pauseAligned` chunking, alerts on `cappedWindows`, verbatim mode (clean mode dropped whole clauses), `language: nil` or a set language, and no custom vocabulary (as with Apple).
- **Vocabulary is a product decision.** A Parakeet pick can ship custom vocabulary, at the cost of a second model download and an unmeasured 1 h pass (about 415 MB extra memory, estimated). A Cohere pick ships without it. Decide whether the engine requires vocabulary support before you lock the model.
- **Test-phase timing.** Parakeet and Nemotron can be tested now. Nano can't until #1237 or #1240 lands in a release. The phase plan should let the Parakeet arms run first and add Cohere later.

## Corrections to the October Research (`specs/research/stt-engine-swap/`)

- **Cohere:** "no native word timestamps" and "gated" no longer hold for 2.0. Upstream exports alignment-head timings, and 2.0 is Apache-2.0 and ungated. FluidAudio just doesn't export them yet.
- **Custom vocabulary:** "TDT `AsrManager` has no boosting; only Unified does" was incomplete. `VocabularyBoostingSession` was already public in v0.17.7 and works on TDT output.
- **Unified:** "no `ASRResult` or confidence" is outdated (`transcribeDetailed`). Its timings are still emission-only.
- **Parakeet pick:** October's "v2 for English" is reversed. v2 loses to v3 on long-form audio in FluidAudio and misses the v3-family seam fixes. Ultra is the pick.
- **Seam risk:** downgraded from correctness-tier to quality-tier (see Key Findings).
- **Long-form leaderboard numbers** from October (v3 10.72, v2 11.18) are superseded by the 2026-10-26 re-run.
- **Confirmed unchanged:** v3 punctuates (FluidAudio's "no punctuation" doc error is still there); Parakeet's word-boundary error is about 80 ms (FA-Bench: 79.4 ms); FluidAudio's README examples still don't compile; model downloads are unpinned; traits need tools-version 6.2.

## Conflicts and Uncertainty

- **Cohere timestamps: #1240 vs "no work in progress."** The Cohere subtopic read #1237 and found only offers to help, no PR. The landscape subtopic found an open pull ref, **#1240 (2026-12-08), titled "feat(asr/cohere): add host-side word timestamp aligner for Transcribe 2.0 (#1237)"**, in FluidAudio's fetched git pull refs. That is all it records: the title, the date, and that it is open. Nobody read the author, the diff, whether it includes the Core ML model changes the contract needs, or any review. Treat it as the freshest signal that the timing work has started, but not as evidence of a timeline or of a final contract. Re-check #1237 and #1240 before the functional spec freezes the test plan.
- **Nemotron Unified vs Parakeet Unified EN: different models, one code path.** They are distinct NVIDIA checkpoints:
  - `nvidia/parakeet-unified-en-0.6b`: English, NVIDIA Open Model License, excluded by the Parakeet subtopic.
  - `nvidia/nemotron-labs-unified-asr-0.6b`: released 2026-10-27, 25 European languages, OpenMDW-1.1, encoder initialized from v3, shortlisted by the landscape subtopic.

  Both run through `UnifiedAsrManager`. The Parakeet subtopic had four blockers for Unified EN; here is how each carries over:
  - **License:** does *not* carry over. OpenMDW is permissive.
  - **Emission-only word ends:** carries over fully. The timing code is shared.
  - **Weak long-form API:** carries over fully (no progress, no cancellation, sequential windows).
  - **Sparse punctuation on meetings** (9.5 sentence ends per 1,000 words vs 99 for v3): was measured on Unified EN only. It is **unknown** for Nemotron.

  So the landscape's "passes every hard requirement" overstates it. Word end times are approximate, and that hard requirement is only nearly met. The two subtopics also read the effect differently. The Parakeet subtopic, quoting the source comment ("a provisional one-frame end … the spans are therefore not contiguous"), expects many spurious gaps over 0.15 s and heavy SpeakerKit fragmentation. The landscape subtopic expects words to run together, with splits landing slightly late. **Open question for the live test:** segment counts and speaker attribution against SpeakerKit, plus sentence-end density. The landscape also calls Unified's boosting "decode-time bias"; the library subtopic read the source and found it is post-decode CTC rescoring, the same mechanism as TDT's.
- **Cohere long-form numbers do exist (secondary sources).** The Cohere subtopic found no 2.0 row in the long-form tab, but that copy was probably stale; the leaderboard changelog shows 2.0 was added on 2026-12-07. The landscape subtopic found secondary reads of the board: 2.0 at 9.00 and Nano at 9.48, against v3 at 12.60. These are not from the board's own data files, which are gated.
- **Meeting-WER sources disagree at the margins.** typeme.it (12 tracks, ad hoc, indicative only) has Parakeet Unified EN at 11.32 % vs Ultra at 12.65 %. MimicScribe has Unified EN clearly behind v3 (19.15 vs 16.37 %). Pipit's Cohere results are single runs in one app's pipeline, published the day after release. None of them used Biscotti's SpeakerKit alignment. This is why the live test decides.

## Gaps

- **Nothing was compiled or run.** That leaves open: API compatibility, whether a tools-6.2 manifest works beside argmax-oss-swift, Mac first-load ANE compile time, and peak RAM. Close these with a `make build` spike plus the STTLab run.
- **No measurement of any candidate through FluidAudio v0.18.x on full-length meetings**, in particular after the seam fixes, with `melChunkContext` on Ultra, or with Cohere's `.sliding` vs `.pauseAligned` chunking. The STTLab run closes this.
- **#1237 / #1240:** no timeline, no final Core ML contract, and #1240's contents are unread. Re-check them on GitHub.
- **Nemotron Unified:** no independent accuracy data and no punctuation-density measurement, and its word-end effect on SpeakerKit is unknown. The live test closes this.
- **Vocabulary boosting on 1 h meeting audio:** time, memory and accuracy are all unmeasured. The license of the CTC 110M model is probably CC-BY-4.0, but unconfirmed because huggingface.co was blocked. Check the model card.
- **Web access:** huggingface.co was blocked from the shell, and the leaderboard result CSVs returned 401. Leaderboard numbers for new entries come from model cards and secondary articles. Ultra's new short-form row and the full long-form tab were never read directly. Reading them in a browser would close this.
- **Punctuation and casing quality for Cohere** is unmeasured by anyone.

## Subtopics

- [Parakeet family in FluidAudio](./parakeet-family/research_summary.md): every TDT variant plus Unified EN. Pick Ultra, with v3 `int8V2` as the control. Seam bugs closed; watch the late-punctuation trap.
- [Cohere Transcribe 2.0 and Nano](./cohere-transcribe-2/research_summary.md): best meeting WER and word timings, but no timings in FluidAudio v0.18.6. Shortlist Nano conditional on #1237; full 2.0 is a watch item.
- [FluidAudio library state and custom vocabulary](./library-and-vocabulary/research_summary.md): the TDT API is a drop-in upgrade from v0.17.7; no common API across families; vocabulary rescoring for Parakeet only; pin exact versions and revisions.
- [Wider model landscape (Dec 2026)](./model-landscape/research_summary.md): the leaderboard was re-run, and Nemotron Unified 0.6B is the only new FluidAudio model worth testing. Everything else lacks timings, a usable license, or an on-device size.
