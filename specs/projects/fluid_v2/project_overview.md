---
status: complete
---

# Fluid v2: FluidAudio Transcription Backend

Add a FluidAudio backend (https://github.com/FluidInference/FluidAudio) as two
new local speech-to-text engines (Cohere Nano and Parakeet Ultra), bringing the
total to four.

## Goals

- **FluidAudio backend.** Like how we did with Apple: all transparent to the
  app, all behind the XPC boundary.
- **UX:** use existing ones to drive decisions. It's just another model option.
  Same UI, same downloads folder/UI, etc.
- **Model: open.** We have a research phase and a live test phase in the plan to
  compare a few. Parakeet v3 and Cohere Transcribe 2.0 full/nano are in
  contention, as are others. Research first: which are promising based on web
  knowledge.
- **Cohere 2.0:** we're aware we may need to wait for a later FluidAudio
  release, e.g. https://github.com/FluidInference/FluidAudio/issues/1237 (native
  word timestamps). We assume that comes; it is not a blocker to speccing and
  getting started. The phase plan should take that into account.
- We can learn from the last spec on FluidAudio
  (`specs/projects/fluid_audio_engine/`) and should read it, but it was written
  before the Apple engine was added, so it's out of date.
- **XPC interface:** I want to review any changes to the XPC interface. Hopefully
  minimal or none.

## Phasing

The implementation plan is phased. Generally:

1. **Research models.** Next, during speccing, before the functional spec.
2. **Rest of speccing.**
3. **Implementation:** build a production-quality FluidAudio backend.
4. **Test phase:** confirm the model choice holds on real timings, quality and
   hardware. Ideally CLI-based. Requires Mac hardware. Locks the model.
5. **Integration phase:** UI, add to the app.

For the test phase: reuse the test setup we already have if possible. What did
we use for the Apple project?

## Notes from the initial look (agent)

- **Test harness to reuse:** the Apple project was gated by `experiments/STTLab`
  (spec: `specs/projects/apple_stt_validation/`). It is CLI-based (`sttlab
  select/confirm/bundle/whisper/diarize/reference/analyze`). It has a 16-meeting
  (13.4 h) workspace with Whisper, SpeakerKit diarization and an OpenRouter SOTA
  reference already computed, plus WER, speaker-alignment, speed, memory and
  LLM-judged disagreement reports, and a re-test guide
  (`results/how_to_retest.md`). FluidAudio runs on macOS 14+, so a FluidAudio
  runner can run on the home Mac (macOS 15); no separate runner Mac is needed.
- **XPC interface:** the `@objc` `TranscriberServiceProtocol` takes JSON-encoded
  request blobs (`XPCProcessRequest` carries a `TranscriptionConfig`;
  `XPCDownloadRequest` carries `ModelComponent`s). A new engine likely needs only
  new enum cases inside those payloads (`SpeechEngine`, `TranscriptionMethod`,
  `ModelComponent`), with no `@objc` signature change. To confirm in the
  architecture step.
- **Issue #1237 status (2026-12-08):** open. Cohere 2.0 word timestamps
  (alignment heads) are not exported in FluidAudio v0.18.6. The linked PR #1239
  (merged) fixed only IOSurface draining and cancellation, not timestamps.
