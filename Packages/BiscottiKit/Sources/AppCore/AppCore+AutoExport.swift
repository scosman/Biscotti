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
    func autoExportMarkdownIfNeeded(meetingID: UUID) {
        let logger = Logger(subsystem: "net.scosman.biscotti", category: "AutoExport")

        guard let directoryPath = autoExportMarkdownDirectory, !directoryPath.isEmpty else {
            return
        }
        guard transcription.jobs[meetingID] == .completed else {
            logger.debug("auto-export skipped: transcription did not complete")
            return
        }

        let store = self.store
        let timeZone = sendEnvironment.timeZone()
        let directory = URL(fileURLWithPath: directoryPath, isDirectory: true)

        Task.detached(priority: .utility) {
            do {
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
