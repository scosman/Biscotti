import Foundation

/// Why an engine is reconnected; logged.
enum ReconnectReason: Equatable, CustomStringConvertible {
    case noHardware
    case structural
    case deviceSwitched
    case deviceRateChanged
    case tapFormatChanged
    case stalled(seconds: Double)

    var description: String {
        switch self {
        case .noHardware: "no hardware built"
        case .structural: "structural poke"
        case .deviceSwitched: "default device switched"
        case .deviceRateChanged: "device rate changed"
        case .tapFormatChanged: "tap format changed"
        case let .stalled(seconds): "stalled \(String(format: "%.1f", seconds))s"
        }
    }
}

enum ReconnectDecision: Equatable {
    case keep
    case reconnect(ReconnectMode, ReconnectReason)
}

/// Everything `ReconnectPolicy` needs to decide for one engine.
struct DecisionInput {
    var track: Track
    var snapshot: RouteSnapshot
    /// Nil when the engine has no hardware built.
    var built: EngineBuildInfo?
    /// A structural poke bumped the epoch since the engine was built.
    var epochStale: Bool
    /// The mode the structural pokes asked for.
    var requestedMode: ReconnectMode
    var health: TrackHealthReading
    /// The later of the recording start and the last attempt's completion.
    var stallBaseNanos: UInt64
    var nowNanos: UInt64
    var timing: SupervisorTiming
}

/// Decides whether an engine that is not being recovered needs a reconnect.
/// First match wins. Unreadable values never trigger a reconnect.
enum ReconnectPolicy {
    /// Rates closer than this are the same rate.
    static let rateTolerance = 1.0

    static func decide(_ input: DecisionInput) -> ReconnectDecision {
        guard let built = input.built else { return .reconnect(.rebuild, .noHardware) }
        if input.epochStale { return .reconnect(input.requestedMode, .structural) }

        let current = input.track == .mic ? input.snapshot.input : input.snapshot.output
        if let current, current.id != built.device.id {
            return .reconnect(.followRoute, .deviceSwitched)
        }
        if let currentRate = current?.nominalRate, let builtRate = built.device.nominalRate,
           !sameRate(currentRate, builtRate)
        {
            return .reconnect(.rebuild, .deviceRateChanged)
        }
        if input.track == .system, let currentTap = input.snapshot.tapFormat, let builtTap = built.tapFormat,
           !sameRate(currentTap.sampleRate, builtTap.sampleRate) || currentTap.channels != builtTap.channels
        {
            return .reconnect(.rebuild, .tapFormatChanged)
        }
        if let gap = nanosWithoutBuffers(health: input.health, stallBaseNanos: input.stallBaseNanos, nowNanos: input.nowNanos),
           gap > input.timing.stall.wholeNanoseconds
        {
            return .reconnect(.rebuild, .stalled(seconds: Double(gap) / 1e9))
        }
        return .keep
    }

    /// How long since the later of the last buffer and `stallBaseNanos`; nil
    /// if that is in the future.
    static func nanosWithoutBuffers(health: TrackHealthReading, stallBaseNanos: UInt64, nowNanos: UInt64) -> UInt64? {
        let base = max(health.lastBufferHostNanos ?? 0, stallBaseNanos)
        return nowNanos >= base ? nowNanos - base : nil
    }

    private static func sameRate(_ lhs: Double, _ rhs: Double) -> Bool {
        abs(lhs - rhs) < rateTolerance
    }
}

// Declared explicitly (not left to inference) so the test target, which sees
// these through `@testable import`, can rely on the conformances.

extension ReconnectReason: Sendable {}
extension ReconnectDecision: Sendable {}
extension DecisionInput: Sendable {}
