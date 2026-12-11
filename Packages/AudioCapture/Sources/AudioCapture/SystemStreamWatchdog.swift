import Foundation

/// Decides whether the system-audio stream has stalled.
///
/// The Core Audio process tap can keep "running" while delivering either
/// nothing at all or only zero-filled buffers -- reported when AirPods
/// switch from A2DP to HFP as a call starts (GitHub #88). The default
/// output device does not change, so no route-change event fires and the
/// system track is silent for the rest of the session. The output-rate
/// listeners (`OutputDeviceFormatWatcher`) are the primary trigger for that
/// case; this watchdog is the backstop for a tap that stops without any
/// notification. `AudioRecorder` polls it and runs the existing
/// file-preserving `reconnect()` path when it reports a stall.
///
/// Pure function of timestamps so it is unit-testable without hardware.
/// `AudioRecorder` owns the polling task, the mic gate and the cooldown.
public enum SystemStreamWatchdog {
    /// Tuning for the watchdog. Injected into `AudioRecorder` so tests can
    /// use short windows; production uses `.default`.
    public struct Configuration: Sendable {
        /// How long the system stream may go without a non-zero buffer
        /// (while the mic is audibly live) before it counts as stalled.
        /// 3 s is well above the ~200-500 ms the HAL needs to settle a
        /// route or rate change, and short enough that a stalled call
        /// loses only a few seconds of the other side.
        public var stallWindow: Duration

        /// How often the recorder samples both engines' `streamHealth`.
        public var pollInterval: Duration

        /// Minimum time between stall-triggered reconnects. Stops a tap that
        /// genuinely cannot deliver audio (e.g. permission revoked mid-call)
        /// from being torn down and rebuilt every `stallWindow`.
        public var reconnectCooldown: Duration

        /// Ceiling for the cooldown, which doubles after each stall reconnect
        /// that brings no system audio back (see `StallReconnectCooldown`).
        /// All-zero system audio from a call app that keeps playing while
        /// the far side is silent looks like a stall; the backoff keeps a
        /// long silence from rebuilding the tap every 30 s.
        public var maxReconnectCooldown: Duration

        public init(
            stallWindow: Duration = .seconds(3),
            pollInterval: Duration = .milliseconds(500),
            reconnectCooldown: Duration = .seconds(30),
            maxReconnectCooldown: Duration = .seconds(600)
        ) {
            self.stallWindow = stallWindow
            self.pollInterval = pollInterval
            self.reconnectCooldown = reconnectCooldown
            self.maxReconnectCooldown = maxReconnectCooldown
        }

        public static let `default` = Configuration()
    }

    /// Why the stream is considered stalled.
    enum Stall: Equatable {
        /// The IOProc has delivered no buffer at all for the whole window.
        case noBuffers
        /// Buffers keep arriving but every sample in the window was zero,
        /// while another process is playing audio.
        case allZero
    }

    /// Evaluates one watchdog tick.
    ///
    /// - Parameters:
    ///   - system: the system engine's health snapshot.
    ///   - mic: the mic engine's health snapshot. The mic must have delivered
    ///     a non-zero buffer inside the window, otherwise the room is simply
    ///     quiet (or the mic is muted) and system silence proves nothing.
    ///   - armedAtNanos: host time of the last start/reconnect. Nothing
    ///     before it counts, so a fresh tap gets the full window to warm up.
    ///   - nowNanos: current host time.
    ///   - stallWindowNanos: `Configuration.stallWindow` in nanoseconds.
    ///   - isOtherAudioPlaying: whether a process other than ours is running
    ///     audio output. Asked only when the buffers are all zero: exact
    ///     silence is what the tap delivers when nothing plays (an in-person
    ///     meeting), so it counts as a stall only while something does.
    /// - Returns: the stall kind, or `nil` while the stream looks healthy.
    static func evaluate( // swiftlint:disable:this function_parameter_count
        system: StreamHealth,
        mic: StreamHealth,
        armedAtNanos: UInt64,
        nowNanos: UInt64,
        stallWindowNanos: UInt64,
        isOtherAudioPlaying: () -> Bool
    ) -> Stall? {
        guard nowNanos > stallWindowNanos else { return nil }
        let windowStart = nowNanos - stallWindowNanos

        // Not yet armed for a full window: the tap is still warming up.
        guard armedAtNanos <= windowStart else { return nil }

        // Mic gate: only trust system silence while the mic is audibly live.
        guard mic.lastNonZeroHostNanos > windowStart else { return nil }

        // Healthy: a non-zero system buffer landed inside the window.
        guard system.lastNonZeroHostNanos <= windowStart else { return nil }

        if system.lastBufferHostNanos <= windowStart { return .noBuffers }
        return isOtherAudioPlaying() ? .allZero : nil
    }
}

/// Cooldown between stall-triggered system reconnects, with backoff.
///
/// The first stall reconnect is followed by `base`. Each further one that
/// comes before the system stream has delivered any non-zero audio doubles
/// the cooldown, up to `maximum`. Non-zero system audio after a stall
/// reconnect proves it (or the stream) recovered, and resets the backoff.
/// Pure value type over host-clock nanoseconds, so it is unit-tested.
struct StallReconnectCooldown {
    let base: UInt64
    let maximum: UInt64

    /// Host time of the last stall reconnect; zero before the first.
    private(set) var lastReconnectNanos: UInt64 = 0

    /// Stall reconnects in a row with no non-zero system audio since the
    /// first of them.
    private(set) var unrecoveredReconnects = 0

    init(base: UInt64, maximum: UInt64) {
        self.base = base
        self.maximum = max(base, maximum)
    }

    /// Whether a stall reconnect must wait.
    func isActive(nowNanos: UInt64, systemLastNonZeroNanos: UInt64) -> Bool {
        guard lastReconnectNanos > 0 else { return false }
        return nowNanos &- lastReconnectNanos < cooldownNanos(systemLastNonZeroNanos: systemLastNonZeroNanos)
    }

    /// The cooldown that applies after the last stall reconnect.
    func cooldownNanos(systemLastNonZeroNanos: UInt64) -> UInt64 {
        let streak = recovered(systemLastNonZeroNanos) ? 1 : max(unrecoveredReconnects, 1)
        var cooldown = base
        for _ in 1 ..< streak {
            guard cooldown < maximum else { break }
            cooldown = cooldown > maximum / 2 ? maximum : cooldown * 2
        }
        return min(cooldown, maximum)
    }

    /// Records a stall reconnect starting at `nowNanos`.
    mutating func recordReconnect(nowNanos: UInt64, systemLastNonZeroNanos: UInt64) {
        unrecoveredReconnects = recovered(systemLastNonZeroNanos) ? 1 : unrecoveredReconnects + 1
        lastReconnectNanos = nowNanos
    }

    /// True before the first stall reconnect, or once non-zero system audio
    /// has arrived since the last one.
    private func recovered(_ systemLastNonZeroNanos: UInt64) -> Bool {
        lastReconnectNanos == 0 || systemLastNonZeroNanos > lastReconnectNanos
    }
}

extension Duration {
    /// Whole nanoseconds, saturating at `UInt64.max` for absurd values.
    var nanoseconds: UInt64 {
        let (seconds, attoseconds) = components
        guard seconds >= 0 else { return 0 }
        let (whole, overflow) = UInt64(seconds).multipliedReportingOverflow(by: 1_000_000_000)
        guard !overflow else { return .max }
        return whole + UInt64(attoseconds / 1_000_000_000)
    }
}
