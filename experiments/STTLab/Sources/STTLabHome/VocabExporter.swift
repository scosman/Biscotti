import DataStore
import Foundation
import STTLabCore
import Vocabulary

/// Exports the real effective vocabulary for each STTLab meeting, optionally
/// adding an extra term list (the validation jargon list) to every meeting.
///
/// Reads `selection.json` (meetingID -> meetingUUID) and the Biscotti store
/// to assemble vocabulary as `VocabularyService` would, with custom vocabulary
/// and calendar vocabulary forced on.
public enum VocabExporter {
    /// Export per-meeting vocabulary to a JSON file.
    ///
    /// - Parameters:
    ///   - workspace: The workspace directory URL.
    ///   - outputPath: Where to write the `{mid: [terms]}` JSON file.
    ///   - extraTermsPath: Optional path to a JSON array of extra terms to add to every meeting.
    ///   - log: Logger for status output.
    public static func export(
        workspace: URL,
        outputPath: String,
        extraTermsPath: String?,
        log: RunLog
    ) async throws {
        // Load extra terms if provided.
        let extraTerms: [String] = try loadExtraTerms(extraTermsPath)
        if !extraTerms.isEmpty {
            log.log("Loaded \(extraTerms.count) extra term(s)")
        }

        // Read selection.json to map meetingID -> meetingUUID.
        let selectionURL = workspace.appendingPathComponent("selection.json")
        let selection: SelectionFile = try JSONFiles.read(from: selectionURL)
        let entries = selection.meetings.filter { $0.meetingID != nil }
        guard !entries.isEmpty else {
            log.log("No meetings with meetingID in selection.json")
            return
        }

        // Open the Biscotti store via the shared scratch-copy helper.
        let storeRoot = ProductionSettings.downloadBase()
        let scratch = workspace.appendingPathComponent("scratch-vocab-export")
        let store = try StoreReader.openScratchStore(
            storeRoot: storeRoot, scratch: scratch, log: log
        )
        defer { try? FileManager.default.removeItem(at: scratch) }
        let vocabService = VocabularyService(store: store)

        // Build vocabulary per meeting.
        var result: [String: [String]] = [:]
        for entry in entries {
            guard let mid = entry.meetingID else { continue }
            let terms = await vocabService.assembledVocabulary(
                meetingID: entry.meetingUUID,
                forceCalendarEnabled: true
            )

            // Merge with extra terms, deduplicating case-insensitively (keep first).
            var seen = Set<String>()
            var merged: [String] = []
            for term in terms + extraTerms {
                let key = term.lowercased()
                if !seen.contains(key) {
                    seen.insert(key)
                    merged.append(term)
                }
            }

            result[mid] = merged
            log.log("\(mid): \(merged.count) term(s) (\(terms.count) store + \(extraTerms.count) extra, after dedup)")
        }

        // Write output.
        let outputURL = URL(fileURLWithPath: (outputPath as NSString).expandingTildeInPath)
        try JSONFiles.write(result, to: outputURL)
        log.log("Wrote vocabulary for \(result.count) meeting(s) to \(outputURL.path)")
    }

    // MARK: - Private

    private static func loadExtraTerms(_ path: String?) throws -> [String] {
        guard let path else { return [] }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode([String].self, from: data)
    }
}
