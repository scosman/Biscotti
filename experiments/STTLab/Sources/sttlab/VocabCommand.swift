import ArgumentParser
import Foundation
import STTLabHome

struct VocabCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "vocab",
        abstract: "Vocabulary tools",
        subcommands: [VocabExportCommand.self],
        defaultSubcommand: VocabExportCommand.self
    )
}

// MARK: - vocab export

struct VocabExportCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "export",
        abstract: "Export each meeting's real effective vocabulary to a JSON file"
    )

    @OptionGroup var workspaceOpt: WorkspaceOption

    @Option(name: .long, help: "Output path for the per-meeting vocabulary JSON")
    var out: String

    @Option(name: .long, help: "Path to a JSON array of extra terms to add to every meeting")
    var extra: String?

    func run() async throws {
        try await VocabExporter.export(
            workspace: workspaceOpt.workspaceURL,
            outputPath: out,
            extraTermsPath: extra,
            log: workspaceOpt.openLog(command: "vocab-export")
        )
    }
}
