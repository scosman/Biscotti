import AVFoundation
import Foundation

/// Seam for a single audio capture stream (mic or system).
///
/// Real implementations use Core Audio / AVAudioEngine and are thin
/// wrappers tested only by the Manual Test App. Tests inject fakes
/// to exercise the `AudioRecorder` orchestration logic. Internal: only
/// `AudioRecorder.live()` and this package's tests create engines.
protocol CaptureEngine: SupervisedEngine {
    /// Begins writing PCM audio to the file at `url`.
    /// Creates (or erases) the file. This is the only method that may erase data.
    func start(writingTo url: URL) async throws

    /// Stops capture and finalizes the file. Idempotent.
    func stop() async

    /// Reconnects hardware (tap, aggregate device, engine) without reopening
    /// the audio file, so already-captured audio is preserved.
    ///
    /// Called by the route supervisor while recording. The file writer
    /// continues appending to the same file. Only the hardware pipeline is
    /// torn down and rebuilt. `.followRoute` may keep a current engine;
    /// `.rebuild` never does.
    func reconnect(_ mode: ReconnectMode) async throws

    /// Registers a callback fired exactly once when the engine writes its
    /// first audio buffer. The argument is the host-clock anchor (seconds,
    /// derived from `AudioConvertHostTimeToNanos`). Used by the mic engine
    /// to signal the recording's t=0 so the system track can be aligned.
    ///
    /// Called by `AudioRecorder` before `start()`. Mic engines must provide this
    /// signal for startup to succeed. System engines can use the no-op default.
    /// Pass `nil` to clear the registration for future starts. Callbacks already
    /// installed for an attempt remain bound to that attempt, never to a retry.
    func setOnFirstBuffer(_ callback: (@Sendable (Double) -> Void)?)

    /// Sets the mic's first-buffer host-clock anchor (seconds) so the
    /// system engine can prepend leading silence to align the two tracks.
    /// No-op for engines that don't need alignment (mic, fakes).
    func setMicAnchor(_ seconds: Double)

    /// Non-nil if `ExtAudioFileWrite` failed during recording. Read after
    /// `stop()` to surface write errors. Nil for engines without a write
    /// path (mic engine, fakes).
    var writeError: OSStatus? { get }

    /// Registers a callback the engine calls (off its own queues) when its
    /// own recovery failed and it released its hardware, so the supervisor
    /// retries. The argument is a reason for the logs. Pass `nil` to clear.
    func setOnNeedsReconnect(_ callback: (@Sendable (String) -> Void)?)
}

extension CaptureEngine {
    /// A route-following reconnect.
    func reconnect() async throws {
        try await reconnect(.followRoute)
    }

    func setOnFirstBuffer(_: (@Sendable (Double) -> Void)?) {}

    func setMicAnchor(_: Double) {}

    var writeError: OSStatus? {
        nil
    }

    func setOnNeedsReconnect(_: (@Sendable (String) -> Void)?) {}
}

/// Seam for detecting probable system audio permission denial.
///
/// Real: monitors the first ~2 s of system audio buffers for all-zeros.
/// Tests: return a canned Bool.
public protocol SystemPermissionChecker: Sendable {
    func probableDenied() async -> Bool

    /// `true` as soon as any non-zero sample has been observed.
    ///
    /// Unlike `probableDenied()` (which waits for a full 2 s window),
    /// this is an instantaneous check used by the tone-probe to detect
    /// permission approval as early as possible.
    var observedNonZero: Bool { get }

    /// Resets accumulated state so a subsequent probe starts with a clean
    /// slate. Called before each tone-probe to avoid false positives from
    /// prior session data.
    func reset()
}

/// Seam for mic permission preflight.
///
/// Real: wraps `AVCaptureDevice.authorizationStatus(for: .audio)`.
/// Tests: inject a canned `AVAuthorizationStatus`.
public protocol MicPermissionChecker: Sendable {
    func authorizationStatus() -> AVAuthorizationStatus

    /// Requests mic access from the user. Returns `true` if granted.
    ///
    /// Called when `authorizationStatus()` returns `.notDetermined`.
    func requestAccess() async -> Bool
}

/// Seam for audio process activity observation.
///
/// Real: Core Audio property listeners (`kAudioHardwarePropertyProcessObjectList`
/// + per-process `kAudioProcessPropertyIsRunning`, and
/// `kAudioHardwarePropertyServiceRestarted`).
/// Tests: inject synthetic process lists and push change notifications.
public protocol ProcessActivitySource: Sendable {
    /// Returns the current snapshot of audio processes.
    func currentProcesses() -> [AudioProcess]

    /// Registers for change notifications and returns a stream that fires
    /// whenever the process list changes or any tracked process's running
    /// state toggles. The consumer should call `currentProcesses()` to get
    /// the updated snapshot.
    ///
    /// Each call is a new registration. The stream ends when its
    /// notifications are lost (registering failed, or coreaudiod restarted);
    /// call this again to register anew. Terminating the stream removes its
    /// registration.
    func processChanges() -> AsyncStream<Void>
}
