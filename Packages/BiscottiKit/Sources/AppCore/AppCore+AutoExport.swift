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
    /// The folder is read from the persisted setting, never from the cached
    /// copy: the cache can lag a just-saved change in either direction (a
    /// stale nil would drop an enabled export, a stale path would keep
    /// writing after Turn Off). It is read once to skip early and again right
    /// before the write, so a change made while the meeting was being read
    /// still applies.
    ///
    /// Exports for the same meeting are chained: each waits for the previous
    /// one, so an older snapshot can never overwrite a newer file.
    func autoExportMarkdownIfNeeded(meetingID: UUID) {
        let logger = Logger(subsystem: "net.scosman.biscotti", category: "AutoExport")

        guard transcription.jobs[meetingID] == .completed else {
            logger.debug("auto-export skipped: transcription did not complete")
            return
        }

        let store = self.store
        let timeZone = sendEnvironment.timeZone()
        let previous = autoExportTasks[meetingID]?.task

        let token = UUID()
        let task = Task.detached(priority: .utility) { [weak self] in
            defer {
                Task { @MainActor in
                    if self?.autoExportTasks[meetingID]?.token == token {
                        self?.autoExportTasks[meetingID] = nil
                    }
                }
            }
            await previous?.value
            do {
                guard try await persistedAutoExportDirectory(store) != nil else {
                    logger.debug("auto-export skipped: automatic export is off")
                    return
                }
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
                // The final folder read and the write run together inside one
                // serialized writer, so a pending export can't sit on a stale
                // folder while another export holds the write lock.
                guard let url = try await autoExportWriter.write(file, store: store) else {
                    logger.debug("auto-export skipped: turned off before the write")
                    return
                }
                // Filenames carry the meeting title, so they stay private in the log.
                logger.info("auto-exported meeting to \(url.lastPathComponent, privacy: .private)")
            } catch {
                logger.error("auto-export failed: \(error.localizedDescription)")
            }
        }
        autoExportTasks[meetingID] = (token, task)
    }
}

/// Serializes the last step of every export: read the persisted folder, then
/// write. Nothing suspends between the read and the write, and actor
/// serialization (not a lock held across an `await`) keeps concurrent exports
/// from queueing on a folder that was read before they waited.
private actor AutoExportWriter {
    /// Writes `file` into the current persisted folder.
    /// - Returns: the written URL, or nil when automatic export is off.
    func write(_ file: MarkdownAutoExporter.File, store: DataStore) async throws -> URL? {
        guard let directory = try await persistedAutoExportDirectory(store) else { return nil }
        return try MarkdownAutoExporter.write(file, toDirectory: directory)
    }
}

private let autoExportWriter = AutoExportWriter()

/// The export folder from the persisted settings, or nil when the export
/// is off.
private func persistedAutoExportDirectory(_ store: DataStore) async throws -> URL? {
    guard let path = try await store.settings().autoExportMarkdownDirectory, !path.isEmpty else {
        return nil
    }
    return URL(fileURLWithPath: path, isDirectory: true)
}
