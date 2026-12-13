import Foundation

/// Whether both tracks are capturing normally or one is being recovered.
///
/// There is no failed or disconnected state: recording never gives up while
/// it runs, so a long outage is `.reconnecting` plus a `no…Audio` warning.
public enum PipelineState: Sendable, Equatable {
    /// Both tracks are capturing normally.
    case recording
    /// At least one track is being recovered, including the waits between
    /// failed attempts.
    case reconnecting
}

/// Per-track problems a recording can have while it runs. Each track reports
/// on its own bits; both tracks can warn at once.
public struct CaptureWarnings: OptionSet, Sendable, Equatable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    /// Mic: no buffers are arriving; it is being recovered.
    public static let noMicAudio = CaptureWarnings(rawValue: 1 << 0)
    /// Mac audio: no buffers are arriving; it is being recovered.
    public static let noSystemAudio = CaptureWarnings(rawValue: 1 << 1)
    /// Mic: buffers are exact digital zeros (muted, revoked or broken).
    public static let silentMicAudio = CaptureWarnings(rawValue: 1 << 2)
    /// Mac audio: buffers are exact digital zeros. Informational: also true
    /// whenever nothing is playing.
    public static let silentSystemAudio = CaptureWarnings(rawValue: 1 << 3)
}

/// Observable snapshot of an active capture session.
///
/// Emitted periodically via `AudioRecorder.stateStream()`.
/// `micLevel` and `systemLevel` are RMS values in 0...1, but are
/// **unwired** by default (always 0) per phase 9 validation findings.
public struct CaptureState: Sendable, Equatable {
    public let isRecording: Bool
    public let elapsed: TimeInterval
    /// RMS level 0...1 for the mic stream. Unwired; always 0.
    public let micLevel: Float
    /// RMS level 0...1 for the system audio stream. Unwired; always 0.
    public let systemLevel: Float
    /// Shared `CACurrentMediaTime()` reference captured at start.
    public let startTimestamp: Double
    /// Pipeline state while recording. Carries no meaning when not recording.
    public let state: PipelineState
    /// Current per-track warnings. Always empty when not recording.
    public let warnings: CaptureWarnings

    public init(
        isRecording: Bool,
        elapsed: TimeInterval,
        micLevel: Float,
        systemLevel: Float,
        startTimestamp: Double,
        state: PipelineState = .recording,
        warnings: CaptureWarnings = []
    ) {
        self.isRecording = isRecording
        self.elapsed = elapsed
        self.micLevel = micLevel
        self.systemLevel = systemLevel
        self.startTimestamp = startTimestamp
        self.state = state
        self.warnings = warnings
    }

    /// The resting state before any capture has started.
    public static let idle = CaptureState(
        isRecording: false,
        elapsed: 0,
        micLevel: 0,
        systemLevel: 0,
        startTimestamp: 0
    )
}
