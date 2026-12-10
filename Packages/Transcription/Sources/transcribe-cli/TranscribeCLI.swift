import ArgumentParser
import Foundation
import Transcription

@main
struct TranscribeCLI: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "transcribe",
        abstract: "Transcribe audio files with WhisperKit STT + SpeakerKit diarization.",
        discussion: """
        Runs the in-process transcription engine (no XPC). Models are downloaded
        automatically on first run (~3 GB for STT, ~33 MB for diarization).
        First-run CoreML compilation may take 15-90 seconds.

        Provide --mic, --system, or both.
        """
    )

    @Option(name: .long, help: "Path to the mic audio file.")
    var mic: String?

    @Option(name: .long, help: "Path to the system audio file.")
    var system: String?

    @Option(name: .long, help: "Comma-separated custom vocabulary terms.")
    var vocab: String?

    @Option(name: .long, help: "STT engine: whisper (default), apple, cohere, or parakeet.")
    var engine: String?

    @Option(name: .long, help: "Locale for Apple Speech (e.g. en_US). Required when --engine apple.")
    var locale: String?

    @Option(name: .long, help: "Fluid method id (e.g. parakeet-ultra-v2). Defaults to the engine's locked model.")
    var method: String?

    @Flag(name: .long, help: "Output TranscriptResult as JSON to stdout.")
    var json: Bool = false

    func run() async throws {
        let writer = StandardOutputWriter()

        let vocabTerms = parseVocab(vocab)
        let config = try buildConfig(writer: writer)

        // At least one audio path is required.
        guard mic != nil || system != nil else {
            writer.writeStderr("Error: provide --mic, --system, or both.")
            throw ExitCode.validationFailure
        }

        // Pre-flight: verify all provided audio paths exist before doing any work.
        try validateAudioPaths(writer: writer)

        writer.writeStderr("transcribe-cli")
        writer.writeStderr("==============")
        printInputSummary(vocabTerms: vocabTerms, config: config, writer: writer)

        let transcriber = Transcriber(backend: .inProcess)

        // Download the locked model's component via ensureModelsDownloaded.
        // Other Fluid models (non-locked) download inside FluidSTT (fluid_engine.md §13).
        let components: Set<ModelComponent> = if config.engine.isFluid {
            if let model = FluidModelCatalog.model(forMethodID: config.method.id),
               model.id == FluidModelCatalog.parakeetUltra.id
            {
                [.speakerID, .parakeet]
            } else if let model = FluidModelCatalog.model(forMethodID: config.method.id),
                      model.id == FluidModelCatalog.cohereNano.id
            {
                [.speakerID, .cohere]
            } else {
                [.speakerID] // non-locked model; FluidSTT downloads it
            }
        } else {
            .required(for: config.engine)
        }

        writer.writeStderr("Downloading models (if needed)...")
        try await transcriber.ensureModelsDownloaded(components) { status in
            writer.writeStderr(status)
        }

        writer.writeStderr("Processing audio...")
        let micURL = mic.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        let systemURL = system.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        let result = try await transcriber.processAudio(
            mic: micURL,
            system: systemURL,
            customVocabulary: vocabTerms,
            config: config
        )

        writer.writeStderr("Done. Elapsed: \(String(format: "%.1f", result.processingDuration))s")

        if json {
            let jsonString = try formatResultJSON(result)
            writer.writeStdout(jsonString)
        } else {
            let text = formatResultText(result)
            writer.writeStdout(text)
        }
    }

    /// Build a `TranscriptionConfig` from the CLI options.
    func buildConfig(writer: some OutputWriter) throws -> TranscriptionConfig {
        guard let engineStr = engine else {
            return .whisper()
        }
        switch engineStr.lowercased() {
        case "whisper":
            return .whisper()
        case "apple":
            guard let loc = locale else {
                writer.writeStderr("Error: --locale is required when --engine apple")
                throw ExitCode.failure
            }
            return .apple(locale: loc)
        case "fluid", "cohere":
            // "fluid" accepted for backward compatibility with STTLab scripts.
            return try buildFluidConfig(defaultMethod: .cohereNanoV1, writer: writer)
        case "parakeet":
            return try buildFluidConfig(defaultMethod: .parakeetUltraV2, writer: writer)
        default:
            writer.writeStderr(
                "Error: unknown engine '\(engineStr)'. Use 'whisper', 'apple', 'cohere', or 'parakeet'."
            )
            throw ExitCode.failure
        }
    }

    /// Build a Fluid config, optionally targeting a specific method.
    private func buildFluidConfig(
        defaultMethod: TranscriptionMethod,
        writer: some OutputWriter
    ) throws -> TranscriptionConfig {
        guard let methodID = method else {
            return TranscriptionConfig(method: defaultMethod, locale: nil)
        }
        guard FluidModelCatalog.model(forMethodID: methodID) != nil else {
            let known = FluidModelCatalog.all.map(\.id).joined(separator: ", ")
            writer.writeStderr("Error: unknown Fluid method '\(methodID)'. Known: \(known)")
            throw ExitCode.failure
        }
        return TranscriptionConfig(method: TranscriptionMethod(id: methodID), locale: nil)
    }

    /// Fail fast if any provided audio path does not exist on disk.
    func validateAudioPaths(writer: some OutputWriter) throws {
        var paths: [(label: String, path: String)] = []
        if let mic { paths.append(("--mic", mic)) }
        if let system { paths.append(("--system", system)) }

        for (label, raw) in paths {
            let expanded = (raw as NSString).expandingTildeInPath
            guard FileManager.default.fileExists(atPath: expanded) else {
                writer.writeStderr("Error: file not found for \(label): \(raw)")
                throw ExitCode.failure
            }
        }
    }

    private func printInputSummary(
        vocabTerms: [String],
        config: TranscriptionConfig,
        writer: some OutputWriter
    ) {
        writer.writeStderr("Mic:        \(mic ?? "(none)")")
        writer.writeStderr("System:     \(system ?? "(none)")")
        writer.writeStderr("Engine:     \(config.engine.rawValue)")
        writer.writeStderr("Method:     \(config.method.id)")
        if let loc = config.locale {
            writer.writeStderr("Locale:     \(loc)")
        }
        if !vocabTerms.isEmpty {
            writer.writeStderr("Vocabulary: \(vocabTerms.joined(separator: ", "))")
        }
        writer.writeStderr("")
    }
}

// MARK: - Argument processing helpers

/// Parse the `--vocab` flag value into an array of trimmed terms.
func parseVocab(_ raw: String?) -> [String] {
    guard let raw, !raw.isEmpty else { return [] }
    return raw.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
}
