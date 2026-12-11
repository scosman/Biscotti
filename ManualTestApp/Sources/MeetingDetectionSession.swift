import Foundation
import ManualTestKit
import MeetingCatalog
import MeetingDetection
import Observation

/// One live run of the Meeting Detection playbook: a production
/// `MeetingDetector` (live Core Audio source, real clock) whose
/// diagnostics feed an on-screen timeline and a per-session log file.
///
/// Detector only — no recording, no AppCore, so no auto-stop can derail
/// the run.
@MainActor @Observable
final class MeetingDetectionSession {
    // TODO: If the mic-switch / DAC steps do not reproduce the in-app countdown,
    // add an optional concurrent `AudioRecorder` run: in the real app Biscotti's
    // own VPIO mic capture is live during these blips, and its engine restart on
    // a route change may shift when other processes' `IsRunningInput` flips.

    struct Entry: Identifiable {
        let id: Int
        let date: Date
        let stepID: String?
        let text: String
        /// Whether this line reports an emitted `DetectionEvent`.
        let isEvent: Bool
    }

    private(set) var entries: [Entry] = []
    private(set) var activeStepID: String?
    private(set) var logFileURL: URL?
    private(set) var errorMessage: String?

    /// True from Start until the stopped detector's stream has drained.
    var isRunning: Bool {
        consumeTask != nil
    }

    /// Where session log files are created.
    var logsDirectoryPath: String {
        logsDirectory.path
    }

    private let logsDirectory: URL
    @ObservationIgnored private var detector: MeetingDetector?
    @ObservationIgnored private var logFile: PlaybookLogFile?
    private var consumeTask: Task<Void, Never>?

    init(logsDirectory: URL) {
        self.logsDirectory = logsDirectory
    }

    /// Opens a new session log file and starts a fresh detector.
    func start() {
        guard consumeTask == nil else { return }
        errorMessage = nil
        entries = []

        let file: PlaybookLogFile
        do {
            file = try PlaybookLogFile.create(
                in: logsDirectory,
                scriptID: TestScript.meetingDetection.id,
                startedAt: .now
            )
        } catch {
            errorMessage = "Could not create the session log: \(error.localizedDescription)"
            return
        }
        logFile = file
        logFileURL = file.url

        let detector = MeetingDetector(catalog: BundledMeetingCatalog())
        self.detector = detector
        let stream = detector.diagnostics()
        consumeTask = Task { [weak self] in
            for await diagnostic in stream {
                self?.record(diagnostic.logDescription, isEvent: diagnostic.emittedEvent != nil)
            }
            self?.finishSession()
        }

        record(
            "session start: macOS \(ProcessInfo.processInfo.operatingSystemVersionString); "
                + "detector micStopDebounce=\(detector.micStopDebounce) "
                + "startDebounce=\(detector.startDebounce) stopDebounce=\(detector.stopDebounce)",
            isEvent: false
        )
        beginStep(activeStepID ?? TestScript.meetingDetectionPhases.first?.id)
        detector.start()
    }

    /// Stops the detector. Its final diagnostics drain into the log before
    /// the session file is closed.
    func stop() {
        detector?.stop()
        detector = nil
    }

    /// Marks `stepID` active: later lines are attributed to it and a
    /// marker is written to the log.
    func beginStep(_ stepID: String?) {
        guard let stepID, stepID != logFile?.activeStepID else { return }
        activeStepID = stepID
        guard let logFile else { return }
        do {
            try logFile.beginStep(stepID)
            appendEntry(text: PlaybookLogFormat().stepMarker(stepID: stepID), isEvent: false)
        } catch {
            errorMessage = "Log write failed: \(error.localizedDescription)"
        }
    }

    private func record(_ text: String, isEvent: Bool) {
        guard let logFile else { return }
        do {
            try logFile.append(text)
        } catch {
            errorMessage = "Log write failed: \(error.localizedDescription)"
        }
        appendEntry(text: text, isEvent: isEvent)
    }

    private func appendEntry(text: String, isEvent: Bool) {
        entries.append(Entry(
            id: entries.count,
            date: .now,
            stepID: logFile?.activeStepID,
            text: text,
            isEvent: isEvent
        ))
    }

    private func finishSession() {
        record("session end", isEvent: false)
        logFile = nil
        consumeTask = nil
    }
}
