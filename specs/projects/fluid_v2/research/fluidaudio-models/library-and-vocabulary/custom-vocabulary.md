# FluidAudio Custom Vocabulary (Vocabulary Boosting) in v0.18.6

Why this matters: Biscotti's Whisper engine has custom vocabulary (prompt tokens, built from up to 40 terms: user terms, attendee names, company names and uncommon words; `Packages/BiscottiKit/Sources/Vocabulary/VocabularyLimits.swift`). Its Apple engine has none, and Apple made about 2.2× as many errors that matter, mostly on technical terms (`specs/projects/apple_stt_validation/results/overview.md`). If FluidAudio can take the vocabulary, that closes the gap Apple left.

All signatures here are verbatim from the v0.18.6 source (`c95fd7a`) unless marked otherwise.

---

## 1. Mechanism: post-hoc CTC rescoring, not decode-time biasing

FluidAudio's vocabulary boosting runs **after** decoding. It does not bias the decoder. The class comment on `VocabularyBoostingSession` (`ASR/Parakeet/SlidingWindow/CustomVocabulary/VocabularyBoostingSession.swift`):

> "Vocabulary-boosting pipeline shared by the ASR engines: CTC keyword spotting over the audio plus constrained rescoring of the transcript. The CTC pass runs a separate CTC model (e.g. parakeet-ctc-110m) on the raw audio, so the session is independent of which primary model produced the transcript — any engine that can supply its transcript, token timings, and the audio behind them can use it (SlidingWindow TDT, Unified batch, Unified streaming)."

