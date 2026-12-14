import AudioCapture
import AVFoundation
import ManualTestKit
import OSLog
import Synchronization

/// Reads what a scenario recording left behind: the audiocapture log lines
/// (in-process, so no sudo), the two track files, and the status history.
enum ScenarioEvidenceReader {
    static let subsystem = "net.scosman.biscotti.audiocapture"

    /// The audiocapture subsystem's notice-and-above lines from a second
    /// before `from` (when `start()` was called) on, timed from `start` (when
    /// it returned). AudioCapture runs in this process, so the
    /// current-process store holds them.
    static func logLines(from requested: Date, timedFrom start: Date) throws -> [LogLine] {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let from = requested.addingTimeInterval(-1)
        let entries = try store.getEntries(
            at: store.position(date: from),
            matching: NSPredicate(format: "subsystem == %@", subsystem)
        )
        let kept: Set<OSLogEntryLog.Level> = [.notice, .error, .fault]
        return entries.compactMap { entry -> LogLine? in
            guard let log = entry as? OSLogEntryLog, kept.contains(log.level), log.date >= from else { return nil }
            return LogLine(time: log.date.timeIntervalSince(start), category: log.category, message: log.composedMessage)
        }
    }

    /// The ADTS measurement and decoded audio of one track file.
    static func track(at url: URL) -> TrackEvidence {
        let adts = (try? Data(contentsOf: url)).map { ADTSTrack(parsing: $0) }
        return TrackEvidence(adts: adts, decoded: decode(url))
    }

    private static func decode(_ url: URL) -> DecodedTrack? {
        guard let file = try? AVAudioFile(forReading: url),
              file.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))
        else { return nil }
        do {
            try file.read(into: buffer)
        } catch {
            return nil
        }
        guard let channel = buffer.floatChannelData?[0] else { return nil }
        let samples = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        return DecodedTrack(sampleRate: file.processingFormat.sampleRate, samples: samples)
    }
}

/// Collects a recording's status history from its `stateStream()`.
final class StatusTimelineCollector: Sendable {
    private let start: Date
    private let timeline = Mutex(StatusTimeline())

    init(start: Date) {
        self.start = start
    }

    var current: StatusTimeline {
        timeline.withLock { $0 }
    }

    /// Follows `stream` until it ends (the recorder stopped).
    func follow(_ stream: AsyncStream<CaptureState>) -> Task<Void, Never> {
        Task {
            for await state in stream where state.isRecording {
                add(state)
            }
        }
    }

    private func add(_ state: CaptureState) {
        let names: [(CaptureWarnings, CaptureWarningName)] = [
            (.noMicAudio, .noMicAudio),
            (.noSystemAudio, .noSystemAudio),
            (.silentMicAudio, .silentMicAudio),
            (.silentSystemAudio, .silentSystemAudio)
        ]
        let sample = StatusSample(
            time: Date().timeIntervalSince(start),
            reconnecting: state.state == .reconnecting,
            warnings: Set(names.filter { state.warnings.contains($0.0) }.map(\.1))
        )
        timeline.withLock { $0.append(sample) }
    }
}
