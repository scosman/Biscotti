---
status: done
---

# Phase 3: STTLab Fluid Tooling

## Overview

Build the STTLab commands and analysis infrastructure needed to run Fluid models on the existing run 1 workspace, compare them against Whisper and Reference, and perform segment tuning. This is tooling only -- the actual model runs (Phase 4) are a later, human-attended step.

## Steps

1. **SchemaVersions: add `fluid` constant.** `SchemaVersions.fluid = 1` in `STTLabCore`.

2. **`FluidRunOutput` schema.** New file `Sources/STTLabCore/FluidRunOutput.swift` with the struct from `sttlab_fluid.md` section 2: `schemaVersion`, `meetingID`, `status`, `runTag`, `methodID`, `modelRevision`, `fluidAudioVersion`, `settings`, `machine`, `loadSeconds`, `decodeSeconds`, `audioDurationSeconds`, `memory`, `transcript` (the `@_spi(STTLab)` `FluidTranscript`), `error`.

3. **`FluidRunner`.** New file `Sources/STTLabHome/FluidRunner.swift`. Per-meeting runner following the WhisperRunner pattern: consent gate, load bundle, iterate meetings, call `FluidSTT.transcribe(samples:model:status:)`, save `FluidRunOutput` to `home/fluid/<runTag>/<mid>.json`. Handles `--force`, `--meetings`, `--mel-chunk-context` override (builds model via a copy with overridden field). One load per meeting (FluidSTT already manages load/unload). Memory sampling around each call. Run tag: `<methodID>` or `<methodID>+mcc-on`/`+mcc-off`.

4. **`FluidLoadProbe`.** New file `Sources/STTLabHome/FluidLoadProbe.swift`. Loads and unloads a model once, appends `{runTag, loadSeconds, timestamp}` to `home/fluid/load_times.json`.

5. **`FluidCommand.swift` (CLI).** New file `Sources/sttlab/FluidCommand.swift` with two subcommands: `sttlab fluid` (delegates to FluidRunner) and `sttlab fluid-load` (delegates to FluidLoadProbe). Register them in `STTLabCLI.swift`.

6. **`FluidModel.with(melChunkContext:)`.** Add a SPI method on `FluidModel` in `Packages/Transcription` that returns a copy with the `melChunkContext` field overridden.

7. **Analysis challenger slot: `EngineID` and `ChallengerSource`.** Rename `EngineID.apple` to `.challenger`, keeping legacy `"apple"` decoding. Add a `ChallengerSource` enum (`.apple(resultsDir)`, `.fluid(runTag, FluidSegmenter.Parameters)`) with a loader that returns an `EngineTranscript`. The Fluid loader reads `FluidRunOutput`, calls `FluidResultBridge.results(from:parameters:)`, then builds `EngineWord` arrays the same way Whisper output does (via the WhisperKit `TranscriptionResult` bridge).

8. **Analysis plumbing: `MeetingInputs.challenger`.** Replace `MeetingInputs.apple` with generic `challenger` (keep `appleResult` and `appleRunStats` as optional fields for the apple source). Update `AnalyzeInputs.load` to accept a `ChallengerSource` and load accordingly. Update `AnalyzePrepPipeline`, `AnalyzeFinalPipeline`, and `AnalyzePipeline` to use `challenger` instead of `apple`.

9. **Disagreement report and decision renames.** In `DisagreementReport.swift`: rename the `apple` field in `DisagreementEntry` to `challenger`, rename `apple_wins` to `challenger_wins` in `LLMDecisionValue`. In `DecisionParser`, accept both legacy (`apple`, `apple_wins`) and new names. Update `EngineDescriptions` to hold a `challenger` description. Update LLM instructions template to use `challenger`. Update all aggregator types (`LLMJudgement`, `MeetingLLMCounts`, `ParsedDecision`, `MistakeEntry`) from apple-specific to challenger-specific. Update `MarkdownRenderer` to use the challenger display name.

10. **`--challenger` and `--segment-params` on `analyze prep`.** Add `--challenger` (default `apple`) and `--segment-params` (format `gap=3,sentence=8,max=30`) options to `AnalyzePrepCommand`. Parse and pass through to the pipeline.

11. **`--from` on `merge_decisions.py`.** Add a repeatable `--from <judge_work_dir>` option to pool decisions from multiple judge work directories, so a Fluid run can reuse Apple or other Fluid decisions.

12. **`repeatedRun` flag.** In `Flags.swift`, add a `.repeatedRun(engine:, runLength:, repeatCount:, at:)` case. The detector scans for a run of >= 8 words repeated >= 3 consecutive times. This is the same pure algorithm the engine's `CohereLoopGuard` will reuse later (stage 3).

13. **`NemotronProbe`.** New file `Sources/STTLabHome/NemotronProbe.swift`: for each meeting, runs FluidAudioCLI via `Process`, parses the JSON output, writes a `FluidRunOutput` with `runTag = "nemotron-probe"`. CLI subcommand `sttlab nemotron-probe` in FluidCommand.swift.

14. **`build_fluidaudiocli.sh`.** New script `scripts/build_fluidaudiocli.sh`: clones FluidAudio at the pinned tag into `build/FluidAudio` (git-ignored), runs `swift build -c release --product fluidaudiocli`.

15. **NOTES.md runbook.** Add a "Fluid models" section to the existing `NOTES.md` with the stage 2 runbook from `sttlab_fluid.md` section 7.

16. **`--challenger` on `analyze final`.** Add `--challenger` to `AnalyzeFinalCommand` and pass through. Update the final pipeline to load decisions accordingly.

## Tests

- `FluidRunOutputTests`: encode/decode round-trip, schema version.
- `ChallengerSourceTests`: Fluid loader on a synthetic `FluidRunOutput` -- bridged words produce `EngineTranscript`; speaker alignment against a synthetic diarization fixture.
- `LegacyDecodingTests`: `"apple"` engine id decodes as `.challenger`; `apple_wins` decisions decode as `.challengerWins`.
- `RepeatedRunFlagTests`: synthetic word lists with 8-word run repeated 3 times detected; 7-word run not flagged; non-consecutive repetitions not flagged.
- `SegmentParamsParsingTests`: `--segment-params gap=3,sentence=8,max=30` parses correctly; missing keys error.
- `NemotronProbeTests`: JSON parsing of a fixture copied from the FluidAudioCLI 0.18.6 output format.
- Existing tests updated for the apple -> challenger rename.
