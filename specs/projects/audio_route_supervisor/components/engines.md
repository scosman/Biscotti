---
status: complete
---

# Component: Capture engine changes

Scope: `CaptureEngine.swift`, `LiveSystemCaptureEngine.swift`, `LiveMicCaptureEngine.swift`, `MicCaptureSession.swift`, test fakes. The "how" of recovery (restart in place, VPIO waits, tap rebuild, format conversion, gap fill, teardown lock) is **unchanged** except where listed.

## 1. `CaptureEngine` protocol

```swift
protocol CaptureEngine: SupervisedEngine {                         // now internal; refines the supervisor's seam (supervisor.md §7)
    func start(writingTo url: URL) async throws
    func stop() async
    func reconnect(_ mode: ReconnectMode) async throws          // was reconnect()
    func setOnFirstBuffer(_ callback: (@Sendable (Double) -> Void)?)
    func setMicAnchor(_ seconds: Double)
    var writeError: OSStatus? { get }
    var buildInfo: EngineBuildInfo? { get }                      // new
    var healthProbe: TrackHealthProbe { get }                    // new
    func setOnNeedsReconnect(_ callback: (@Sendable (String) -> Void)?)   // new
}

extension CaptureEngine {
    func reconnect() async throws { try await reconnect(.followRoute) }   // keeps existing engine tests compiling
    func setOnNeedsReconnect(_: (@Sendable (String) -> Void)?) {}
    // existing defaults for setOnFirstBuffer, setMicAnchor, writeError stay
}
```

Nothing outside `Packages/AudioCapture` uses `CaptureEngine` or `AudioRecorder`'s injecting init (checked: App, BiscottiKit, ManualTestApp and XPCServices only call `AudioRecorder.live()`). So `CaptureEngine` and that init become **`internal`** (tests reach them via `@testable import`), and the new requirements can use the internal types `ReconnectMode`, `EngineBuildInfo` and `TrackHealthProbe` directly. `AudioRecorder` itself and `live(encoder:)` stay public. `SystemPermissionChecker`, `MicPermissionChecker` and `ProcessActivitySource` keep their access levels.

## 2. `LiveSystemCaptureEngine`

- **Build info.** `private let buildInfoBox = Mutex<EngineBuildInfo?>(nil)`; `var buildInfo` reads it.
  - Set in `start()` and `reconnect(_:)` after create, the usable-format check and `startIO` all succeed: `EngineBuildInfo(device: output ?? DeviceFacts(id: 0, nominalRate: nil), tap: tapObjectID, tapFormat: TapShape(sampleRate: format.mSampleRate, channels: format.mChannelsPerFrame))`, where `output = tapHardware.outputFacts()` is read **before** `tapHardware.create`. A default-output change during the build then shows up as a mismatch at the next check (one extra reconnect) instead of being recorded as built for (a missed one).
  - Cleared in `teardownHardware()` / `teardown()` and on a failed attempt.
