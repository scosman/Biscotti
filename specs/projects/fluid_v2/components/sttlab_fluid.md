---
status: complete
---

# Component: STTLab Fluid Test (`experiments/STTLab`)

The model test (functional spec §8) on the existing run 1 workspace (`~/STTLabData/run1`: 16 meetings, 13.4 h, with Whisper, SpeakerKit diarization and the reference already computed). Everything runs on the home Mac. No runner Mac and no runner app.

## 1. Changes at a Glance

| Change | Where | Stage |
|---|---|---|
| `sttlab fluid` (run a Fluid model through the production code) | `Sources/sttlab/FluidCommand.swift`, `Sources/STTLabHome/FluidRunner.swift` | 2 |
| `sttlab fluid-load` (cold/warm load probe) | same files | 2 |
| `sttlab nemotron-probe` + `scripts/build_fluidaudiocli.sh` | `Sources/STTLabHome/NemotronProbe.swift` | 2 |
| Analysis challenger slot (Apple or a Fluid run) | `STTLabAnalysis`, `STTLabHome/Analyze*`, `scripts/judge/*` | 2 |
| `--segment-params` for segment tuning | `analyze prep` | 2 |
| Repeated-run stability flag | `STTLabAnalysis/Flags.swift` | 2 |
| Cohere run | no code beyond its catalog entry | 3 |
| Results write-up and lock | `specs/projects/fluid_v2/results/` | 2–4 |

`Package.swift` is unchanged apart from the existing `Transcription` path dependency, which now brings FluidAudio. STTLab code imports `@_spi(STTLab) import Transcription` and never imports FluidAudio directly.

## 2. `sttlab fluid`

```
sttlab fluid --workspace "$WS" --method parakeet-ultra-v1 [--mel-chunk-context on|off] [--meetings m01,m02] [--force]
```
- **Run tag:** `<method>`, or `<method>+mcc-on` / `+mcc-off` when the override is given (Ultra A/B, functional spec §8.2). The override builds `model.with(melChunkContext:)` (SPI, `fluid_engine.md` §12).
- **Input:** each meeting's merged WAV from `bundle/meetings/<mid>/<audioFile>`. The bundle was built with the production `AudioMerger`, so the samples match what the engine gets in the app.
- **Per meeting, in manifest order:** `FluidSTT.transcribe(samples:model:status:)` exactly as the engine calls it (download if missing, load, decode, unload, word building, language label). One load per meeting, as in production, which gives a load time per meeting.
- **Memory:** the existing `MemorySampler` around each call (peak process footprint).
- **Resume:** existing `RunnerResume` semantics; `--force` re-runs completed meetings.
- **Output:** `home/fluid/<runTag>/<mid>.json`:

```swift
public struct FluidRunOutput: Codable, Sendable {
    var schemaVersion: Int                 // SchemaVersions.fluid = 1
    var meetingID: String
    var status: RunStatus
    var runTag: String, methodID: String
    var modelRevision: String, fluidAudioVersion: String   // "0.18.6"
    var settings: [String: String]         // melChunkContext, precision, version
    var machine: MachineInfo
    var loadSeconds: Double?, decodeSeconds: Double?       // from FluidTranscript
    var audioDurationSeconds: Double
    var memory: MemoryReport?
    var transcript: FluidTranscript?       // raw tokens + words + language (unsegmented)
    var error: ErrorInfo?
}
```
Segmenting and bridging are **not** applied here. The analysis applies them from the saved words, so segment tuning never needs a re-decode (§6).

## 3. `sttlab fluid-load` (first-load compile)

```
sttlab fluid-load --method parakeet-ultra-v1
```
Loads and unloads the model once in a fresh process and prints and appends `{runTag, loadSeconds, timestamp}` to `home/fluid/load_times.json`. The runbook (`NOTES.md`):
1. Before the first `sttlab fluid` run of a model: `fluid-load` once (the download plus the **cold** compile; the download is timed separately inside `ensureDownloaded`).
2. `fluid-load` again: a new process with the same bundle id (`sttlab`). If it's close to the in-process warm loads from `sttlab fluid`, the compile cache survives across processes, and the warm-up (architecture A6) is worth keeping.

