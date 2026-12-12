import Foundation
import STTLabCore
@_spi(STTLab) import Transcription

/// JSON output from FluidAudioCLI's `transcribe --output-json`.
///
/// Mirrors `TranscriptionJSONOutput` in FluidAudioCLI.  The probe only
/// reads `text` and `wordTimings`; the remaining fields are decoded but
/// otherwise ignored so a schema addition does not break parsing.
struct NemotronCLIOutput: Codable, Sendable {
    var text: String
    var wordTimings: [NemotronWordTiming]

    // Decoded but unused — kept so unknown-key errors surface quickly.
    var audioFile: String?
    var mode: String?
    var modelVersion: String?
    var durationSeconds: Double?
    var processingTimeSeconds: Double?
    var rtfx: Float?
    var confidence: Float?
    var timingsConfirmed: Bool?

    struct NemotronWordTiming: Codable, Sendable {
        var word: String
        var startTime: Double
        var endTime: Double
        var confidence: Float
    }
}

/// Runs the external `fluidaudiocli` binary (Nemotron Unified) on each meeting,
/// parses the JSON output, and writes a `FluidRunOutput` with `runTag = "nemotron-probe"`.
public enum NemotronProbe {
    /// The 25 Parakeet languages, used for language labelling.
    private static let parakeetLanguages: [String] = [
        "bg", "hr", "cs", "da", "nl", "en", "et", "fi", "fr", "de",
        "el", "hu", "it", "lv", "lt", "mt", "pl", "pt", "ro", "sk",
        "sl", "es", "sv", "ru", "uk"
    ]

    private static let runTag = "nemotron-probe"

