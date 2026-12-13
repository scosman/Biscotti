import Foundation

/// One track's facts for `StatusPolicy`.
struct TrackStatusInput {
    /// Non-nil while the track is being recovered.
    var recovery: Recovery?
    var health: TrackHealthReading
    /// The later of the recording start and the last attempt's completion.
    var stallBaseNanos: UInt64
}

/// Computes the published pipeline state and warnings from both tracks.
enum StatusPolicy {
    static func compute(
        mic: TrackStatusInput,
        system: TrackStatusInput,
        nowNanos: UInt64,
        timing: SupervisorTiming
    ) -> PipelineStatus {
        var warnings: CaptureWarnings = []
        let micAudio = audio(mic, silentAfter: timing.silentMic, nowNanos: nowNanos, timing: timing)
        if micAudio.missing { warnings.insert(.noMicAudio) }
        if micAudio.silent { warnings.insert(.silentMicAudio) }
        let systemAudio = audio(system, silentAfter: timing.silentSystem, nowNanos: nowNanos, timing: timing)
        if systemAudio.missing { warnings.insert(.noSystemAudio) }
        if systemAudio.silent { warnings.insert(.silentSystemAudio) }

        let recovering = mic.recovery != nil || system.recovery != nil
        return PipelineStatus(state: recovering ? .reconnecting : .recording, warnings: warnings)
    }

    /// `missing`: no buffers arriving. While recovering that means recovery
    /// began from a stall, any attempt in it failed, or recovery has run past
    /// `noAudioWhileReconnecting`, so an ordinary switch never reports it.
    /// Otherwise it means stalled.
    /// `silent`: exact zeros for `silentAfter`; only reported while audio flows.
    private static func audio(
        _ input: TrackStatusInput,
        silentAfter: Duration,
        nowNanos: UInt64,
        timing: SupervisorTiming
    ) -> (missing: Bool, silent: Bool) {
        let missing: Bool
        if let recovery = input.recovery {
            let recoveringFor = nowNanos >= recovery.sinceNanos ? nowNanos - recovery.sinceNanos : 0
            missing = recovery.startedWithoutAudio || recovery.hadFailedAttempt || recoveringFor > timing.noAudioWhileReconnecting.wholeNanoseconds
        } else {
            let gap = ReconnectPolicy.nanosWithoutBuffers(
                health: input.health, stallBaseNanos: input.stallBaseNanos, nowNanos: nowNanos
            ) ?? 0
            missing = gap > timing.stall.wholeNanoseconds
        }

        guard input.recovery == nil, !missing,
              let lastBuffer = input.health.lastBufferHostNanos,
              let zeroRunStart = input.health.zeroRunStartHostNanos,
              lastBuffer >= zeroRunStart
        else { return (missing, false) }
        return (missing, lastBuffer - zeroRunStart >= silentAfter.wholeNanoseconds)
    }
}

// Declared explicitly (not left to inference) so the test target, which sees
// these through `@testable import`, can rely on the conformances.

extension TrackStatusInput: Sendable {}
