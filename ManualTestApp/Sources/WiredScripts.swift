import AppKit
import AppLinks
import AudioCapture
import Foundation
import LocalLLM
import ManualTestKit
import os
import Transcription

/// Derives runnable versions of the ManualTestKit canonical scripts by mapping
/// over their steps and replacing only the placeholder closures with real
/// AudioRecorder and Transcriber calls.
///
/// All heavyweight objects (AudioRecorder, Transcriber) are created once and
/// shared across steps via captured references.
enum WiredScripts {
    /// Returns wired copies of all canonical scripts, ready for the runner.
    static func all() -> [TestScript] {
        allScripts.map { script in
            switch script.id {
            case "audio_capture":
                wireAudioCapture(script)
            case "transcription":
                wireTranscription(script)
            case "local_llm":
                wireLocalLLM(script)
            case "app_urls":
                wireAppURLs(script)
            default:
                script
            }
        }
    }

    // MARK: - Shared state

    /// The recorder for the current recording run. `AudioRecorder` is
    /// single-use (reuse throws `recorderConsumed`), so a fresh one is
    /// created on `ac_start_recording` and discarded on `ac_stop_recording`,
    /// or owned by a route-supervisor scenario while it runs. The lock just
    /// guards hand-off between the steps.
    private static let activeRecorder = OSAllocatedUnfairLock<ActiveRecording?>(
        initialState: nil
    )

    private struct ActiveRecording {
        let recorder: AudioRecorder
        /// A scenario owns it: Start and Stop Recording leave it alone.
        let isScenario: Bool
    }

    /// Start or Stop Recording pressed while a scenario records.
    private struct ScenarioRecordingError: LocalizedError {
        var errorDescription: String? {
            "A route-supervisor scenario is recording: press Stop on that scenario first."
        }
    }

    /// Shared transcriber instance (actor -- hosted via BiscottiTranscriber.xpc).
    private static let transcriber = Transcriber(
        backend: .hosted(serviceName: "net.scosman.biscotti.BiscottiTranscriber")
    )

