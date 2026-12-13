import AudioCapture
import Foundation
import Recording

/// A configurable fake `RecorderControlling` for tests.
///
/// Uses a reference-type backing store so mutations are visible through
/// protocol existentials. The backing store is `@unchecked Sendable` --
/// all access is confined to `@MainActor` test functions in practice.
public struct FakeRecorder: RecorderControlling, @unchecked Sendable {
    public final class Backing: @unchecked Sendable {
        public var startCalled = false
        public var stopCalled = false
        /// Number of `stop()` calls, to catch a double engine stop.
        public var stopCallCount = 0
        public var requestPermissionsCalled = false
        public var startError: (any Error)?
        public var probableDenied: Bool
        public var stateValues: [CaptureState]
        /// Canned result for `observedSystemAudio()`.
        public var observedSystemAudio: Bool
        /// Canned result for `probeSystemAudioWithTone(timeout:)`.
        public var probeResult: Bool
        public var probeSystemAudioWithToneCalled = false
        /// State streams handed out and not yet finished by a `stop()`.
        /// Locked: `stateStream()` runs in the controller's pump task while
        /// `stop()` runs off the main actor.
        private var openStreams: [AsyncStream<CaptureState>.Continuation] = []
        private let lock = NSLock()

        public init(
            startError: (any Error)? = nil,
            probableDenied: Bool = false,
            stateValues: [CaptureState] = [],
            observedSystemAudio: Bool = false,
            probeResult: Bool = false
        ) {
            self.startError = startError
            self.probableDenied = probableDenied
            self.stateValues = stateValues
            self.observedSystemAudio = observedSystemAudio
            self.probeResult = probeResult
        }

        func addOpenStream(_ continuation: AsyncStream<CaptureState>.Continuation) {
            lock.withLock { openStreams.append(continuation) }
        }

        func takeOpenStreams() -> [AsyncStream<CaptureState>.Continuation] {
            lock.withLock {
                defer { openStreams = [] }
                return openStreams
            }
        }
    }

    public let backing: Backing

    public init(
        startError: (any Error)? = nil,
        probableDenied: Bool = false,
        stateValues: [CaptureState] = []
    ) {
        backing = Backing(
            startError: startError,
            probableDenied: probableDenied,
            stateValues: stateValues
        )
    }

    public func requestPermissions(systemProbePath _: URL) async -> Bool {
        backing.requestPermissionsCalled = true
        return true
    }

    public func start(paths _: CapturePaths) async throws {
        backing.startCalled = true
        if let error = backing.startError {
            throw error
        }
    }

    /// Like `AudioRecorder.stop()`, emits a final not-recording snapshot
    /// (elapsed 0) to every open state stream, then finishes them.
    public func stop() async {
        backing.stopCalled = true
        backing.stopCallCount += 1
        for continuation in backing.takeOpenStreams() {
            continuation.yield(.idle)
            continuation.finish()
        }
    }

    /// Yields `stateValues`, then stays open until the next `stop()`, as the
    /// real recorder's stream does. Streams are finished per stop, so a fake
    /// reused across sessions serves each session's stream.
    public func stateStream() -> AsyncStream<CaptureState> {
        let values = backing.stateValues
        return AsyncStream { continuation in
            for value in values {
                continuation.yield(value)
            }
            backing.addOpenStream(continuation)
        }
    }

    public func probableSystemAudioDenied() async -> Bool {
        backing.probableDenied
    }

    public func observedSystemAudio() async -> Bool {
        backing.observedSystemAudio
    }

    public func probeSystemAudioWithTone(timeout _: Duration) async -> Bool {
        backing.probeSystemAudioWithToneCalled = true
        return backing.probeResult
    }
}
