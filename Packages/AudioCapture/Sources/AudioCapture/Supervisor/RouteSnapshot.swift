import CoreAudio
import Foundation

/// What capture needs to know about one default device.
struct DeviceFacts: Equatable {
    var id: AudioObjectID
    /// Nil when unreadable.
    var nominalRate: Double?
}

/// The system tap's stream shape.
struct TapShape: Equatable {
    var sampleRate: Double
    var channels: UInt32
}

/// The audio state relevant to capture, read fresh at each check. A nil field
/// could not be read and never triggers a reconnect.
struct RouteSnapshot: Equatable {
    var input: DeviceFacts?
    var output: DeviceFacts?
    /// Nil when there is no tap or its format is unreadable.
    var tapFormat: TapShape?
}

/// The snapshot fields an engine was (re)built against, recorded by the engine
/// itself at build time (the mic engine also restarts without the supervisor).
struct EngineBuildInfo: Equatable {
    /// The default input (mic) or output (system) at build time.
    var device: DeviceFacts
    /// System only.
    var tap: AudioObjectID?
    /// System only.
    var tapFormat: TapShape?
}

/// Reads the current `RouteSnapshot`.
protocol RouteSnapshotReader: Sendable {
    /// `tap` is the system engine's current tap, whose format is read; nil
    /// when the system engine has none.
    func read(tap: AudioObjectID?) -> RouteSnapshot
}

/// Reads the snapshot from Core Audio. Holds no lock around any read.
struct LiveRouteSnapshotReader: RouteSnapshotReader {
    func read(tap: AudioObjectID?) -> RouteSnapshot {
        let tapFormat = tap.flatMap { $0 == kAudioObjectUnknown ? nil : CoreAudioHelpers.tapFormat($0) }
        return RouteSnapshot(
            input: Self.defaultDeviceFacts(input: true),
            output: Self.defaultDeviceFacts(input: false),
            tapFormat: tapFormat.map { TapShape(sampleRate: $0.mSampleRate, channels: $0.mChannelsPerFrame) }
        )
    }

    /// The default input (or output) device's ID and nominal rate; nil when
    /// there is none or it cannot be read. The engines record this at build
    /// time, so a check compares like with like.
    static func defaultDeviceFacts(input: Bool) -> DeviceFacts? {
        let deviceID = input ? CoreAudioHelpers.defaultInputDeviceID() : CoreAudioHelpers.defaultOutputDeviceID()
        guard let deviceID, deviceID != kAudioObjectUnknown else { return nil }
        return DeviceFacts(id: deviceID, nominalRate: CoreAudioHelpers.nominalSampleRate(for: deviceID))
    }
}

extension DeviceFacts: CustomStringConvertible {
    var description: String {
        "#\(id)@\(nominalRate.map { String(format: "%.0fHz", $0) } ?? "?Hz")"
    }
}

extension TapShape: CustomStringConvertible {
    var description: String {
        String(format: "%.0fHz/%uch", sampleRate, channels)
    }
}

// Declared explicitly (not left to inference) so the test target, which sees
// these through `@testable import`, can rely on the conformances.

extension DeviceFacts: Sendable {}
extension TapShape: Sendable {}
extension RouteSnapshot: Sendable {}
extension EngineBuildInfo: Sendable {}
