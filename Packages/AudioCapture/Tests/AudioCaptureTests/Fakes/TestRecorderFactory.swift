import AVFoundation
import Foundation
import Testing
@testable import AudioCapture

/// Fake mic permission checker for tests.
final class FakeMicPermissionChecker: MicPermissionChecker, @unchecked Sendable {
    private var _status: AVAuthorizationStatus
    var requestAccessResult: Bool

    init(status: AVAuthorizationStatus = .authorized, requestAccessResult: Bool = true) {
        _status = status
        self.requestAccessResult = requestAccessResult
    }

    func authorizationStatus() -> AVAuthorizationStatus {
        _status
    }

    func requestAccess() async -> Bool {
        requestAccessResult
    }

    func setStatus(_ status: AVAuthorizationStatus) {
        _status = status
    }
}

/// Helpers for building an `AudioRecorder` with test fakes.
///
/// The recorder's supervisor runs on a `ManualSupervisorClock`, so nothing
/// happens on its own: a test fires pokes through `eventSource` and moves
/// time with `advance(_:)`. Both engines start built for the snapshot the
/// fake reader returns, so a check keeps them.
enum TestRecorderFactory {
    struct Components {
        let recorder: AudioRecorder
        let systemEngine: FakeCaptureEngine
        let micEngine: FakeCaptureEngine
        let eventSource: FakeEventSource
        let snapshotReader: FakeSnapshotReader
        let clock: ManualSupervisorClock
        let permissionChecker: FakeSystemPermissionChecker
        let micPermissionChecker: FakeMicPermissionChecker
        let paths: CapturePaths
        let tempDir: URL
    }

    /// Creates an `AudioRecorder` backed by fakes, with temp-dir paths.
    static func make(
        probableDenied: Bool = false,
        observedNonZero: Bool = false,
        micAuthStatus: AVAuthorizationStatus = .authorized,
        requestAccessResult: Bool = true
    ) throws -> Components {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AudioRecorderTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let paths = CapturePaths(
            micAAC: dir.appendingPathComponent("mic.aac"),
            systemAAC: dir.appendingPathComponent("system.aac")
        )

        let systemEngine = FakeCaptureEngine()
        let micEngine = FakeCaptureEngine()
        micEngine.setBuildInfo(SupervisorHarness.micBuild)
        micEngine.setReconnectBuildInfo(SupervisorHarness.micBuild)
        systemEngine.setBuildInfo(SupervisorHarness.systemBuild)
        systemEngine.setReconnectBuildInfo(SupervisorHarness.systemBuild)
        let eventSource = FakeEventSource()
        let snapshotReader = FakeSnapshotReader(snapshot: SupervisorHarness.snapshot)
        let clock = ManualSupervisorClock()
        let permissionChecker = FakeSystemPermissionChecker(
            probableDenied: probableDenied,
            observedNonZero: observedNonZero
        )
        let micPermChecker = FakeMicPermissionChecker(status: micAuthStatus, requestAccessResult: requestAccessResult)

        let recorder = AudioRecorder(
            systemEngine: systemEngine,
            micEngine: micEngine,
            permissionChecker: permissionChecker,
            micPermissionChecker: micPermChecker,
            supervisor: SupervisorDependencies(reader: snapshotReader, source: eventSource, clock: clock)
        )

        return Components(
            recorder: recorder,
            systemEngine: systemEngine,
            micEngine: micEngine,
            eventSource: eventSource,
            snapshotReader: snapshotReader,
            clock: clock,
            permissionChecker: permissionChecker,
            micPermissionChecker: micPermChecker,
            paths: paths,
            tempDir: dir
        )
    }

    /// Cleans up the temp directory created by `make()`.
    static func cleanup(_ components: Components) {
        try? FileManager.default.removeItem(at: components.tempDir)
    }
}

extension TestRecorderFactory.Components {
    /// Fires a poke the way a listener does and lets the supervisor take it.
    func fire(_ poke: Poke) async {
        eventSource.fire(poke)
        await settle()
    }

    /// Moves the supervisor's clock forward in `step`s. Before each step both
    /// engines record one buffer of sound unless listed in `silent`, so a
    /// reconnected engine recovers at the next check.
    func advance(_ duration: Duration, step: Duration = .milliseconds(100), silent: Set<Track> = []) async {
        var remaining = duration
        while remaining > .zero {
            let slice = min(step, remaining)
            let now = clock.nowNanos()
            if !silent.contains(.mic) { micEngine.feed(hostNanos: now) }
            if !silent.contains(.system) { systemEngine.feed(hostNanos: now) }
            await clock.advance(by: slice) { await settle() }
            remaining -= slice
        }
    }

    /// Waits until the recorder's supervisor has handled every event so far,
    /// or is blocked in a reconnect a test is holding.
    func settle() async {
        let deadline = ContinuousClock.now + .seconds(5)
        var quietChecks = 0
        while quietChecks < 3, ContinuousClock.now < deadline {
            await Task.yield()
            let pending = await recorder.pendingSupervisorEvents
            let quiet = pending == 0 || micEngine.isReconnectHanging || systemEngine.isReconnectHanging
            quietChecks = quiet ? quietChecks + 1 : 0
        }
        if quietChecks < 3 {
            Issue.record("The recorder's supervisor did not settle within 5 s")
        }
    }

    /// The recorder's current state, as its next stream subscriber sees it.
    func currentState() async -> CaptureState? {
        let stream = await recorder.stateStream()
        for await state in stream {
            return state
        }
        return nil
    }
}
