import DataStore
import Foundation
import ImportExport
import os

extension AppCore {
    /// Writes a Markdown file for a meeting whose post-processing just ran,
    /// when the user has turned on automatic export.
    ///
    /// Skipped unless the folder is set, the transcript was produced
    /// (`.completed`), and the meeting was recorded live (not bulk-imported).
    /// The write runs in a detached task, so it never delays the queue. Errors
    /// are logged and never surface to the caller.
    ///
    /// The cached folder is only a cheap early-out. The task re-reads the
    /// persisted setting before writing, so a Turn Off that was saved but not
    /// yet propagated to the cache still stops exports that start after it.
    func autoExportMarkdownIfNeeded(meetingID: UUID) {
        let logger = Logger(subsystem: "net.scosman.biscotti", category: "AutoExport")

        guard let cachedPath = autoExportMarkdownDirectory, !cachedPath.isEmpty else {
            return
        }
        guard transcription.jobs[meetingID] == .completed else {
            logger.debug("auto-export skipped: transcription did not complete")
            return
        }

        let store = self.store
        let timeZone = sendEnvironment.timeZone()

        let token = UUID()
        autoExportTasks[token] = Task.detached(priority: .utility) { [weak self] in
            defer { Task { @MainActor in self?.autoExportTasks[token] = nil } }
            do {
                guard let directoryPath = try await store.settings().autoExportMarkdownDirectory,
                      !directoryPath.isEmpty
                else {
                    logger.debug("auto-export skipped: turned off before the export started")
                    return
                }
                let directory = URL(fileURLWithPath: directoryPath, isDirectory: true)
                if let batch = try await store.meetingImportBatch(id: meetingID) {
                    logger.debug("auto-export skipped: meeting is from import batch \(batch)")
                    return
                }
                guard let detail = try await store.meetingDetail(id: meetingID) else {
                    logger.warning("auto-export skipped: meeting not found")
                    return
                }
                let file = MarkdownAutoExporter.makeFile(
                    ExportSource(detail: detail), timeZone: timeZone
                )
                let url = try MarkdownAutoExporter.write(file, toDirectory: directory)
                logger.info("auto-exported meeting to \(url.lastPathComponent, privacy: .public)")
            } catch {
                logger.error("auto-export failed: \(error.localizedDescription)")
            }
        }
    }
}
