# Long-Form Behaviour, Decode Limits, Loops, Language Detection, Transcript Modes

Source: FluidAudio `v0.18.6` (`Sources/FluidAudio/ASR/Cohere/CoherePipeline.swift`, `CohereAsrConfig.swift`, `Documentation/ASR/Cohere.md`), `transformers` `main` (`cohere_asr/feature_extraction_cohere_asr.py`, `cohere_asr_v2/processing_cohere_asr_v2.py`), and the Cohere cards. Fetched 2026-12-08.

## 1. How FluidAudio chunks a 1-hour meeting

`CoherePipeline.transcribeLong(audio:models:language:transcriptMode:maxNewTokens:repetitionPenalty:noRepeatNgram:chunking:skipSilentWindows:maxConcurrency:)` handles audio of any length in one call. This meets Biscotti's "1-hour meeting in one job" requirement.

`ChunkingMode`:
- `.automatic` (default): `.pauseAligned()` for a *named* Japanese or Chinese language, and `.sliding` for everything else, **including any detected language** (`language: nil`).
- `.sliding`: "35 s windows every 30 s, stitched at the longest common token run inside the 5 s overlap". The merge (`mergeTokenStreams`, line 1199) runs an LCS-substring search over the last/first 48 tokens and needs a run of `minMatch: 4`. **If the match is shorter, it returns `prefix + suffix`**. That means a seam where the two windows decoded the overlap differently (crosstalk, soft speech) emits the overlap twice. This is my reading of the code and has not been measured.
- `.pauseAligned(maxSeconds: 20, searchSeconds: 10)` (defaults; `maxSeconds` is clamped to 5…35): non-overlapping chunks, each cut at the quietest 100 ms in the last `searchSeconds`. The docs recommend it for "long multi-speaker English where the sliding merge gets seams wrong" and for dense speech (#1237).
- `skipSilentWindows`: windows whose peak stays below −60 dBFS skip the encoder. This suits Biscotti's separate mic/system tracks with long idle stretches.
- `maxConcurrency`: decode several windows at once.

**Correction to FluidAudio's own docs: upstream does not overlap windows.** `CohereAsrConfig.chunkOverlapSeconds` says "Matches upstream `cohere-pytorch/config.json` `overlap_chunk_second: 5`". But upstream `CohereAsrFeatureExtractor` documents that parameter as:

> "Size in seconds of the boundary search window used when splitting long audio. This is not actual overlap between chunks — it defines how far back from the chunk boundary to search for a quiet split point."

Upstream (`_split_audio_chunks_energy`) cuts **non-overlapping** chunks of up to 35 s at the quietest 1,600-sample (100 ms) window in the last 5 s. The 2.0 checkpoints use the same feature extractor: Nano `processor_config.json` has `"feature_extractor_type": "CohereAsrFeatureExtractor"`, `"max_audio_clip_s": 35`, `"overlap_chunk_second": 5`. FluidAudio's own source knows this. `pauseSearchSeconds` says "Upstream `split_audio_chunks_energy` searches only the last 5 s of a 35 s chunk". So:

- **The upstream-equivalent FluidAudio call is `chunking: .pauseAligned(maxSeconds: 35, searchSeconds: 5)`**, not the default.
- Cohere's long-form WER claims (7.77 / 8.20) and Pipit's meeting results (Pipit "cuts 35 s windows at quiet points") were all measured with **non-overlapping energy cuts**. FluidAudio's default English path (5 s overlap + token LCS merge) has **not been benchmarked on long-form** in anything I found.
- For word timestamps (once #1237 lands), non-overlapping chunks make each word belong to exactly one chunk, so offsets are trivial. The sliding merge cuts token streams mid-overlap, so it would need extra mapping work.

**Recommendation for the live test (inference):** run Cohere with `.pauseAligned`. Use about 20–25 s for headroom against the token cap below, or 35/5 to match upstream. Compare that against `.sliding` on a couple of meetings, rather than trusting the default.

## 2. The 256-slot decoder cache cap (`cappedWindows`)

- The shipped 2.0 decoders are static 256-slot cache-external graphs (`cohere_decoder_cache_external_v3`). "The prompt and the output share the 256 slots, so one 35 s window yields at most 251 tokens" (FluidInference cards). The 2.0 prompt is 6 tokens.
- When a window hits the cap without EOS, the rest of that window is **silently dropped**. `TranscriptionResult.cappedWindows` counts such windows (the whole call's total, not which windows), and the pipeline logs a warning: "Window hit the … token decode cap without EOS … trailing speech in this window was dropped."
- How often it happens: kmedved in #1237 reports "The 256-slot KV cache hit `cappedWindows = 1` on dense continuous 315 wpm speech in 35 s windows (whereas a 352-slot cache or <=20 s pause chunks had `cappedWindows = 0`)". The docs now say: "Dense continuous speech can still fill 256 slots in a 35 s window (reported at about 315 words per minute, #1237); `chunking: .pauseAligned(maxSeconds: 20)` keeps such windows short enough to finish."
- Upstream allows `max_length: 512` (Nano `generation_config.json`), so FluidAudio's cap is a port limit, not a model limit.
- Arithmetic (inference): 315 wpm × 35/60 ≈ 184 words. At roughly 1.3–1.4 SentencePiece tokens per English word that is about 240–260 tokens, right at the cap. Normal meeting speech (150–200 wpm) fills about 120–160 tokens per 35 s, which is safe. Fast crosstalk is at risk. Repetition loops (next section) also burn the budget.
- Historical context: the 108-slot v1/v2 decoders lost "up to a third of the words on a 25 min call" ([#1013](https://github.com/FluidInference/FluidAudio/issues/1013)). The 2.0 repos ship only v3.

**For Biscotti:** treat `cappedWindows > 0` as a quality signal and log it. Use 20 s pause chunks to keep away from the cap. Because `transcribeLong` reports only a total, the engine must chunk the audio itself and call `transcribe` per chunk if it wants to retry a single capped window.

## 3. Anti-loop and repetition behaviour

- FluidAudio defaults for 2.0: **no anti-loop filters.** `defaultRepetitionPenalty` is 1.0 and `defaultNoRepeatNgram` is 0 for the 2.0 models (1.1 and 3 for 03-2026). The code comment explains: "the 2.0 models decode plain greedy upstream (`generation_config.json`) and their verbatim mode has to be able to keep repeated words". Callers can still pass `repetitionPenalty:` / `noRepeatNgram:`.
- **Nano does loop on real meeting audio.** Pipit ([record](https://github.com/Neeeser/Pipit/tree/main/Benchmarks/results/2026-12-07-cohere-transcribe-2)), AMI `EN2002d`: "one sentence is written eleven times inside one 35 s window and the transcript has 1,177 words against Parakeet's 995 … Cohere's transformers implementation repeated the same sentence the same number of times, so the loop is in the model, not the port; starting the audio 10 s later moved the window boundaries and the loop did not happen, and the 2B model did not loop either way." Pipit counted 78 repeated 8-grams for Nano against 7 for Parakeet on 14 meetings.
- Pipit's fix is a loop guard: "A window whose text repeats one 8-word run three or more times is cut in two near its middle and decoded again". With it, Nano's repeated 8-grams fell to 6–8 and tcpWER improved by 0.7 points. FluidAudio has **no** equivalent guard (no loop or repetition detection in `CoherePipeline.swift` beyond the optional penalty and n-gram blocker).
- Hallucination on silence is much lower than 03-2026: HushBench clips with any output are 0.61% (Nano) and 0.00% (2B), against 48.71% for 03-2026 (card). `skipSilentWindows` helps further.

**For Biscotti (inference):** if Nano is tested, the engine glue should detect repeated n-grams per chunk and re-decode with shifted boundaries, as Pipit does. Without that guard, the live test will show occasional loop blow-ups. The 2B model showed none in Pipit's runs.

## 4. Language detection

- 2.0 and Nano accept `language: nil`, which puts `<|unklang|>` in the prompt (`CohereAsrConfig.SpecialTokens.unknownLanguage = 21`). 03-2026 throws on `nil`.
- **No detected language is returned**, by FluidAudio or by upstream. The card says: "With `language=None`, the model detects the language of each clip without outputting a language label." FluidAudio's `TranscriptionResult` has no language field. Upstream's `_prompt_languages` reads the language only from the prompt tokens.
- Accuracy (card): "On clips of 4 s or longer, auto mode matches passing the language explicitly". Under 3 s, error rises by +0.90 pp (2B) and +2.29 pp (Nano) on Common Voice. Blog Figure 16 for 2B: long-form 7.75 explicit vs 7.77 auto.
- Default trap: "omitting the argument still means English". The Swift default is `language: CohereAsrConfig.Language? = .english`, so Biscotti must pass `nil` explicitly to get detection.
- With `language: nil` on long audio, `.automatic` uses the sliding window even for Japanese or Chinese (#1140). Name the language, or pass `.pauseAligned`.
- **For Biscotti:** meetings are minutes long, so auto-detect is as good as explicit. But Biscotti's `language` field must come from elsewhere: the user's setting, or `NLLanguageRecognizer` on the text, as the October research proposed for Parakeet v3. Code-switching meetings favour the 2B model (SwitchLingua 7.05 vs 14.91).

## 5. Verbatim vs clean mode

- `transcriptMode: .verbatim` (default) keeps fillers and repetitions. `.clean` drops them. The card: clean "suits dictation".
- What clean removes on meeting audio (Pipit, 11 tracks): about 2.8% of words (318 of 11,292 for Nano). That was 106 hesitation sounds, 133 discourse words ("you know", "I mean", "like", "so"), 40 repeated words and 39 others, "most of them the first attempt of a restarted phrase. **A few removals were a whole short clause the speaker meant.**" In the pipeline, clean mode made Nano's tcpWER worse (50.3% vs 46.9% mean on `deciding`). Part of that is by construction, because the references keep disfluencies.
- Speed is the same in both modes (Pipit).
- Verbatim is what every benchmark measures, and it never deletes real content. Biscotti's current Whisper output already drops most fillers (STTLab: "Whisper reads smoothest (it removes fillers)"). Clean mode is closer to that reading experience and to what the summarizing LLM wants, but it now and then deletes real clauses.
- **Recommendation (inference):** test in **verbatim** so WER is comparable and no content is lost, and score with a normaliser that drops fillers on both sides, as Pipit did. Consider exposing clean as a user option later, the way Pipit offers "Word for word / Cleaned up". For the shipping default, readability and content safety point in opposite directions. That is a product decision.