The XPC-specific check is manual test `tx_fluid_first_load` (stage 6).

## 4. Analysis Challenger Slot

The analysis compares one **challenger** with Whisper and the reference. Run 1 used Apple as the only challenger.

```
sttlab analyze prep  --workspace "$WS" --challenger fluid:parakeet-ultra-v1 [--segment-params gap=3,sentence=8,max=30] --analysis-dir "$WS/analysis-ultra"
sttlab analyze prep  --workspace "$WS" --challenger apple --results "$WS/bundle-results-macos27" --analysis-dir ...   # unchanged behaviour
sttlab analyze final --workspace "$WS" --analysis-dir "$WS/analysis-ultra" ...
```
- `--challenger` defaults to `apple`, so the run 1 commands in `how_to_retest.md` still work.
- **Loader:** `ChallengerSource` with `.apple(resultsDir)` and `.fluid(runTag, Parameters)`. The Fluid loader reads `FluidRunOutput`, calls `FluidResultBridge.results(from:parameters:)` (production code), and feeds the `[TranscriptionResult]` through the same paths Whisper output takes today: words for WER and alignment, and `SpeakerAlignment` with the saved `home/diarization/<mid>.json`. Speaker agreement and timing are computed exactly as for Apple.
- **Rename:** `EngineID.apple` becomes `.challenger` (raw value `"challenger"`; decoding also accepts `"apple"`). Report rendering takes the challenger's display name (`"Apple Speech"`, `"Parakeet Ultra"`, `"Parakeet v3"`, `"Cohere Nano"`, `"Nemotron (probe)"`).
- **Judge files:** in `disagreement_report.json` and the judge inputs, field `apple` becomes `challenger`, and decision `apple_wins` becomes `challenger_wins`. `merge_decisions.py`, `split_batches.py`, `categorize.py` and `LLMDecisionValue` accept the legacy names. `prompts/region_judge.md` is updated by substitution only (same instructions and severities), so med + high counts stay comparable with run 1.
- **Reuse:** `merge_decisions.py` already matches decisions by content (same challenger, Whisper and reference text, start within 3 s). The new `--from <judge_work_dir>` (repeatable) option lets a run reuse decisions from **any** earlier challenger's judge work. A region where Parakeet v3 says the same as Ultra (or as Apple) needs no new judging. Re-running analysis with other segment parameters changes no text, so it needs no judging at all.
- **Flags:** adds `repeatedRun(engine:, words:, count:, at:)`: a run of ≥ 8 words repeated ≥ 3 times, using the same pure `CohereLoopGuard` detector the engine uses. The existing `droppedStretch` (≥ 30 s gap) and `emptyResult` flags apply to the challenger unchanged.

## 5. Nemotron Probe (functional spec §8.3)

- `scripts/build_fluidaudiocli.sh`: clones FluidAudio at the pinned tag (`0.18.6`) into `experiments/STTLab/build/FluidAudio` (git-ignored) and runs `swift build -c release --product fluidaudiocli`. It runs as a human on the Mac, like `package_runner.sh`.
- `sttlab nemotron-probe --workspace "$WS" --cli <path>`: for each meeting, runs `fluidaudiocli transcribe <merged.wav> --model-version nemotron-unified --output-json <tmp>` through `Process`. It times the run, parses `TranscriptionJSONOutput.wordTimings`, and writes a `FluidRunOutput` with `runTag = "nemotron-probe"`. In that output, `tokens` is empty, `words` are the CLI's words with `probability = 1.0`, and `language` comes from `FluidLanguageLabeler` with Nemotron's 25 languages.
- **Limitation, recorded with the results:** the CLI's word merge can't apply our punctuation end rule (the CLI gives words, not pieces), and Nemotron's word ends are estimated. Its speaker agreement is therefore a slightly pessimistic estimate. A clear win would still show, which is all the probe needs (§8.3).
- Model files go to FluidAudio's default cache (probe only, never the app's folder). Memory is sampled around the child process with the existing sampler's process list.
- Analysis: `--challenger fluid:nemotron-probe`.