    /// Directory for captured audio files.
    private static var captureDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return docs.appendingPathComponent("ManualTestApp/Captures", isDirectory: true)
    }

    // MARK: - Audio Capture wiring

    /// Maps over the canonical audio-capture script, replacing action/autoCheck closures.
    private static func wireAudioCapture(_ script: TestScript) -> TestScript {
        let paths = CapturePaths(
            micAAC: captureDirectory.appendingPathComponent("mic.aac"),
            systemAAC: captureDirectory.appendingPathComponent("system.aac")
        )

        let wiredSteps = script.steps.map { step -> TestStep in
            switch step {
            case let .action(id, label, _):
                switch id {
                case "ac_request_permissions":
                    return .action(id: id, label: label) { _ in
                        try FileManager.default.createDirectory(
                            at: captureDirectory,
                            withIntermediateDirectories: true
                        )
                        // Only request permissions — do NOT start the recording
                        // engine. This triggers the mic + system-audio TCC prompts
                        // without touching the mic AVAudioEngine/encoder. TCC grants
                        // are process/bundle-global, so a throwaway recorder is fine.
                        let probe = captureDirectory.appendingPathComponent("permission_probe.aac")
                        await AudioRecorder.live().requestPermissions(systemProbePath: probe)
                    }
                case "ac_start_recording":
                    return .action(id: id, label: label) { _ in
                        try FileManager.default.createDirectory(
                            at: captureDirectory,
                            withIntermediateDirectories: true
                        )
                        // Single-use: a fresh recorder per run, handed to the stop step.
                        let recorder = AudioRecorder.live()
                        let claimed = activeRecorder.withLock { current -> Bool in
                            guard current?.isScenario != true else { return false }
                            current = ActiveRecording(recorder: recorder, isScenario: false)
                            return true
                        }
                        guard claimed else { throw ScenarioRecordingError() }
                        do {
                            try await recorder.start(paths: paths)
                        } catch {
                            releaseActiveRecorder(recorder)
                            throw error
                        }
                        // Feed the tab's live status line until this recording stops.
                        let states = await recorder.stateStream()
                        await MainActor.run { AudioCaptureLiveStatus.shared.follow(states) }
                    }
                case "ac_stop_recording":
                    return .action(id: id, label: label) { _ in
                        let taken = activeRecorder.withLock { current -> (recorder: AudioRecorder?, refused: Bool) in
                            guard current?.isScenario != true else { return (nil, true) }
                            defer { current = nil }
                            return (current?.recorder, false)
                        }
                        guard !taken.refused else { throw ScenarioRecordingError() }
                        await taken.recorder?.stop()
                        // M4A copies for listening: players mis-time the raw AAC.
                        let copies = ListeningCopies.write(for: paths)
                        // Reveal both recordings in Finder so the human can play
                        // them for the playback questions that follow — there is
                        // otherwise no UI to open the captures folder.
                        await MainActor.run {
                            NSWorkspace.shared.activateFileViewerSelecting(
                                [paths.micAAC, paths.systemAAC] + copies
                            )
                        }
                    }
                default:
                    return step
                }

            case let .autoCheck(id, label, _):
                switch id {
                case "ac_files_exist":
                    return .autoCheck(id: id, label: label) {
                        AutoChecks.checkAACFilesExist(
                            micURL: paths.micAAC,
                            systemURL: paths.systemAAC
                        )
                    }
                default:
                    return step
                }

            case let .scenario(id, label, cues, _):
                guard let scenario = SupervisorScenario.with(id: id) else { return step }
                return .scenario(id: id, label: label, cues: cues) { context in
                    await SupervisorScenarioSession(
                        scenario: scenario,
                        context: context,
                        directory: captureDirectory
                    ).run()
                }

            case .instruction, .humanQuestion:
                return step
            }
        }

        return TestScript(id: script.id, title: script.title, steps: wiredSteps)
    }

    /// Asks the current recording, if any, to rebuild both tracks (the Audio
    /// Capture tab's Force Reconnect button).
    static func forceReconnect(reason: String) async {
        let recorder = activeRecorder.withLock { $0?.recorder }
        await recorder?.forceReconnect(reason: reason)
    }

    /// Makes a scenario's `recorder` the tab's current recording (for Force
    /// Reconnect); false when another recording is already running.
    static func claimActiveRecorder(_ recorder: AudioRecorder) -> Bool {
        activeRecorder.withLock { current in
            guard current == nil else { return false }
            current = ActiveRecording(recorder: recorder, isScenario: true)
            return true
        }
    }

    /// Clears the tab's current recording if it is still `recorder`.
    static func releaseActiveRecorder(_ recorder: AudioRecorder) {
        activeRecorder.withLock { current in
            if current?.recorder === recorder { current = nil }
        }
    }

    // MARK: - Local LLM wiring

    /// The XPC service name for BiscottiLLM, matching the embedded xpc-service
    /// bundle identifier in project.yml.
    private static let llmServiceName = "net.scosman.biscotti.BiscottiLLM"

    /// Guard that the model file exists before attempting XPC inference.
    /// Throws a clear error directing the user to run the download step first,
    /// mirroring the CLI's `RunCommand.run()` guard.
    private static func requireModelDownloaded(_ model: URL) throws {
        guard FileManager.default.fileExists(atPath: model.path) else {
            throw ModelNotDownloadedError(path: model.path)
        }
    }

    /// Surfaced when an inference step is run before the model has been downloaded.
    private struct ModelNotDownloadedError: LocalizedError {
        let path: String
        var errorDescription: String? {
            "Model not found at \(path). Run the 'Download LLM model' step first."
        }
    }

    /// Maps over the canonical Local LLM script, replacing action/autoCheck closures
    /// with real LocalLLM calls. Inference steps use the XPC backend (BiscottiLLM.xpc);
    /// model download is in-process (ModelDownloader).
    ///
    /// Each inference step intentionally opens and closes its own connection. The
    /// per-request model load + memory reclamation cycle is part of what the manual
    /// test validates (XPC service spawn, load, generate, exit), so the per-step
    /// model-load latency is by design.
    private static func wireLocalLLM(_ script: TestScript) -> TestScript {
        let cache = LocalLLMPaths.defaultModelCacheDir

        let wiredSteps = script.steps.map { step -> TestStep in
            switch step {
            case let .action(id, label, _):
                switch id {
                case "llm_model_download":
                    return .action(id: id, label: label) { status in
                        let downloader = ModelDownloader(cacheDirectory: cache)
                        _ = try await downloader.download { bytes, total in
                            if let total {
                                let mb = Double(bytes) / 1_000_000
                                let totalMB = Double(total) / 1_000_000
                                let pct = Double(bytes) / Double(total) * 100
                                status(String(
                                    format: "Downloading: %.0f / %.0f MB (%.0f%%)",
                                    mb, totalMB, pct
                                ))
                            } else {
                                let mb = Double(bytes) / 1_000_000
                                status(String(format: "Downloading: %.0f MB", mb))
                            }
                        }
                        status("Download complete")
                    }

                case "llm_chat_system":
                    return .action(id: id, label: label) { status in
                        let model = ModelDownloader(cacheDirectory: cache).modelPath
                        try requireModelDownloaded(model)
                        status("Connecting to BiscottiLLM.xpc...")
                        let text = try await LLMService.withConnection(
                            model: model,
                            backend: .hosted(serviceName: llmServiceName)
                        ) { conn in
                            status("Connected. Generating with system + user messages...")
                            let result = try await conn.generate(
                                messages: [
                                    .system(
                                        "You are a helpful pirate assistant. "
                                            + "Always respond in pirate-speak."
                                    ),
                                    .user(
                                        "What is the capital of France? "
                                            + "Answer in one sentence."
                                    )
                                ],
                                options: GenerationOptions(maxTokens: 128)
                            )
                            return result.text
                        }
                        status("Response: \(text)")
                    }

                case "llm_xpc_inference":
                    return .action(id: id, label: label) { status in
                        let model = ModelDownloader(cacheDirectory: cache).modelPath
                        try requireModelDownloaded(model)
                        status("Connecting to BiscottiLLM.xpc...")
                        let text = try await LLMService.withConnection(
                            model: model,
                            backend: .hosted(serviceName: llmServiceName)
                        ) { conn in
                            status("Connected. Generating response...")
                            let result = try await conn.generate(
                                messages: [.user(
                                    "What is the capital of France? "
                                        + "Answer in one sentence."
                                )],
                                options: GenerationOptions(maxTokens: 128)
                            )
                            return result.text
                        }
                        status("Response: \(text)")
                    }

                case "llm_summarize_run":
                    return .action(id: id, label: label) { status in
                        let model = ModelDownloader(cacheDirectory: cache).modelPath
                        try requireModelDownloaded(model)
                        status("Connecting to BiscottiLLM.xpc...")
                        let text = try await LLMService.withConnection(
                            model: model,
                            backend: .hosted(serviceName: llmServiceName)
                        ) { conn in
                            status("Connected. Summarizing transcript...")
                            let result = try await conn.generate(
                                messages: [.user(
                                    "Summarize the following meeting transcript "
                                        + "in a few sentences:\n\n"
                                        + TestScript.sampleMeetingTranscript
                                )],
                                options: GenerationOptions(maxTokens: 512)
                            )
                            return result.text
                        }
                        status("Summary:\n\(text)")
                    }

                case "llm_action_items_run":
                    return .action(id: id, label: label) { status in
                        let model = ModelDownloader(cacheDirectory: cache).modelPath
                        try requireModelDownloaded(model)
                        status("Connecting to BiscottiLLM.xpc...")
                        let text = try await LLMService.withConnection(
                            model: model,
                            backend: .hosted(serviceName: llmServiceName)
                        ) { conn in
                            status("Connected. Extracting action items...")
                            let result = try await conn.generate(
                                messages: [.user(
                                    "Extract all action items from the following "
                                        + "meeting transcript. For each item list the owner "
                                        + "and deadline:\n\n"
                                        + TestScript.sampleMeetingTranscript
                                )],
                                options: GenerationOptions(maxTokens: 512)
                            )
                            return result.text
                        }
                        status("Action Items:\n\(text)")
                    }

                case "llm_speaker_names_run":
                    return .action(id: id, label: label) { status in
                        let model = ModelDownloader(cacheDirectory: cache).modelPath
                        try requireModelDownloaded(model)
                        status("Connecting to BiscottiLLM.xpc...")
                        let text = try await LLMService.withConnection(
                            model: model,
                            backend: .hosted(serviceName: llmServiceName)
                        ) { conn in
                            status("Connected. Identifying speakers...")
                            let result = try await conn.generate(
                                messages: [.user(
                                    "Identify all speakers in the following meeting "
                                        + "transcript. For each speaker, describe their "
                                        + "responsibilities and include a supporting quote:\n\n"
                                        + TestScript.sampleMeetingTranscript
                                )],
                                options: GenerationOptions(maxTokens: 512)
                            )
                            return result.text
                        }
                        status("Speakers:\n\(text)")
                    }

                case "llm_thinking_run":
                    return .action(id: id, label: label) { status in
                        let model = ModelDownloader(cacheDirectory: cache).modelPath
                        try requireModelDownloaded(model)
                        status("Connecting to BiscottiLLM.xpc...")
                        let output = try await LLMService.withConnection(
                            model: model,
                            backend: .hosted(serviceName: llmServiceName)
                        ) { conn in
                            status("Connected. Running thinking-mode inference...")
                            return try await conn.generate(
                                messages: [.user(
                                    "Analyze the following meeting transcript. "
                                        + "Think step by step about who has the most "
                                        + "work and whether all deadlines are realistic, "
                                        + "then give a final assessment:\n\n"
                                        + TestScript.sampleMeetingTranscript
                                )],
                                options: GenerationOptions(
                                    maxTokens: 1024,
                                    thinking: .auto
                                )
                            )
                        }
                        var display = ""
                        if let reasoning = output.reasoning, !reasoning.isEmpty {
                            display += "Thinking:\n\(reasoning)\n\n"
                        }
                        display += "Response:\n\(output.text)"
                        status(display)
                    }

                case "llm_kv_reuse":
                    return .action(id: id, label: label) { status in
                        let model = ModelDownloader(cacheDirectory: cache).modelPath
                        try requireModelDownloaded(model)
                        status("Connecting to BiscottiLLM.xpc...")
                        try await LLMService.withConnection(
                            model: model,
                            backend: .hosted(serviceName: llmServiceName)
                        ) { conn in
                            let options = GenerationOptions(maxTokens: 128, temperature: 0)

                            // Turn 1: system + user with the sample transcript
                            let systemMsg = LLMMessage.system(
                                "You are a meeting analyst. Answer precisely."
                            )
                            let userMsg = LLMMessage.user(
                                "Summarize this meeting transcript in one sentence:\n\n"
                                    + TestScript.sampleMeetingTranscript
                            )

                            status("Turn 1: Generating with fresh cache...")
                            let result1 = try await conn.generate(
                                messages: [systemMsg, userMsg],
                                options: options
                            )
                            let prefillMs1 = String(
                                format: "%.0f", result1.promptEvalDuration * 1000
                            )
                            status(
                                "Turn 1 done.\n"
                                    + "  cached=\(result1.cachedPromptTokenCount) "
                                    + "prompt=\(result1.promptTokenCount) tokens\n"
                                    + "  prefill=\(prefillMs1)ms\n"
                                    + "  response: \(result1.text.prefix(200))\n\n"
                                    + "Turn 2: Extending conversation (should reuse prefix)..."
                            )

                            // Turn 2: extend with the model's response + follow-up
                            let result2 = try await conn.generate(
                                messages: [
                                    systemMsg,
                                    userMsg,
                                    .assistant(result1.text),
                                    .user("List the action items from the transcript.")
                                ],
                                options: options
                            )
                            let prefillMs2 = String(
                                format: "%.0f", result2.promptEvalDuration * 1000
                            )
                            status(
                                "Turn 1:\n"
                                    + "  cached=\(result1.cachedPromptTokenCount) "
                                    + "prompt=\(result1.promptTokenCount) "
                                    + "prefill=\(prefillMs1)ms\n"
                                    + "  \(result1.text.prefix(200))\n\n"
                                    + "Turn 2:\n"
                                    + "  cached=\(result2.cachedPromptTokenCount) "
                                    + "prompt=\(result2.promptTokenCount) "
                                    + "prefill=\(prefillMs2)ms\n"
                                    + "  \(result2.text.prefix(200))"
                            )
                        }
                    }

                case "llm_e2b_download":
                    return .action(id: id, label: label) { status in
                        let e2b = LLMModelCatalog.model(id: "gemma-4-e2b")!
                        let downloader = ModelDownloader(cacheDirectory: cache)
                        _ = try await downloader.download(
                            from: e2b.downloadURL
                        ) { bytes, total in
                            if let total {
                                let mb = Double(bytes) / 1_000_000
                                let totalMB = Double(total) / 1_000_000
                                let pct = Double(bytes) / Double(total) * 100
                                status(String(
                                    format: "Downloading E2B: %.0f / %.0f MB (%.0f%%)",
                                    mb, totalMB, pct
                                ))
                            } else {
                                let mb = Double(bytes) / 1_000_000
                                status(String(
                                    format: "Downloading E2B: %.0f MB", mb
                                ))
                            }
                        }
                        status("E2B download complete")
                    }

                case "llm_e2b_kv_reuse":
                    return .action(id: id, label: label) { status in
                        let e2b = LLMModelCatalog.model(id: "gemma-4-e2b")!
                        let inventory = ModelInventory(cacheDirectory: cache)
                        let model = inventory.path(for: e2b)
                        try requireModelDownloaded(model)
                        status("Connecting to BiscottiLLM.xpc with E2B model...")
                        try await LLMService.withConnection(
                            model: model,
                            backend: .hosted(serviceName: llmServiceName)
                        ) { conn in
                            let options = GenerationOptions(maxTokens: 128, temperature: 0)

                            let systemMsg = LLMMessage.system(
                                "You are a meeting analyst. Answer precisely."
                            )
                            let userMsg = LLMMessage.user(
                                "Summarize this meeting transcript in one sentence:\n\n"
                                    + TestScript.sampleMeetingTranscript
                            )

                            status("E2B Turn 1: Generating with fresh cache...")
                            let result1 = try await conn.generate(
                                messages: [systemMsg, userMsg],
                                options: options
                            )
                            let prefillMs1 = String(
                                format: "%.0f", result1.promptEvalDuration * 1000
                            )
                            status(
                                "E2B Turn 1 done.\n"
                                    + "  cached=\(result1.cachedPromptTokenCount) "
                                    + "prompt=\(result1.promptTokenCount) tokens\n"
                                    + "  prefill=\(prefillMs1)ms\n"
                                    + "  response: \(result1.text.prefix(200))\n\n"
                                    + "E2B Turn 2: Extending conversation (should reuse prefix)..."
                            )

                            let result2 = try await conn.generate(
                                messages: [
                                    systemMsg,
                                    userMsg,
                                    .assistant(result1.text),
                                    .user("List the action items from the transcript.")
                                ],
                                options: options
                            )
                            let prefillMs2 = String(
                                format: "%.0f", result2.promptEvalDuration * 1000
                            )
                            status(
                                "E2B Turn 1:\n"
                                    + "  cached=\(result1.cachedPromptTokenCount) "
                                    + "prompt=\(result1.promptTokenCount) "
                                    + "prefill=\(prefillMs1)ms\n"
                                    + "  \(result1.text.prefix(200))\n\n"
                                    + "E2B Turn 2:\n"
                                    + "  cached=\(result2.cachedPromptTokenCount) "
                                    + "prompt=\(result2.promptTokenCount) "
                                    + "prefill=\(prefillMs2)ms\n"
                                    + "  \(result2.text.prefix(200))"
                            )
                        }
                    }

                case "llm_streaming_run":
                    return .action(id: id, label: label) { status in
                        let model = ModelDownloader(cacheDirectory: cache).modelPath
                        try requireModelDownloaded(model)
                        status("Connecting to BiscottiLLM.xpc...")
                        try await LLMService.withConnection(
                            model: model,
                            backend: .hosted(serviceName: llmServiceName)
                        ) { conn in
                            status("Connected. Streaming tokens...")
                            var thinking = ""
                            var response = ""

                            func render() -> String {
                                var display = ""
                                if !thinking.isEmpty {
                                    display += "[Thinking]\n\(thinking)\n\n"
                                }
                                if !response.isEmpty {
                                    display += "[Response]\n\(response)"
                                }
                                return display
                            }

                            let stream = await conn.generateStreaming(
                                messages: [.user(
                                    "Think about what makes a good meeting, "
                                        + "then list three tips for effective meetings."
                                )],
                                options: GenerationOptions(
                                    maxTokens: 512,
                                    thinking: .auto
                                )
                            )
                            for try await event in stream {
                                switch event {
                                case let .reasoningToken(piece):
                                    thinking += piece
                                    status(render())
                                case let .token(piece):
                                    response += piece
                                    status(render())
                                case .done:
                                    break
                                }
                            }
                            // Final display already set by the last token event.
                        }
                    }

                default:
                    return step
                }

            case let .autoCheck(id, label, _):
                switch id {
                case "llm_reclamation":
                    return .autoCheck(id: id, label: label) {
                        // Brief pause to let the service process exit after
                        // connection invalidation.
                        try? await Task.sleep(for: .seconds(2))
                        return AutoChecks.checkNoLLMServiceRunning()
                    }
                default:
                    return step
                }

            case .instruction, .humanQuestion, .scenario:
                return step
            }
        }

        return TestScript(id: script.id, title: script.title, steps: wiredSteps)
    }

    // MARK: - Transcription wiring

    /// Maps over the canonical transcription script, replacing action closures
    /// for the model download/cache steps and the Fluid engine steps. The
    /// remaining steps (humanQuestions) need no wiring.
    private static func wireTranscription(_ script: TestScript) -> TestScript {
        let wiredSteps = script.steps.map { step -> TestStep in
            switch step {
            case let .action(id, label, _):
                switch id {
                case "tx_clear_cache":
                    return .action(id: id, label: label) { _ in
                        try await transcriber.clearCache()
                    }
                case "tx_model_download":
                    return .action(id: id, label: label) { status in
                        try await transcriber.ensureModelsDownloaded(
                            .required(for: .whisper), status: status
                        )
                    }
                case "tx_apple_status":
                    return .action(id: id, label: label) { status in
                        let avail = AppleSpeechSupport.availability()
                        status("Availability: \(avail)")
                        let locales = await AppleSpeechSupport.supportedLocales()
                        status("Supported locales: \(locales.count)")
                        do {
                            let installed = try await AppleSpeechSupport.assetsInstalled(
                                locale: "en_US"
                            )
                            status("Assets installed (en_US): \(installed)")
                        } catch {
                            status("Assets check error: \(error)")
                        }
                    }
                case "tx_apple_install":
                    return .action(id: id, label: label) { status in
                        try await AppleSpeechSupport.installAssets(
                            locale: "en_US"
                        ) { fraction in
                            if let fraction {
                                let pct = Int(fraction * 100)
                                status("Installing Apple speech assets: \(pct)%")
                            } else {
                                status("Installing Apple speech assets...")
                            }
                        }
                        status("Apple speech assets installed")
                    }
                case "tx_apple_transcribe":
                    return .action(id: id, label: label) { status in
                        guard let mic = Bundle.main.url(
                            forResource: "mic_fixture", withExtension: "wav"
                        ) else {
                            status("Error: mic_fixture.wav not found in bundle")
                            return
                        }
                        guard let sys = Bundle.main.url(
                            forResource: "system_fixture", withExtension: "wav"
                        ) else {
                            status("Error: system_fixture.wav not found in bundle")
                            return
                        }

                        // Loading never downloads: diarization needs the
                        // speaker ID model on disk first.
                        status("Ensuring speaker ID model...")
                        try await transcriber.ensureModelsDownloaded([.speakerID], status: status)
                        status("Transcribing with Apple Speech via XPC...")
                        let result = try await transcriber.processAudio(
                            mic: mic, system: sys,
                            config: .apple(locale: "en_US")
                        )

                        reportTranscriptResult(
                            result, engine: "Apple Speech", status: status
                        )
                    }

                // MARK: Cohere Nano
                case "tx_fluid_cohere_download":
                    return .action(id: id, label: label) { status in
                        status("Downloading Cohere Nano model via XPC...")
                        try await transcriber.ensureModelsDownloaded(
                            .required(for: .cohere), status: status
                        )
                        status("Cohere Nano download complete")
                    }
                case "tx_fluid_cohere_transcribe":
                    return .action(id: id, label: label) { status in
                        let (mic, sys) = try audioFixtures()
                        status("Transcribing with Cohere Nano via XPC...")
                        let result = try await transcriber.processAudio(
                            mic: mic, system: sys,
                            config: .cohere()
                        )
                        reportTranscriptResult(result, engine: "Cohere Nano", status: status)
                    }
                case "tx_fluid_cohere_delete":
                    return .action(id: id, label: label) { status in
                        status("Deleting Cohere Nano model files...")
                        try await transcriber.deleteModels([.cohere])
                        status("Cohere Nano model files deleted")
                    }

                // MARK: Parakeet Ultra
                case "tx_fluid_parakeet_download":
                    return .action(id: id, label: label) { status in
                        status("Downloading Parakeet Ultra model via XPC...")
                        try await transcriber.ensureModelsDownloaded(
                            .required(for: .parakeet), status: status
                        )
                        status("Parakeet Ultra download complete")
                    }
                case "tx_fluid_parakeet_transcribe":
                    return .action(id: id, label: label) { status in
                        let (mic, sys) = try audioFixtures()
                        status("Transcribing with Parakeet Ultra via XPC...")
                        let result = try await transcriber.processAudio(
                            mic: mic, system: sys,
                            config: .parakeet()
                        )
                        reportTranscriptResult(result, engine: "Parakeet Ultra", status: status)
                    }
                case "tx_fluid_parakeet_vocab":
                    return .action(id: id, label: label) { status in
                        let (mic, sys) = try audioFixtures()

                        // Vocabulary: two terms actually spoken in the fixture,
                        // plus one sound-alike that is NOT spoken (false-positive trap).
                        // "Banana" (6 letters, said multiple times) and "James"
                        // (5 letters, a name said twice) are real. "Janice" sounds
                        // like "James" but does not appear in the fixture audio.
                        let vocabulary = ["Banana", "James", "Janice"]

                        status("Transcribing with Parakeet Ultra + vocabulary via XPC...")
                        let result = try await transcriber.processAudio(
                            mic: mic, system: sys,
                            customVocabulary: vocabulary,
                            config: .parakeet()
                        )

                        // Build a single combined output: full transcript, then
                        // vocabulary analysis. Using TranscriptReportFormatter
                        // directly (not reportTranscriptResult) so we can append
                        // the vocabulary section before the final status() call.
                        let segments = result.segments.map { seg in
                            TranscriptReportFormatter.Segment(
                                speakerLabel: seg.speakerLabel,
                                startTime: seg.startTime,
                                endTime: seg.endTime,
                                text: seg.text
                            )
                        }
                        let transcript = TranscriptReportFormatter.format(
                            engine: "Parakeet Ultra (vocabulary)",
                            method: result.transcriptionMethodId,
                            language: result.language,
                            segments: segments
                        )

                        let fullText = result.segments.map(\.text).joined(separator: " ")
                        let applied = result.vocabularyApplied == true

                        // Per-term analysis: count and contextual excerpts.
                        var vocabLines = [
                            "",
                            "--- Vocabulary analysis ---",
                            "Vocabulary applied: \(applied)",
                            "Terms sent: \(vocabulary.joined(separator: ", "))"
                        ]
                        for term in vocabulary {
                            let excerpts = termOccurrences(
                                term, in: fullText, contextWords: 4
                            )
                            if excerpts.isEmpty {
                                vocabLines.append(
                                    "\(term): not in transcript"
                                        + " — expected, not spoken"
                                )
                            } else {
                                vocabLines.append(
                                    "\(term): \(excerpts.count) occurrence(s)"
                                )
                                for e in excerpts {
                                    vocabLines.append("  …\(e)…")
                                }
                            }
                        }

                        // LOW marker scan: (original/term) markers with context.
                        let markerPattern = /\([^)]+\/[^)]+\)/
                        let markers = fullText.matches(of: markerPattern)
                        vocabLines.append("")
                        vocabLines.append("LOW markers: \(markers.count)")
                        for m in markers {
                            let markerText = String(fullText[m.range])
                            let excerpt = contextAround(
                                range: m.range, in: fullText, contextWords: 4
                            )
                            vocabLines.append("  …\(excerpt)…")
                            _ = markerText // silence unused warning
                        }

                        status(transcript + vocabLines.joined(separator: "\n"))
                    }
                case "tx_fluid_parakeet_delete":
                    return .action(id: id, label: label) { status in
                        status("Deleting Parakeet Ultra model files...")
                        try await transcriber.deleteModels([.parakeet])
                        status("Parakeet Ultra model files deleted")
                    }
                default:
                    return step
                }

            case .instruction, .humanQuestion, .autoCheck, .scenario:
                return step
            }
        }

        return TestScript(id: script.id, title: script.title, steps: wiredSteps)
    }

    /// Returns the mic and system audio fixture URLs from the app bundle.
    private static func audioFixtures() throws -> (mic: URL, system: URL) {
        guard let mic = Bundle.main.url(
            forResource: "mic_fixture", withExtension: "wav"
        ) else {
            throw FixtureNotFoundError(name: "mic_fixture.wav")
        }
        guard let sys = Bundle.main.url(
            forResource: "system_fixture", withExtension: "wav"
        ) else {
            throw FixtureNotFoundError(name: "system_fixture.wav")
        }
        return (mic, sys)
    }

    /// Reports a transcript result to the status callback as a single
    /// multi-line string so the tester can review the full output in the
    /// following humanQuestion step.
    private static func reportTranscriptResult(
        _ result: TranscriptResult,
        engine: String,
        status: @escaping @Sendable (String) -> Void
    ) {
        let segments = result.segments.map { seg in
            TranscriptReportFormatter.Segment(
                speakerLabel: seg.speakerLabel,
                startTime: seg.startTime,
                endTime: seg.endTime,
                text: seg.text
            )
        }
        status(TranscriptReportFormatter.format(
            engine: engine,
            method: result.transcriptionMethodId,
            language: result.language,
            segments: segments
        ))
    }

    /// Returns contextual excerpts for every case-insensitive occurrence of
    /// `term` in `text`, each padded with up to `contextWords` words on each side.
    private static func termOccurrences(
        _ term: String, in text: String, contextWords: Int
    ) -> [String] {
        let lower = text.lowercased()
        let target = term.lowercased()
        var results: [String] = []
        var searchStart = lower.startIndex
        while let range = lower.range(of: target, range: searchStart ..< lower.endIndex) {
            results.append(
                contextAround(range: range, in: text, contextWords: contextWords)
            )
            searchStart = range.upperBound
        }
        return results
    }

    /// Returns a snippet of `text` around `range`, padded with up to
    /// `contextWords` whitespace-delimited words on each side.
    private static func contextAround(
        range: Range<String.Index>, in text: String, contextWords: Int
    ) -> String {
        // Walk backwards from the match to find leading context words.
        var leading = range.lowerBound
        var wordsFound = 0
        while leading > text.startIndex, wordsFound < contextWords {
            let prev = text.index(before: leading)
            if text[prev] == " " { wordsFound += 1 }
            if wordsFound < contextWords { leading = prev }
        }
        // Walk forwards from the match to find trailing context words.
        var trailing = range.upperBound
        wordsFound = 0
        while trailing < text.endIndex, wordsFound < contextWords {
            if text[trailing] == " " { wordsFound += 1 }
            if wordsFound < contextWords { trailing = text.index(after: trailing) }
        }
        return String(text[leading ..< trailing])
    }

    /// Surfaced when the audio fixture files are not found in the app bundle.
    private struct FixtureNotFoundError: LocalizedError {
        let name: String
        var errorDescription: String? {
            "\(name) not found in the app bundle."
        }
    }

    // MARK: - App URLs wiring

    /// Maps over the canonical app-URLs script, replacing action closures
    /// with real system URL opens. ManualTestApp is a separate bundle, so
    /// `NSWorkspace.open` hands each `biscotti://` URL to LaunchServices,
    /// which routes it to the real Biscotti app — a genuine end-to-end
    /// delivery test, not a simulation.
    private static func wireAppURLs(_ script: TestScript) -> TestScript {
        let wiredSteps = script.steps.map { step -> TestStep in
            switch step {
            case let .action(id, label, _):
                switch id {
                case "au_open_home":
                    return .action(id: id, label: label) { status in
                        try await openThroughSystem(AppLink.home.url, status: status)
                    }
                case "au_open_meetings":
                    return .action(id: id, label: label) { status in
                        try await openThroughSystem(AppLink.meetings.url, status: status)
                    }
                case "au_open_settings":
                    return .action(id: id, label: label) { status in
                        try await openThroughSystem(AppLink.settings.url, status: status)
                    }
                case "au_open_search":
                    return .action(id: id, label: label) { status in
                        // Empty query is deliberate: the "open search"
                        // affordance (present-but-empty, not absent).
                        try await openThroughSystem(
                            AppLink.search(query: "").url, status: status
                        )
                    }
                case "au_open_search_query":
                    return .action(id: id, label: label) { status in
                        // A real query: the app must populate the field
                        // and run the search, not just focus it.
                        try await openThroughSystem(
                            AppLink.search(query: "meeting").url, status: status
                        )
                    }
                case "au_open_record":
                    return .action(id: id, label: label) { status in
                        try await openThroughSystem(
                            AppLink.record(title: nil).url, status: status
                        )
                    }
                case "au_open_meeting":
                    return .action(id: id, label: label) { status in
                        let meetingID = try await pasteboardMeetingID()
                        try await openThroughSystem(
                            AppLink.meeting(id: meetingID, target: .tab(.summary)).url,
                            status: status
                        )
                    }
                case "au_open_meeting_notes":
                    return .action(id: id, label: label) { status in
                        let meetingID = try await pasteboardMeetingID()
                        try await openThroughSystem(
                            AppLink.meeting(id: meetingID, target: .tab(.notes)).url,
                            status: status
                        )
                    }
                case "au_open_meeting_time":
                    return .action(id: id, label: label) { status in
                        let meetingID = try await pasteboardMeetingID()
                        try await openThroughSystem(
                            AppLink.meeting(id: meetingID, target: .transcriptTime(30)).url,
                            status: status
                        )
                    }
                case "au_cold_launch_open":
                    return .action(id: id, label: label) { status in
                        // The app is quit at this point — the open must
                        // cold-launch it and deliver the URL. A meeting
                        // link is the stronger test than a fixed route:
                        // it drives the store fetch and the pending-
                        // intent drain during the cold-launch race. The
                        // pasteboard still holds the link copied earlier
                        // in the script.
                        let meetingID = try await pasteboardMeetingID()
                        try await openThroughSystem(
                            AppLink.meeting(id: meetingID, target: .tab(.summary)).url,
                            status: status
                        )
                    }
                case "au_menubar_open":
                    return .action(id: id, label: label) { status in
                        try await openThroughSystem(AppLink.meetings.url, status: status)
                    }
                case "au_background_open":
                    return .action(id: id, label: label) { status in
                        try await openThroughSystem(AppLink.home.url, status: status)
                    }
                default:
                    return step
                }

            case .instruction, .humanQuestion, .autoCheck, .scenario:
                return step
            }
        }

        return TestScript(id: script.id, title: script.title, steps: wiredSteps)
    }

    /// Opens a `biscotti://` URL through LaunchServices and reports what
    /// was opened. A `false` return means no app claimed the scheme —
    /// most likely a stale LaunchServices registration.
    private static func openThroughSystem(
        _ url: URL, status: @escaping @Sendable (String) -> Void
    ) async throws {
        let opened = await MainActor.run { NSWorkspace.shared.open(url) }
        guard opened else {
            throw URLNotOpenedError(url: url)
        }
        status("Opened \(url.absoluteString)")
    }

    /// Surfaced when the system refuses to open the URL — no app is
    /// registered for `biscotti://`, or the registration is stale.
    private struct URLNotOpenedError: LocalizedError {
        let url: URL
        var errorDescription: String? {
            "macOS refused to open \(url.absoluteString). Is the current "
                + "Biscotti build registered with LaunchServices? Launch "
                + "it from Xcode once, then retry."
        }
    }

    /// Reads a `biscotti://meeting/…` link off the general pasteboard and
    /// returns its meeting UUID. Throws when the pasteboard holds anything
    /// else — the human must use Copy Meeting Link in the real app first.
    private static func pasteboardMeetingID() async throws -> UUID {
        let string = await MainActor.run {
            NSPasteboard.general.string(forType: .string)
        }
        guard let string,
              let url = URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)),
              case let .meeting(id, _) = AppLink(url: url)
        else {
            throw NoMeetingLinkError()
        }
        return id
    }

    /// Surfaced when the pasteboard holds no valid meeting link.
    private struct NoMeetingLinkError: LocalizedError {
        var errorDescription: String? {
            "The pasteboard does not hold a biscotti:// meeting link. "
                + "Copy one first: in the real Biscotti app, right-click a "
                + "meeting in the list and choose Copy Meeting Link."
        }
    }
}
