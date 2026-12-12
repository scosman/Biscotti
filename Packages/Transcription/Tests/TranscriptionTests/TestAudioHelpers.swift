import AVFoundation
import Foundation

/// Shared audio helpers for AI test suites.
enum TestAudioHelpers {
    /// Returns the duration of an audio file in seconds.
    static func audioDuration(_ url: URL) throws -> TimeInterval {
        let file = try AVAudioFile(forReading: url)
        let frames = AVAudioFrameCount(file.length)
        let sampleRate = file.processingFormat.sampleRate
        guard sampleRate > 0 else {
            throw AudioDurationError.invalidSampleRate
        }
        return Double(frames) / sampleRate
    }

    enum AudioDurationError: Error, CustomStringConvertible {
        case invalidSampleRate

        var description: String {
            "Audio file has invalid sample rate (0)"
        }
    }
}