## 6. Segment Tuning (architecture A7)

A one-time task done by Claude in Claude Code once the Ultra and v3 runs exist. No runtime setting and no app task.
1. For 4 meetings (2 × 30 min, 2 × 60 min, with 2 to 6+ speakers), run `analyze prep` with the placeholder `Parameters.tuned` and 2–3 alternatives (for example a gap of 2 / 3 / 5 s, sentence minimum 5 / 8 / 12 s, cap 20 / 30 s), each into its own analysis folder.
2. Compare:
   - the `SegmentStats` (median / p90 / max length and word count) for each set against Whisper's for the same meetings;
   - the rendered transcripts (`TranscriptWriter` output, with speakers), read directly: paragraph breaks at natural points, no mid-sentence breaks inside one speaker's turn, no wall-of-text segments.
3. Pick one set, set it as `FluidSegmenter.Parameters.tuned` in `Packages/Transcription` (one commit with unit tests updated if they reference `tuned`), and write the reasoning and stats to `results/segmenting.md`.
4. Re-run `analyze final` for every Fluid run with the tuned set, so the reported speaker metrics use the shipped constants.

## 7. Runbook and Order

Added to `experiments/STTLab/NOTES.md` as a "Fluid models" section:

**Stage 2**
1. `sttlab fluid-load --method parakeet-ultra-v1` twice (§3); then `sttlab fluid --method parakeet-ultra-v1`.
2. `sttlab fluid --method parakeet-ultra-v1 --mel-chunk-context on` (A/B; the default is off for this model family in 0.18.6).
3. `fluid-load`, then `fluid`, for `parakeet-v3-v1`.
4. `build_fluidaudiocli.sh`, then `sttlab nemotron-probe`.
5. `analyze prep` per run tag, then judge (reuse with `--from`), then `analyze final`.
6. Segment tuning (§6), then re-run `analyze final`.
7. Interim write-up: `results/parakeet.md` (Ultra A/B winner, v3, Nemotron probe verdict).

**Stage 3** (after the Cohere release): `fluid-load` / `fluid` / analyze / judge for `cohere-nano-v1`.

**Stage 4:** `results/overview.md` with the pass/fail table (§8) and the user's lock decision.

## 8. Results Format

`specs/projects/fluid_v2/results/overview.md` (no meeting content, as in the Apple validation). One row per candidate plus Whisper and Apple (run 2 numbers):

| Metric | Source |
|---|---|
| WER pooled; per meeting range; S/D/I | `analyze final` |
| LLM med + high mistakes; high only; with and without technical terms | judging (`categorize.py` for terms) |
| Speaker agreement (time and word) vs reference | `SpeakerAgreement` |
| Word timing error vs reference (median, p90) | `Timing.swift` |
| RTF, decode time per audio hour | `FluidRunOutput` |
| Peak memory | `MemoryReport` |
| Load: cold, warm in-process, warm new process | §3 |
| Stability: 16/16, flags (`droppedStretch`, `repeatedRun`, `emptyResult`), errors | flags |
| Language label per meeting (all expected `en`) | `FluidTranscript.language` |
| Language coverage | catalog (not measured) |
| **Pass/fail per criterion** (functional spec §8.4) | derived |

## 9. Tests (`swift test --package-path experiments/STTLab`; hooks-mcp `test_sttlab`)

- `FluidRunOutput` encode/decode; schema version.
- Challenger loading from a small synthetic `FluidRunOutput` (bridged words → `EngineTranscript`; speaker alignment against a synthetic diarization fixture).
- Legacy decoding: `"apple"` engine id, `apple_wins` decisions.
- Nemotron CLI JSON parsing (fixture copied from the 0.18.6 output format).
- `repeatedRun` flag on synthetic transcripts.
- `--segment-params` parsing.
- Python: `merge_decisions.py --from` matching across two judge folders, checked manually on a two-folder fixture (STTLab has no Python test runner).
