import Foundation

/// One of the two recorded tracks, and the capture engine behind it.
enum Track: Hashable, CaseIterable {
    case mic
    case system
}

/// How hard a reconnect tries. `followRoute` is the plain reconnect (the mic
/// may keep a current engine); `rebuild` never keeps it. The system engine
/// does the same for both.
enum ReconnectMode: Comparable {
    case followRoute
    case rebuild
}

/// A request to re-check. Carries a reason for the logs and never any device
/// data: the supervisor reads the state itself.
struct Poke {
    /// Logged, never parsed.
    var reason: String
    /// Tracks whose engines are marked out of date whatever the snapshot says.
    var structural: Set<Track> = []
    /// How hard to reconnect the `structural` tracks.
    var mode: ReconnectMode = .followRoute
    /// The listeners must be registered again (coreaudiod restarted).
    var reregistersListeners = false
}

/// Every interval the supervisor uses. Tests shorten or keep these; the
/// defaults are the product values.
struct SupervisorTiming {
    var tick: Duration = .seconds(1)
    var debounce: Duration = .milliseconds(300)
    /// No buffer for this long means stalled. Also the time an attempt that
    /// returned has to deliver audio before it counts as failed.
    var stall: Duration = .seconds(3)
    var noAudioWhileReconnecting: Duration = .seconds(5)
    var silentMic: Duration = .seconds(5)
    var silentSystem: Duration = .seconds(10)
    /// Waits after the first failed attempts, in order.
    var fastRetries: [Duration] = [.milliseconds(300), .milliseconds(300)]
    /// Wait after every later failed attempt.
    var slowRetry: Duration = .seconds(2)

    /// The wait before the next attempt after `failures` failed attempts (1-based).
    func retryDelay(afterFailures failures: Int) -> Duration {
        failures >= 1 && failures <= fastRetries.count ? fastRetries[failures - 1] : slowRetry
    }
}

/// The supervisor's view of the pipeline, published to `AudioRecorder`.
struct PipelineStatus: Equatable {
    var state: PipelineState = .recording
    var warnings: CaptureWarnings = []
}

/// A track being recovered: from its first attempt until audio flows again.
struct Recovery: Equatable {
    var sinceNanos: UInt64
    /// Failed attempts so far.
    var attempts = 0
    /// An attempt in this recovery failed (threw, or returned without audio).
    /// Stays set until the track recovers, so `no…Audio` does not clear while
    /// a later attempt is still waiting for audio.
    var hadFailedAttempt = false
    /// Host time of the next attempt; 0 means as soon as possible.
    var nextAttemptNanos: UInt64 = 0
    /// Set when an attempt returns: audio must arrive after this time.
    var awaitingAudioSinceNanos: UInt64?
    /// When the latest attempt in this recovery returned; nil once one threw.
    /// Kept while waiting to retry after a no-audio failure, so audio that
    /// resumes during the wait recovers the track instead of being torn down
    /// by the retry.
    var lastReturnedNanos: UInt64?
    /// The track had already gone without buffers for longer than the stall
    /// limit when recovery began, so it reports no audio from the start.
    var startedWithoutAudio = false
}

/// The seams `RouteSupervisor` reads the world through. Plain instances: a
/// supervisor lives for one recording.
struct SupervisorDependencies {
    var reader: any RouteSnapshotReader
    var source: any AudioEventSource
    var clock: any SupervisorClock
    var timing = SupervisorTiming()
}

extension SupervisorDependencies {
    /// Core Audio seams on the host clock, with a listener source of its
    /// own. `AudioRecorder.live()` builds one per recorder.
    static func live() -> SupervisorDependencies {
        SupervisorDependencies(
            reader: LiveRouteSnapshotReader(),
            source: CoreAudioEventSource(),
            clock: HostSupervisorClock()
        )
    }
}

extension Duration {
    /// This duration in whole nanoseconds; negative durations are 0.
    var wholeNanoseconds: UInt64 {
        let (seconds, attoseconds) = components
        guard seconds >= 0, attoseconds >= 0 else { return 0 }
        return UInt64(seconds) * 1_000_000_000 + UInt64(attoseconds / 1_000_000_000)
    }
}

extension CaptureWarnings {
    /// Log names of the set warnings, in bit order.
    var names: [String] {
        let all: [(CaptureWarnings, String)] = [
            (.noMicAudio, "no_mic_audio"),
            (.noSystemAudio, "no_system_audio"),
            (.silentMicAudio, "silent_mic_audio"),
            (.silentSystemAudio, "silent_system_audio")
        ]
        return all.filter { contains($0.0) }.map(\.1)
    }
}

// Declared explicitly (not left to inference) so the test target, which sees
// these through `@testable import`, can rely on the conformances.

extension Track: Sendable {}
extension ReconnectMode: Sendable {}
extension Poke: Sendable {}
extension SupervisorTiming: Sendable {}
extension PipelineStatus: Sendable {}
extension Recovery: Sendable {}
extension SupervisorDependencies: Sendable {}
