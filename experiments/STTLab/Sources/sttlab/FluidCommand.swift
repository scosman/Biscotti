import ArgumentParser
import FluidAudio
import Foundation
import STTLabHome

struct FluidCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "fluid",
        abstract: "Run Fluid transcription models",
        subcommands: [
            FluidRunCommand.self,
            FluidLoadCommand.self,
            NemotronProbeCommand.self
        ],
        defaultSubcommand: FluidRunCommand.self
    )
}

// MARK: - fluid run

struct FluidRunCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "run",
        abstract: "Run a Fluid model on confirmed meetings"
    )

    @OptionGroup var workspaceOpt: WorkspaceOption

    @Option(name: .long, help: "Fluid method id (e.g. parakeet-ultra-v1)")
    var method: String

    @Option(
        name: .long,
        help: "Override melChunkContext: on or off (default: model default)"
    )
    var melChunkContext: String?

    @Option(name: .long, help: "Process only these meeting IDs (e.g. m01 m03)")
    var meeting: [String] = []

    @Option(
        name: .long,
        help: "Path to a JSON file with per-meeting vocabulary (map of meeting id -> [term])"
    )
    var vocabJson: String?

    @Option(
        name: .long,
        help: "Suffix appended to the run tag (e.g. '+missed5' → parakeet-ultra-v2+missed5)"
    )
    var tagSuffix: String?

    @Option(
        name: .long,
        help: "Vocabulary boosting CBW (context biasing weight). Default: FluidAudio vocab-size default"
    )
    var vocabCbw: Float?

    @Option(
        name: .long,
        help: "Vocabulary boosting min string similarity. Default: FluidAudio vocab-size default"
    )
    var vocabMinSimilarity: Float?

    @Flag(name: .long, help: "Re-run meetings that already have completed output")
    var force: Bool = false

    func run() async throws {
        let mcc: Bool? = try parseMelChunkContext(melChunkContext)
        let ws = workspaceOpt.workspaceURL
        let log = workspaceOpt.openLog(command: "fluid-run")
        let vocab: [String: [String]] = try loadVocabulary(vocabJson)
        if !vocab.isEmpty {
            log.log("Loaded vocabulary for \(vocab.count) meeting(s)")
        }
        let thresholds = VocabularyBoostingSession.Thresholds(
            cbw: vocabCbw, minSimilarity: vocabMinSimilarity
        )
        let (_, failed, _) = try await FluidRunner.run(
            workspace: ws,
            methodID: method,
            melChunkContext: mcc,
            vocabulary: vocab,
            vocabThresholds: thresholds,
            meetingFilter: meeting,
            force: force,
            tagSuffix: tagSuffix,
            log: log
        )
        if failed > 0 {
            throw ExitCode(1)
        }
    }
}

// MARK: - fluid load

struct FluidLoadCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "load",
        abstract: "Load a Fluid model once and measure load time"
    )

    @OptionGroup var workspaceOpt: WorkspaceOption

    @Option(name: .long, help: "Fluid method id (e.g. parakeet-ultra-v1)")
    var method: String

    func run() async throws {
        let ws = workspaceOpt.workspaceURL
        let log = workspaceOpt.openLog(command: "fluid-load")
        try await FluidLoadProbe.run(
            workspace: ws, methodID: method, log: log
        )
    }
}

// MARK: - fluid nemotron-probe

struct NemotronProbeCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "nemotron-probe",
        abstract: "Run FluidAudioCLI (Nemotron Unified) on confirmed meetings"
    )

    @OptionGroup var workspaceOpt: WorkspaceOption

    @Option(name: .long, help: "Path to the fluidaudiocli binary")
    var cli: String

    @Option(name: .long, help: "Process only these meeting IDs (e.g. m01 m03)")
    var meeting: [String] = []

    @Flag(name: .long, help: "Re-run meetings that already have completed output")
    var force: Bool = false

    func run() async throws {
        let ws = workspaceOpt.workspaceURL
        let log = workspaceOpt.openLog(command: "nemotron-probe")
        let (_, failed, _) = try await NemotronProbe.run(
            workspace: ws,
            cliPath: cli,
            meetingFilter: meeting,
            force: force,
            log: log
        )
        if failed > 0 {
            throw ExitCode(1)
        }
    }
}

// MARK: - Helpers

/// Load per-meeting vocabulary from a JSON file (map of meeting id -> [term]).
private func loadVocabulary(_ path: String?) throws -> [String: [String]] {
    guard let path else { return [:] }
    let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    let data = try Data(contentsOf: url)
    return try JSONDecoder().decode([String: [String]].self, from: data)
}

/// Parse the `--mel-chunk-context` string option into an optional Bool.
private func parseMelChunkContext(_ value: String?) throws -> Bool? {
    guard let value else { return nil }
    switch value.lowercased() {
    case "on", "true", "1": return true
    case "off", "false", "0": return false
    default:
        throw ValidationError(
            "Invalid --mel-chunk-context value '\(value)'. Use 'on' or 'off'."
        )
    }
}
