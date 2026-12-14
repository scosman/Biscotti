import CoreAudio
import Foundation
import Synchronization
import Testing
@testable import AudioCapture

/// Collects every status the supervisor publishes.
final class StatusRecorder: Sendable {
    private let statuses = Mutex<[PipelineStatus]>([])

    func record(_ status: PipelineStatus) {
        statuses.withLock { $0.append(status) }
    }

    var all: [PipelineStatus] {
        statuses.withLock { $0 }
    }

    /// The last published status, or the initial one if none was published.
    var latest: PipelineStatus {
        all.last ?? PipelineStatus()
    }
}

/// Host times at which something happened.
final class TimeLog: Sendable {
    private let times = Mutex<[UInt64]>([])

    func append(_ nanos: UInt64) {
        times.withLock { $0.append(nanos) }
    }

    var all: [UInt64] {
        times.withLock { $0 }
    }

    /// Seconds between consecutive entries, rounded to milliseconds.
    var gapsInSeconds: [Double] {
        let times = all
        return zip(times.dropFirst(), times).map { later, earlier in
            (Double(later - earlier) / 1e6).rounded() / 1000
        }
    }
}

/// What a fake engine's writer records on each harness step.
enum FeedSignal {
    case sound
    case zeros
    case noBuffers
}

/// A `RouteSupervisor` over fakes, driven by a manual clock. Each step of
/// `advance` first records one buffer per engine (per `signal`) at the current
/// time, then moves the clock and lets the supervisor catch up.
final class SupervisorHarness {
    static let input = DeviceFacts(id: 10, nominalRate: 48000)
    static let output = DeviceFacts(id: 20, nominalRate: 48000)
    static let tapID: AudioObjectID = 99
    static let tap = TapShape(sampleRate: 48000, channels: 2)
    static let snapshot = RouteSnapshot(input: input, output: output, tapFormat: tap)
    static let micBuild = EngineBuildInfo(device: input)
    static let systemBuild = EngineBuildInfo(device: output, tap: tapID, tapFormat: tap)

    static let inputChanged = Poke(reason: "default input changed", structural: [.mic])
    static let outputChanged = Poke(reason: "default output changed", structural: [.system])
    static let serviceRestarted = Poke(
        reason: "coreaudiod restarted", structural: [.mic, .system], mode: .rebuild, reregistersListeners: true
    )
    static let forceReconnect = Poke(reason: "force", structural: [.mic, .system], mode: .rebuild)
    static let plain = Poke(reason: "plain")

    let clock: ManualSupervisorClock
    let reader: FakeSnapshotReader
    let source: FakeEventSource
    let mic: FakeCaptureEngine
    let system: FakeCaptureEngine
    let statuses: StatusRecorder
    let systemReconnectTimes: TimeLog
    let supervisor: RouteSupervisor
    var signal: [Track: FeedSignal] = [.mic: .sound, .system: .sound]

    init(timing: SupervisorTiming = SupervisorTiming()) {
        let clock = ManualSupervisorClock()
        let reader = FakeSnapshotReader(snapshot: Self.snapshot)
        let source = FakeEventSource()
        let mic = FakeCaptureEngine()
        let system = FakeCaptureEngine()
        let statuses = StatusRecorder()
        let systemTimes = TimeLog()
        mic.setBuildInfo(Self.micBuild)
        mic.setReconnectBuildInfo(Self.micBuild)
        system.setBuildInfo(Self.systemBuild)
        system.setReconnectBuildInfo(Self.systemBuild)
        system.setOnReconnect { systemTimes.append(clock.nowNanos()) }

        self.clock = clock
        self.reader = reader
        self.source = source
        self.mic = mic
        self.system = system
        self.statuses = statuses
        systemReconnectTimes = systemTimes
        supervisor = RouteSupervisor(
            mic: mic,
            system: system,
            dependencies: SupervisorDependencies(reader: reader, source: source, clock: clock, timing: timing),
            onStatus: { statuses.record($0) }
        )
    }

    /// A harness whose supervisor has started at time 0.
    static func started(timing: SupervisorTiming = SupervisorTiming()) async -> SupervisorHarness {
        let harness = SupervisorHarness(timing: timing)
        await harness.start()
        return harness
    }

    func engine(_ track: Track) -> FakeCaptureEngine {
        track == .mic ? mic : system
    }

    func start() async {
        feedSignals()
        await supervisor.start()
        await settle()
    }

    /// Fires a poke the way a listener does and lets the supervisor take it.
    func fire(_ poke: Poke) async {
        source.fire(poke)
        await settle()
    }

    /// Moves time forward in `step`s, feeding each engine before every step.
    func advance(_ duration: Duration, step: Duration = .milliseconds(100)) async {
        var remaining = duration
        while remaining > .zero {
            let slice = min(step, remaining)
            feedSignals()
            await clock.advance(by: slice) { await self.settle() }
            remaining -= slice
        }
    }

    /// Makes the default input `device`; the mic's next rebuild records it.
    func switchInput(to device: DeviceFacts) {
        reader.snapshot.input = device
        mic.setReconnectBuildInfo(EngineBuildInfo(device: device))
    }

    /// Makes the default output `device`; the system's next rebuild records it.
    func switchOutput(to device: DeviceFacts) {
        reader.snapshot.output = device
        system.setReconnectBuildInfo(EngineBuildInfo(device: device, tap: Self.tapID, tapFormat: Self.tap))
    }

    /// Waits until the supervisor has handled every event so far, or is
    /// blocked in a reconnect a test is holding.
    func settle() async {
        let deadline = ContinuousClock.now + .seconds(5)
        var quietChecks = 0
        while quietChecks < 3, ContinuousClock.now < deadline {
            await Task.yield()
            let quiet = supervisor.pendingEventCount == 0 || mic.isReconnectHanging || system.isReconnectHanging
            quietChecks = quiet ? quietChecks + 1 : 0
        }
        if quietChecks < 3 {
            Issue.record("RouteSupervisor did not settle within 5 s")
        }
    }

    private func feedSignals() {
        let now = clock.nowNanos()
        for track in Track.allCases {
            switch signal[track] ?? .sound {
            case .sound: engine(track).feed(hostNanos: now)
            case .zeros: engine(track).feed(hostNanos: now, zeros: true)
            case .noBuffers: break
            }
        }
    }
}
