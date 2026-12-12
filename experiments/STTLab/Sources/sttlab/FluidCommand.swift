import ArgumentParser
import Foundation
@_spi(STTLab) import STTLabHome
@_spi(STTLab) import Transcription

struct FluidCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "fluid",
        abstract: "Run Fluid transcription models",
        subcommands: [
            FluidRunCommand.self,
            FluidBoostCommand.self,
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

    @Option(
        name: .long,
        help: "Override Cohere transcript mode: verbatim or clean (catalog default: clean)"
    )
    var transcriptMode: String?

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

    @Flag(name: .long, help: "Re-run meetings that already have completed output")
    var force: Bool = false

    func run() async throws {
        let mcc: Bool? = try parseMelChunkContext(melChunkContext)
        let txMode: String? = try parseTranscriptMode(transcriptMode)
        let ws = workspaceOpt.workspaceURL
        let log = workspaceOpt.openLog(command: "fluid-run")
        let vocab: [String: [String]] = try loadVocabulary(vocabJson)
        if !vocab.isEmpty {
            log.log("Loaded vocabulary for \(vocab.count) meeting(s)")
        }
        let (_, failed, _) = try await FluidRunner.run(
            workspace: ws,
            methodID: method,
            melChunkContext: mcc,
            cohereTranscriptMode: txMode,
            vocabulary: vocab,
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

// MARK: - fluid boost

struct FluidBoostCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "boost",
        abstract: "Re-run vocabulary boosting offline on saved Parakeet tokens"
    )

    @OptionGroup var workspaceOpt: WorkspaceOption

    @Option(name: .long, help: "Saved run tag to read tokens from (e.g. parakeet-ultra-v2)")
    var from: String

    @Option(name: .long, help: "Suffix for the output run tag")
    var tagSuffix: String

    @Option(name: .long, help: "Per-meeting vocabulary JSON (meeting id -> [term])")
    var vocabJson: String

    @Option(name: .long, help: "Gate: production (default) or off (every candidate HIGH)")
    var gate: String = "production"

    @Option(name: .long, help: "Process only these meeting IDs")
    var meeting: [String] = []

    func run() async throws {
        let gateValue: FluidVocabularyBooster.Gate = switch gate.lowercased() {
        case "off": .off
        case "production": .production
        default:
            throw ValidationError("--gate must be 'production' or 'off'")
        }
        try await FluidBoostRunner.run(
            workspace: workspaceOpt.workspaceURL,
            fromTag: from,
            suffix: tagSuffix,
            vocabulary: try loadVocabulary(vocabJson),
            gate: gateValue,
            meetingFilter: meeting,
            log: workspaceOpt.openLog(command: "fluid-boost")
        )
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

/// Parse the `--transcript-mode` string option into a validated string.
private func parseTranscriptMode(_ value: String?) throws -> String? {
    guard let value else { return nil }
    switch value.lowercased() {
    case "verbatim": return "verbatim"
    case "clean": return "clean"
    default:
        throw ValidationError(
            "Invalid --transcript-mode value '\(value)'. Use 'verbatim' or 'clean'."
        )
    }
}