The pipeline, from [CustomVocabulary.md @ v0.18.6](https://github.com/FluidInference/FluidAudio/blob/v0.18.6/Documentation/ASR/CustomVocabulary.md), based on NeMo's CTC word spotter, [arXiv:2406.07096](https://arxiv.org/abs/2406.07096):
1. The primary model (e.g. Parakeet TDT v3) produces text plus `[TokenTiming]`.
2. A second, small model, **Parakeet CTC 110M** (`CtcModelVariant.ctc110m`, repo `FluidInference/parakeet-ctc-110m-coreml`, "97.5MB"), runs over the **same full audio** and produces per-frame log-probabilities.
3. A DP keyword spotter scores each vocabulary term against those log-probs.
4. The `VocabularyRescorer` compares, inside the time span of candidate transcript words (located through the token timings), the CTC score of the term against the CTC score of the words actually transcribed. It also requires a string-similarity match. If the term wins, the words are replaced by the term's **canonical spelling**.

Consequences:
- **Token timings are required.** A model family that emits no timings cannot use the session. Today that rules out Cohere (see §2).
- The CTC 110M spotter is **English-only**. #1193 reports Cyrillic speech producing false Latin-term replacements ("онлайн" → Rentvine), because "Cyrillic originals encode to `<unk>` pieces". This is fine for Biscotti's English-first meetings. It is a risk for non-English meetings run through v3/ultra.
- There is **no decode-time biasing for TDT** in v0.18.6. `CustomVocabularyTerm.tokenIds` exists ("When present, decode-time biasing can operate directly on RNNT/TDT token IDs"), but no TDT decoder code reads it. I grepped: only the CTC spotter uses `tokenIds` as a fallback. An external contributor proposed a `TdtDecisionBias` hook in [#1180](https://github.com/FluidInference/FluidAudio/issues/1180) (2026-11-20), claiming term recall rose from 31 to 40 of 55 on a held-out set. It has **no maintainer response** and no PR.

## 2. Support matrix, v0.18.6

| Model family / path | Boosting? | How |
|---|---|---|
| **Parakeet TDT batch `AsrManager`** (v2, v3, ultra, redux, phonon2, phonon25, bark3, bark3Clean, tdtCtc110m) | **Yes, manual** | Build a `VocabularyBoostingSession` and call `rescore(text:tokenTimings:audioSamples:)` on the `ASRResult`. `AsrManager` still has **no** `configureVocabularyBoosting`. This is now the documented batch pattern (see §3) |
| Parakeet TDT-CTC 110M | Yes. A "Standalone CTC Head (Beta)" reuses the model's own encoder (~1 MB extra) | Small, low-accuracy model; not a Biscotti candidate |
| **Parakeet Unified EN / Nemotron Unified (batch `UnifiedAsrManager`)** | **Yes, built in** | `configureVocabularyBoosting(vocabulary:ctcModels:config:thresholds:)`, then `transcribeDetailed(_:)` → `ASRResult` with `ctcDetectedTerms` / `ctcAppliedTerms` / `ctcReplacements`. Defaults to `VocabularyBoostingSession.itnDefaultConfig`, because Unified output is inverse-text-normalized |
| Streaming managers (`SlidingWindowAsrManager`, `StreamingUnifiedAsrManager`) | Yes, built in | Not used by Biscotti (batch only) |
| **Cohere Transcribe 03-2026 / 2.0 / 2.0 Nano (`CoherePipeline`)** | **No** | There is no vocabulary parameter or prompt-context slot, and the code has no booster for this family. The result has no timings, so the session cannot be applied. Once #1237 adds word timings, a host could feed synthetic `TokenTiming`s (one per word, leading space) to the session. This is my inference and has not been tried |
| Canary (AED) | Yes, text-only beta | `CanaryKeywordBooster.boost(transcript:audioSamples:vocabulary:)`. CTC-spots terms in the audio, then fuzzy-replaces or inserts them in the plain string ("Canary decodes autoregressively and emits no per-frame timestamps"). Its API takes a bare `String`, so in principle it would work on any engine's text, Cohere included, but it returns no timings for inserted words |

**Correction to the October research** (`specs/research/stt-engine-swap/fluidaudio/batch-api-and-output.md` §5: "The TDT batch `AsrManager` has no boosting entry point"). That is literally true, but incomplete. `VocabularyBoostingSession` was already `public` in v0.17.7, with `public init(vocabulary:ctcModels:config:)` and `public func rescore(text:tokenTimings:audioSamples:)`, so TDT batch boosting was possible then too. What misled the October research: v0.17.7's own `CustomVocabulary.md` "Usage Example" showed `AsrManager.shared` and `transcribe(audioSamples, customVocabulary:)`, and **neither exists**. v0.18.6 replaced that example with the session-based pattern below.

## 3. How it is used (TDT batch)

Verbatim from [CustomVocabulary.md "Usage Example" @ v0.18.6](https://github.com/FluidInference/FluidAudio/blob/v0.18.6/Documentation/ASR/CustomVocabulary.md#usage-example). The signatures match the source.

```swift
// 1. Load models
let asrModels = try await AsrModels.downloadAndLoad(version: .v3)
let asr = AsrManager(config: .default)
try await asr.loadModels(asrModels)
let ctcModels = try await CtcModels.downloadAndLoad(variant: .ctc110m)

// 2. Define the vocabulary (terms built in code are tokenized by the session)
let vocabulary = CustomVocabularyContext(terms: [
    CustomVocabularyTerm(text: "NVIDIA"),
    CustomVocabularyTerm(text: "TensorRT"),
])
let session = try await VocabularyBoostingSession(vocabulary: vocabulary, ctcModels: ctcModels)

// 3. Transcribe, then rescore against the same audio (16 kHz mono)
var state = TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)
let result = try await asr.transcribe(audioSamples, decoderState: &state)
let output = await session.rescore(
    text: result.text, tokenTimings: result.tokenTimings ?? [], audioSamples: audioSamples)
let text = output?.text ?? result.text  // nil: nothing replaced and nothing detected
```

Key types (source):

```swift
public struct CustomVocabularyTerm: Codable, Sendable {
    public init(text: String, weight: Float? = nil, aliases: [String]? = nil,
                tokenIds: [Int]? = nil, ctcTokenIds: [Int]? = nil, minSimilarity: Float? = nil)
}
public struct CustomVocabularyContext: Sendable {
    public init(terms: [CustomVocabularyTerm], alpha: Float = …, minCtcScore: Float = …,
                minSimilarity: Float = …, minCombinedConfidence: Float = …, minTermLength: Int = 3)
}
public struct VocabularyBoostingSession: Sendable {
    public init(vocabulary: CustomVocabularyContext, ctcModels: CtcModels,
                config: VocabularyRescorer.Config? = nil, thresholds: Thresholds = .default) async throws
    public func hasCTCRescoringCandidates(text: String, tokenTimings: [TokenTiming]) -> Bool
    public func rescore(text: String, tokenTimings: [TokenTiming], audioSamples: [Float]) async
        -> VocabularyRescorer.RescoreOutput?
    public struct Thresholds { cbw: Float?, minSimilarity: Float?, marginSeconds: Double = 0.5,
                               detectionMinScore: Float = -6.5 }
}
public struct RescoreOutput { text, replacements: [RescoringResult], wasModified, detectedTerms }
public struct RescoringResult: Codable, Sendable {
    originalWord, originalScore, replacementWord?, replacementScore?, shouldReplace, reason,
    var wordRange: Range<Int>?   // index into buildWordTimings(from: tokenTimings), pre-replacement
    var tokenRange: Range<Int>?  // index into the tokenTimings passed in
}
```

Behaviour notes that matter for a host:
- **`rescore` never throws.** "on CTC inference failure, which is logged and absorbed — boosting must never break transcription". It returns `nil` when nothing was replaced and nothing was detected.
- **Rescoring does not update timings.** The rescored text "rebuilds its text from word timings (single spaces, timing-backed words only)". `RescoringResult.wordRange` / `tokenRange` (#1176, v0.18.5) say exactly which words or tokens each replacement covers. **Inference for Biscotti:** build words from `tokenTimings` with our own grouper, then for each `shouldReplace` result, replace the words in `wordRange` with one word spanning the first word's start to the last word's end, using the canonical text. Do not take `output.text` as the transcript. Keep punctuation (#1088 now "Keeps punctuation around replacements").
- **Terms built from plain strings work.** `CustomVocabularyTerm(text:)` is tokenized with the CTC tokenizer at session init (#851; earlier this path "was a silent no-op"). `tokenizer.json` must sit next to the CTC models when they are loaded from a custom directory (#1114, fixed v0.18.3).
- **Short terms are dropped.** `minTermLength` defaults to **3** in code; the doc says 4. Biscotti keeps attendee first names of 2 or more characters (`VocabularyLimits.minNameLength = 2`), so 2-letter names would be skipped silently (logged at debug).
- **Vocabulary-size tuning kicks in.** Defaults depend on term count (`ContextBiasingConstants.rescorerConfig(forVocabSize:)`): ≤10 terms use `minSimilarity` 0.50 **with** the acoustic "spotter rescue"; 11–100 terms use 0.55 and the rescue is off ("The rescue only runs for vocabularies of at most … (10) terms"). Biscotti's effective vocabulary is up to 40 terms, so typical meetings land in the 11–100 bucket: string similarity must find the candidate, and badly mangled terms are not rescued.
- **Thresholds trade recall for precision.** "The defaults favour recall … For dictation, where a wrong replacement costs more than a miss, `cbw: 0, minSimilarity: 0.7` replaces far fewer correctly heard words (#967)". Measured on 13 clips with a 12-term list: the defaults made three wrong swaps (`twist` → `Tuist`, `analytics` → `Qualtrics`, `Xcode` → `Codex`); `cbw: 0, minSimilarity: 0.7` made none "and kept three of the nine corrections the defaults made".
- **Aliases.** `aliases:` lets a term match known misspellings ("Mac OS" → "macOS"). Biscotti's vocabulary has no alias concept today.

## 4. Cost

From [CustomVocabulary.md](https://github.com/FluidInference/FluidAudio/blob/v0.18.6/Documentation/ASR/CustomVocabulary.md) ("Approach 2: Separate CTC Encoder (Stable)"), which is the path for every 0.6B TDT model:

| | TDT only | TDT + CTC 110M |
|---|---|---|
| Extra download | — | 97.5 MB (`parakeet-ctc-110m-coreml`; license appears to be CC-BY-4.0 per [third-party listing](https://mixpeek.com/model/FluidInference/parakeet-ctc-110m-coreml) and [NVIDIA NGC](https://catalog.ngc.nvidia.com/orgs/nvidia/nemo/models/parakeet-tdt_ctc-110m/-/model-card/safety-and-security); I could not open the HF card, because huggingface.co is blocked in this session) |
| Peak RAM (iPhone 17 Pro) | "~66 MB" | "~130 MB" |
| RTFx (earnings benchmark, TDT v2, ~15 s clips) | — | "25.98x" combined |

The doc's "Frame Rate: ~40ms per frame" claim for the TDT encoder contradicts the code (`ASRConstants.secondsPerEncoderFrame = 0.08`). Treat the doc's numbers as indicative.

**Long-form (1-hour) cost is not published. Everything below is inference from the code.**
- `rescore` takes the **whole recording as `[Float]`**: 1 h × 16 kHz × 4 B ≈ **230 MB**. The TDT URL path is disk-backed and never holds the whole file, so boosting adds this.
- The CTC spotter processes audio in 15 s chunks with a 2 s overlap (`CtcKeywordSpotter`: `chunkOverlapSamples = 32_000`). It concatenates log-probs into one `[[Float]]` (T × 1025). Assuming 80 ms frames (FastConformer 8× subsampling, the same as TDT), that is 45,000 × 1025 × 4 B ≈ **185 MB** for one hour.
- Runtime: one extra CTC 110M encoder pass over the hour. That is probably tens of seconds on Apple Silicon, but measure it in the live test.
- Every published accuracy number comes from **~15 s clips** (earnings22-kws: 771 files, 11,564 s; 13 dictation clips; LibriSpeech; Common Voice). **No one has published boosting results on hour-long or meeting audio.**

## 5. Quality evidence and open problems

- **FluidAudio benchmark** ([Benchmarks.md "Transcription with Keyword Boosting"](https://github.com/FluidInference/FluidAudio/blob/v0.18.6/Documentation/Benchmarks.md)), earnings22-kws, TDT v2 + CTC 110M: "Average WER: 15.00%", "Dict Pass (Recall): 1299/1308 (99.3%)", "Vocab Precision: 99.3% (TP=1068, FP=8)", "Vocab Recall: 85.2%". There is no without-boosting baseline in the same table, so the WER gain is not shown. The 99.3% "Dict Pass" uses a lenient detection definition.
- **Independent re-measurement, [#1151](https://github.com/FluidInference/FluidAudio/issues/1151)** (open; reporter plus maintainer, 2026-11): TDT v3 batch + `VocabularyBoostingSession` with a 51-term personal list, on 500 real dictations, compared v0.17.7 with v0.18.3.
  - Run-to-run nondeterminism in boosted text dropped from "36 of 500" to "0 of 500".
  - Median `rescore` time dropped from "281 ms" to "77 ms".
  - Cause found: on v0.17.4 the CTC output "was blank on every frame". On M1/M4 + macOS 27.0.1, CTC mel on the ANE gave all-blank frames until #1079 (v0.18.1). So **boosting was effectively broken on some machines before v0.18.1.**
  - Wrong swaps remain. "I like designer brands." → "designer beads." On a Common Voice "exam" at the strongest setting (cbw 4.5 / minSimilarity 0.5), after the #1152 and #1153 fixes, wrong lookalike swaps were "319 → 305" while "977" fixes were caught. Remaining open cases: `months. → Monte`, `check → Shiv`, `ahead → beads`.
- **[#1193](https://github.com/FluidInference/FluidAudio/issues/1193)** (open, Backlog): non-Latin speech gets Latin replacements. The CLI ignored vocabulary-level thresholds (a fix was committed in #1197, v0.18.5: "Honor the vocabulary similarity floor in batch transcription").
- Several vocabulary defaults changed inside v0.18.x patch releases (see [stability-and-releases.md §2](./stability-and-releases.md#2-breaking-and-behaviour-changes-that-matter-to-a-batch-asr-host)). Behaviour is still moving.

## 6. What this means for Biscotti (inference)

1. **FluidAudio + Parakeet (TDT or Unified) can take Biscotti's vocabulary. Cohere cannot** (no timings, no booster) until #1237 lands. Even then, the host would have to adapt the session to Cohere output. This is an asymmetry to weigh in the model shortlist: a Cohere pick would ship, like Apple, without custom vocabulary.
2. Vocabulary would be a **separate, optional post-pass** behind the XPC boundary: `XPCProcessRequest.customVocabulary: [String]` → `CustomVocabularyTerm(text:)`. It would not need an XPC interface change. It needs one extra model component (CTC 110M) in the download flow.
3. Because rescoring runs after decoding, a vocabulary change could in principle re-run only the CTC pass over stored audio and token timings, with no re-decode. Biscotti's current "re-transcribe on association change" path would still work. This is a possible optimisation, not a requirement.
4. Quality is unproven on meetings. The live test should measure boosted vs unboosted Parakeet on the 16 meetings with Biscotti's real per-meeting vocabularies. Count both fixed term errors and new wrong swaps, because #1151 shows wrong swaps are real. Start from the conservative thresholds (`cbw: 0, minSimilarity: 0.7`) as well as the defaults.
5. Recheck the 2-character name filter (`minTermLength` 3) against Biscotti's `minNameLength = 2`.

## Sources

- FluidAudio source @ [v0.18.6](https://github.com/FluidInference/FluidAudio/tree/v0.18.6) and [v0.17.7](https://github.com/FluidInference/FluidAudio/tree/v0.17.7), from a local clone: `ASR/Parakeet/SlidingWindow/CustomVocabulary/**`, `ASR/Parakeet/Unified/UnifiedAsrManager.swift`, `ASR/Parakeet/SlidingWindow/SlidingWindowAsrManager.swift`, `ASR/Canary/CanaryKeywordBooster.swift`, `ASR/Cohere/*`, `Shared/ASRConstants.swift`.
- [Documentation/ASR/CustomVocabulary.md @ v0.18.6](https://github.com/FluidInference/FluidAudio/blob/v0.18.6/Documentation/ASR/CustomVocabulary.md) and [@ v0.17.7](https://github.com/FluidInference/FluidAudio/blob/v0.17.7/Documentation/ASR/CustomVocabulary.md) (stale usage example).
- [Documentation/Benchmarks.md @ v0.18.6](https://github.com/FluidInference/FluidAudio/blob/v0.18.6/Documentation/Benchmarks.md), "Transcription with Keyword Boosting".
- Issues [#1151](https://github.com/FluidInference/FluidAudio/issues/1151), [#1193](https://github.com/FluidInference/FluidAudio/issues/1193), [#1180](https://github.com/FluidInference/FluidAudio/issues/1180), fetched 2026-12-08.
- [FluidAudio releases v0.18.0–v0.18.6](https://github.com/FluidInference/FluidAudio/releases).
- [arXiv:2406.07096](https://arxiv.org/abs/2406.07096), NeMo CTC-based word spotter (the method's basis, per the docs).
- Biscotti: `Packages/BiscottiKit/Sources/Vocabulary/VocabularyLimits.swift`, `Packages/Transcription/Sources/Transcription/XPCProcessRequest.swift`.