    /// Run the Nemotron probe on each meeting in the bundle.
    ///
    /// - Parameters:
    ///   - workspace: The workspace directory URL.
    ///   - cliPath: Path to the `fluidaudiocli` binary.
    ///   - meetingFilter: If non-empty, only process these meeting IDs.
    ///   - force: Re-run meetings that already have a completed output.
    ///   - log: Logger for status output.
    /// - Returns: Count of (completed, failed, skipped) meetings.
    @discardableResult
    public static func run(
        workspace: URL,
        cliPath: String,
        meetingFilter: [String] = [],
        force: Bool = false,
        log: RunLog
    ) async throws -> (completed: Int, failed: Int, skipped: Int) {
        _ = try ConsentGate.require(workspace: workspace)
        let bundleDir = workspace.appendingPathComponent("bundle")
        let bundle = try BundleLoader.load(from: bundleDir)
        let outputDir = workspace.appendingPathComponent("home/fluid/\(runTag)")

        let machine = MachineInfo.current()
        let settings: [String: String] = [
            "method": "nemotron-unified",
            "fluidAudioVersion": "0.18.6",
            "source": "fluidaudiocli"
        ]

        var completed = 0
        var failed = 0
        var skipped = 0

        let meetingsToProcess = filterMeetings(
            bundle.manifest.meetings, filter: meetingFilter
        )

        log.log("NemotronProbe: cli=\(cliPath), \(meetingsToProcess.count) meeting(s)")

        for mid in meetingsToProcess {
            let outputURL = outputDir.appendingPathComponent("\(mid).json")

            // Skip if already completed (unless force).
            if !force, FileManager.default.fileExists(atPath: outputURL.path) {
                let existing: FluidRunOutput? = try? JSONFiles.read(from: outputURL)
                if existing?.status == .completed {
                    log.log("\(mid): nemotron-probe already completed (skip)")
                    skipped += 1
                    continue
                }
            }

            log.log("\(mid): running nemotron-probe...")

            do {
                let meta = bundle.metas.first { $0.meetingID == mid }!
                let wavURL = bundleDir
                    .appendingPathComponent("meetings/\(mid)/\(meta.audioFile)")
                let audioDuration = meta.durationSeconds

                // Create a temporary file for the JSON output.
                let tmpDir = FileManager.default.temporaryDirectory
                let tmpJSON = tmpDir.appendingPathComponent("nemotron-\(mid)-\(UUID().uuidString).json")
                defer { try? FileManager.default.removeItem(at: tmpJSON) }

                let sampler = MemorySampler(interval: 0.5, watchSystemProcesses: false)
                await sampler.start()

                let start = Date()
                try runCLI(
                    cliPath: cliPath,
                    audioPath: wavURL.path,
                    outputPath: tmpJSON.path
                )
                let end = Date()
                let decodeSeconds = end.timeIntervalSince(start)

                let memory = await sampler.stop()

                // Parse the CLI output.
                let cliOutput = try parseCLIOutput(at: tmpJSON)

                // Build words from the CLI word timings.
                let words = cliOutput.wordTimings.map { wt in
                    FluidWordSnapshot(
                        text: wt.word,
                        start: wt.startTime,
                        end: wt.endTime,
                        probability: wt.confidence
                    )
                }

                // Use the CLI's own joined text for language detection.
                let fullText = cliOutput.text
                let (langCode, langConfidence) = FluidLanguageLabeler.label(
                    text: fullText,
                    allowed: parakeetLanguages
                )

                let snapshot = FluidTranscriptSnapshot(
                    tokens: [],
                    words: words,
                    language: langCode,
                    languageConfidence: langConfidence,
                    loadSeconds: 0,
                    decodeSeconds: decodeSeconds
                )

                let output = FluidRunOutput(
                    meetingID: mid,
                    status: .completed,
                    runTag: runTag,
                    methodID: "nemotron-unified",
                    modelRevision: "cli",
                    fluidAudioVersion: "0.18.6",
                    settings: settings,
                    machine: machine,
                    decodeSeconds: decodeSeconds,
                    audioDurationSeconds: audioDuration,
                    memory: memory,
                    transcript: snapshot
                )
                try JSONFiles.write(output, to: outputURL)

                let rtf = decodeSeconds > 0 ? audioDuration / decodeSeconds : 0
                log.log("\(mid): done (\(String(format: "%.1f", decodeSeconds))s, "
                    + "RTF \(String(format: "%.2f", rtf)))")
                completed += 1

            } catch {
                let output = FluidRunOutput(
                    meetingID: mid,
                    status: .failed,
                    runTag: runTag,
                    methodID: "nemotron-unified",
                    modelRevision: "cli",
                    fluidAudioVersion: "0.18.6",
                    settings: settings,
                    machine: machine,
                    audioDurationSeconds: 0,
                    error: ErrorInfo(error)
                )
                try? JSONFiles.write(output, to: outputURL)
                log.log("\(mid): FAILED — \(error)")
                failed += 1
            }
        }

        log.log("NemotronProbe: \(completed) completed, \(failed) failed, \(skipped) skipped")
        return (completed, failed, skipped)
    }

    // MARK: - Private

    /// Run the fluidaudiocli process.
    ///
    /// Both stdout and stderr are captured so that the CLI's console
    /// transcript (which it `print()`s to stdout) never leaks into the
    /// probe's run log.  On failure, only stderr is surfaced.
    private static func runCLI(
        cliPath: String,
        audioPath: String,
        outputPath: String
    ) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cliPath)
        process.arguments = [
            "transcribe", audioPath,
            "--model-version", "nemotron-unified",
            "--output-json", outputPath
        ]

        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        // Discard stdout — the CLI prints the full transcript text there.
        process.standardOutput = FileHandle.nullDevice

        try process.run()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let stderr = String(
                data: stderrPipe.fileHandleForReading.readDataToEndOfFile(),
                encoding: .utf8
            ) ?? "(no stderr)"
            throw NemotronProbeError.cliFailed(
                status: process.terminationStatus, stderr: stderr
            )
        }
    }

    /// Parse the FluidAudioCLI JSON output.
    private static func parseCLIOutput(at url: URL) throws -> NemotronCLIOutput {
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        return try decoder.decode(NemotronCLIOutput.self, from: data)
    }
}

/// Errors specific to NemotronProbe.
public enum NemotronProbeError: Error, CustomStringConvertible {
    case cliFailed(status: Int32, stderr: String)

    public var description: String {
        switch self {
        case .cliFailed(let status, let stderr):
            return "fluidaudiocli exited with status \(status): \(stderr)"
        }
    }
}