- **`TapHardware` seam** gains `var outputFacts: @Sendable () -> DeviceFacts?`; live = `LiveRouteSnapshotReader.defaultDeviceFacts(input: false)`; `FakeTapHardware` returns a settable fixture.
- **Health.** `let healthProbe = TrackHealthProbe()`; `start()` calls `reset()`. In `processEntry` (writer thread), next to the permission-checker block: `healthProbe.record(hostNanos: AudioConvertHostTimeToNanos(entry.hostTime), samples: <the entry's samples>)`. The IOProc is unchanged.
- **`reconnect(_ mode:)`** = today's `reconnect()` body; `mode` is ignored.
- Nothing else changes (#123 file semantics, #130 teardown lock, gap fill, converter).

## 3. `LiveMicCaptureEngine`

### 3.1 Build info and health
- `private let buildInfoBox = Mutex<EngineBuildInfo?>(nil)`.
- Set at the end of `installCaptureGraphAndStart` (covers initial start, config-change restart and rebuild), through `recordGraphStarted(input:route:)`: `EngineBuildInfo(device: DeviceFacts(id: inputID, nominalRate: rate))`. `inputID` is the default input that function reads before it installs the tap. The nominal rate is read again after `engine.start()`, falling back to the value read before it, so the next check compares the snapshot with the device as it runs while capturing rather than as it was before voice processing started.
- Cleared in `teardownEngine()`.
- `let healthProbe = TrackHealthProbe()`; `start()` calls `reset()`; passed into `MicCaptureSession(url:encoder:onFirstBuffer:healthProbe:)`.

### 3.2 `MicCaptureSession`
- `init` gains `healthProbe: TrackHealthProbe?` (nil in existing tests).
- `processEntry` (writer thread) first calls `healthProbe?.record(hostNanos: entry.hostTimeNanos != 0 ? entry.hostTimeNanos : AudioConvertHostTimeToNanos(AudioGetCurrentHostTime()), samples: UnsafeBufferPointer(start: entry.data, count: Int(entry.frameCount)))`. The tap callback is unchanged.

### 3.3 `reconnect(_ mode:)`
- `.followRoute`: exactly today's `reconnect()` (stale-request keep, 3 s wait for voice processing, `rebuildUnlessRestarted`, cancellation by Stop).
- `.rebuild`: skips `keepsEngineForStaleRequest`; still waits up to `voiceProcessingSettleTimeout` for a configuration-change restart (protects against #124: never disable voice processing while it reconfigures); then `rebuildUnlessRestarted(since:waited:force: true)`, which rebuilds even if `MicReconnectPolicy` would keep the engine, unless the graph generation changed during the wait (voice processing already restarted it).
- **No graph built** (`buildInfo == nil`, after a failed attempt released the hardware): both modes skip all waits and build at once on `engineQueue` (`buildAndStartEngineOrThrow()`); there is no voice-processing unit to wait for. The check is on `buildInfo`, not `engine`, so it also holds for a graph builder that never creates an `AVAudioEngine` (the test seam, §3.5).
- **Cancelled while queued:** a reconnect's build runs as a block on `engineQueue`, so it can wait behind another block (an earlier attempt's build). If Stop cancels the reconnect meanwhile, the block skips its hardware work when it runs (a cancellation handler sets a flag it checks first), even though `capturingFlag` is still set. A reconnect that is not cancelled still builds into the retained recording.
- **Hardware released during the wait:** the voice-processing wait in both modes also ends when the engine's own configuration-change recovery fails and releases the hardware meanwhile (`buildInfo` becomes nil). No restart can follow, so the reconnect then builds at once, as above, instead of waiting out the timeout.

### 3.4 Failure keeps the recording (behaviour change)
Today a failed rebuild and `failCapture` close the session and clear `capturingFlag`, ending the mic track. New `releaseHardwareKeepingSession(_ reason: String)` on `engineQueue`:

```
teardownEngine()          // removes tap, stops engine, VPIO off, buildInfo = nil
// keep: session (file open), capturingFlag, config observer, outputRateOverride
logger.error("Mic hardware released after failure; recording continues: \(reason)")
```

- `rebuildUnlessRestarted` catch: `releaseHardwareKeepingSession(...)`, then throw (the supervisor schedules a retry).
- `failCapture` is replaced by `releaseHardwareKeepingSession(...)` followed by `onNeedsReconnect?("mic recovery failed: …")` dispatched off `engineQueue`. Used by the config-change recovery path and `scheduleRestartCheck`'s rebuild failure.
- `onUnrecoverableError` is deleted (never set anywhere).
- `stop()` is unchanged: it still tears down, restores the output rate and closes the session; with no engine built, `teardownEngine()` is a no-op.
- `handleConfigurationChange` ignores notifications while `engine == nil` (existing `ObjectIdentifier(engine) == engineID` guard already does).

### 3.5 Test seam
To test 3.3–3.4 without VPIO, the engine gets one injectable closure, `buildGraph: @Sendable (LiveMicCaptureEngine) throws -> Void` (live: today's `ensureOutputRateMatchesInput`, VPIO enable, ducking and `installCaptureGraphAndStart`; the rate match sits inside the seam so tests never change the machine's output rate), and an injectable `voiceProcessingSettleTimeout` (default 3 s). `init(encoder:buildGraph:voiceProcessingSettleTimeout:)` with defaults; production behaviour is identical.

## 4. Fakes

`FakeCaptureEngine` gains the new requirements:
- `reconnect(_ mode:)` records `[ReconnectMode]`; outcome script: `.succeed`, `.fail(n)`, `.hangUntilReleased` (awaits a continuation; resumes with `CancellationError` if the task is cancelled).
- `buildInfo` settable; `healthProbe` real; `feed(hostNanos:zeros:)` helper.
- `setOnNeedsReconnect` stores the callback; `triggerNeedsReconnect(_:)` calls it.
- Existing controls unchanged.

`FakeDeviceChangeProvider` is deleted.

## 5. Tests

New:
- `SystemHealthProbeTests`: `processEntry` with synthetic buffers updates the last-buffer time; all-zero buffers start a zero run; a buffer with sound clears it.
- `SystemBuildInfoTests` (with `FakeTapHardware`): set after `start()`; updated with the new tap format after a reconnect at 44.1 kHz; nil after a failed attempt and after `stop()`.
- `MicCaptureSessionTests` addition: the probe is updated from the writer path, including the host-time-0 fallback.
- `LiveMicEngineFailureTests` (with a fake `buildGraph`): a failed rebuild keeps the capture flag and the session open (a later buffer is written and decodes) and clears `buildInfo`; the next `reconnect` builds at once without waiting; `.rebuild` rebuilds even when the route is current; a config-change restart during the `.rebuild` wait means no extra rebuild; recovery failure calls `onNeedsReconnect`; a reconnect cancelled while its build is queued behind another builds nothing, and a later one still builds; `stop()` closes the file once. Tests that change the graph during a reconnect's wait first wait for the engine's DEBUG wait-entry count, not a sleep.

Existing (must pass unchanged or with mechanical edits only): `SystemReconnectTests`, `SystemFormatChangeTests`, `SystemGapFillTests`, `SystemTeardownTests`, `SystemFormatConverterTests`, `MicReconnectPolicyTests`, `LiveMicCaptureEngineTests`, `MicCaptureSessionTests`, `StartAlignmentTests`, `AudioFrameCountTests`, `EncoderSettingsTests`, `RMSMonitorTests`.
