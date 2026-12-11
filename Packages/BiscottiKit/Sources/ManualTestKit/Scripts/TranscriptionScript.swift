/// The Transcription manual test script.
///
/// Covers Whisper model download/cache steps, AI-test tracker, Apple Speech
/// engine hardware spike steps, and Fluid engine (Cohere Nano + Parakeet Ultra)
/// download/transcribe/delete validation.
public extension TestScript {
    /// Transcription test script — covers model download and cache verification,
    /// the automated AI test outcome, Apple Speech engine validation, and Fluid
    /// engine (Cohere Nano, Parakeet Ultra) end-to-end checks.
    static let transcription = TestScript(
        id: "transcription",
        title: "Transcription",
        steps: [
            .action(
                id: "tx_clear_cache",
                label: "Clear model cache (delete downloaded models)",
                run: { _ in /* wired by the app target */ }
            ),
            .action(
                id: "tx_model_download",
                label: "Download Whisper model (shows status)",
                run: { _ in /* wired by the app target */ }
            ),
            .humanQuestion(
                id: "tx_model_disk",
                prompt: "While downloading, did the status message update through the "
                    + "stages (\"Downloading speech-to-text model\", then \"Downloading "
                    + "speaker ID model\")? If you skipped Clear cache and the models "
                    + "were already cached, it checks for model updates and finishes "
                    + "with no status message — that is expected; mark Pass."
            ),
            .humanQuestion(
                id: "tx_ai_test_passed",
                prompt: "Run `make test-ai` (downloads models; runs the automated "
                    + "transcription / diarization / custom-vocab quality tests). "
                    + "Did all AI tests pass?"
            ),

            // MARK: - Apple Speech engine steps (Phase 2 hardware spike)

            .action(
                id: "tx_apple_status",
                label: "Apple Speech: check availability and asset status",
                run: { _ in /* wired by the app target */ }
            ),
            .action(
                id: "tx_apple_install",
                label: "Apple Speech: install assets for en_US",
                run: { _ in /* wired by the app target */ }
            ),
            .action(
                id: "tx_apple_transcribe",
                label: "Apple Speech: transcribe 3-speaker fixture via XPC",
                run: { _ in /* wired by the app target */ }
            ),
            .humanQuestion(
                id: "tx_apple_no_prompt",
                prompt: "Did the Apple Speech steps above (status, install, transcribe) "
                    + "run with no permission prompt?"
            ),
            .humanQuestion(
                id: "tx_apple_output_ok",
                prompt: "In the Biscotti app, with Apple Speech as the model, transcribe "
                    + "a recording. Is the transcript readable with plausible speaker turns?"
            ),

            // MARK: - Cohere Nano engine steps

            .action(
                id: "tx_fluid_cohere_download",
                label: "Cohere Nano: download model via XPC (shows status)",
                run: { _ in /* wired by the app target */ }
            ),
            .humanQuestion(
                id: "tx_fluid_cohere_first_load",
                prompt: "After the Cohere Nano download completed, the XPC service should "
                    + "have warmed up the model (Neural Engine compile). Did the status show "
                    + "\"Preparing speech-to-text model\" and complete without error? "
                    + "(If the model was already cached, the warm-up is skipped — mark Pass.)"
            ),
            .action(
                id: "tx_fluid_cohere_transcribe",
                label: "Cohere Nano: transcribe 3-speaker fixture via XPC",
                run: { _ in /* wired by the app target */ }
            ),
            .humanQuestion(
                id: "tx_fluid_cohere_output_ok",
                prompt: "Is the Cohere Nano transcript readable with plausible speaker turns? "
                    + "Review the full transcript shown above — check that the text makes "
                    + "sense, speaker labels alternate reasonably, and the segment count "
                    + "is plausible for the fixture length."
            ),

            // MARK: - Parakeet Ultra engine steps

            .action(
                id: "tx_fluid_parakeet_download",
                label: "Parakeet Ultra: download model via XPC (shows status)",
                run: { _ in /* wired by the app target */ }
            ),
            .humanQuestion(
                id: "tx_fluid_parakeet_first_load",
                prompt: "After the Parakeet Ultra download completed, the XPC service should "
                    + "have warmed up the model (Neural Engine compile). Did the status show "
                    + "\"Preparing speech-to-text model\" and complete without error? "
                    + "(If the model was already cached, the warm-up is skipped — mark Pass.)"
            ),
            .action(
                id: "tx_fluid_parakeet_transcribe",
                label: "Parakeet Ultra: transcribe 3-speaker fixture via XPC",
                run: { _ in /* wired by the app target */ }
            ),
            .humanQuestion(
                id: "tx_fluid_parakeet_output_ok",
                prompt: "Is the Parakeet Ultra transcript readable with plausible speaker "
                    + "turns? Review the full transcript shown above — check that the "
                    + "text makes sense, speaker labels alternate reasonably, and the "
                    + "segment count is plausible for the fixture length."
            ),

            // MARK: - Parakeet vocabulary boosting

            .humanQuestion(
                id: "tx_fluid_parakeet_vocab",
                prompt: "With Parakeet selected and custom vocabulary on, add a term that "
                    + "sounds like common words (e.g. a made-up company name). Transcribe "
                    + "the 3-speaker sample or a short recording that says the term. Does "
                    + "the transcript show the term directly (HIGH confidence) or as "
                    + "(original/term) where the engine was unsure (LOW confidence)? Does "
                    + "the meeting summary read cleanly with no (A/B) markers?"
            ),
            .humanQuestion(
                id: "tx_fluid_parakeet_ctc_upgrade",
                prompt: "With Parakeet already installed and vocabulary on, delete the CTC "
                    + "model folder (models/FluidInference/parakeet-ctc-110m-coreml/) and "
                    + "transcribe. Does the CTC model download during the job (status "
                    + "message: \"Downloading custom vocabulary model\") and the job "
                    + "complete with vocabulary applied?"
            ),

            // MARK: - Fluid engine re-transcribe

            .humanQuestion(
                id: "tx_fluid_retranscribe",
                prompt: "In the Biscotti app, open an existing meeting that was transcribed "
                    + "with Whisper. Use the Re-transcribe submenu to re-transcribe it with "
                    + "Cohere Nano, then again with Parakeet Ultra. For each: does a new "
                    + "transcript appear with the correct engine shown in the version picker "
                    + "(\"cohere-nano-v1\" / \"parakeet-ultra-v2\")? Is the text readable?"
            ),

            // MARK: - Fluid engine delete steps

            .action(
                id: "tx_fluid_cohere_delete",
                label: "Cohere Nano: delete model files",
                run: { _ in /* wired by the app target */ }
            ),
            .action(
                id: "tx_fluid_parakeet_delete",
                label: "Parakeet Ultra: delete model files",
                run: { _ in /* wired by the app target */ }
            )
        ]
    )
}
