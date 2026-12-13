---
status: draft
---

# Component: Capture engine changes

Scope: `CaptureEngine.swift`, `LiveSystemCaptureEngine.swift`, `LiveMicCaptureEngine.swift`, `MicCaptureSession.swift`, test fakes. The "how" of recovery (restart in place, VPIO waits, tap rebuild, format conversion, gap fill, teardown lock) is **unchanged** except where listed.

## 1. `CaptureEngine` protocol

```swift
protocol CaptureEngine: Sendable {                                 // now internal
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

- **Build info.** New `private let buildInfoBox = Mutex<EngineBuildInfo?>(nil)`; `var buildInfo` reads it.
  - Set in `start()` and `reconnect(_:)` after `tapHardware.create`, the usable-format check and `startIO` all succeed: `EngineBuildInfo(device: tapHardware.outputFacts(), tap: tapObjectID, aggregate: aggregateDeviceID, tapFormat: StreamShape(sampleRate: format.mSampleRate, channels: format.mChannelsPerFrame))`.
  - Cleared (`nil`) at the start of `teardownHardware()`/`teardown()` and on any failed attempt.
- **`TapHardware` seam** gains `var outputFacts: @Sendable () -> DeviceFacts`; live: `LiveRouteSnapshotReader().deviceFacts(defaultOutputID, scope: kAudioDevicePropertyScopeOutput)` (with `id: 0`, all nil, when there is no default output). `FakeTapHardware` returns a settable fixture.
- **Health.** `let healthProbe = TrackHealthProbe()`. `start()` calls `healthProbe.reset()`. `processEntry` calls, before gap fill and after the permission-checker block:
  ```swift
  entry.data.withMemoryRebound(to: Float.self, capacity: sampleCount) {
      healthProbe.record(hostNanos: AudioConvertHostTimeToNanos(entry.hostTime),
                         frameCount: frameCount, assumedRate: tapSampleRate,
                         samples: UnsafeBufferPointer(start: $0, count: sampleCount))
  }
  ```
  (writer thread; the IOProc is unchanged).
- **`reconnect(_ mode:)`**: today's `reconnect()` body; `mode` is ignored (a system reconnect always rebuilds the tap).
- Nothing else changes (#123 file semantics, #130 teardown lock, gap fill, converter).

## 3. `LiveMicCaptureEngine`

### 3.1 Build info and health
- `private let buildInfoBox = Mutex<EngineBuildInfo?>(nil)`.
- Set at the end of `installCaptureGraphAndStart` (covers initial start, config-change restart and rebuild): `EngineBuildInfo(device: reader.deviceFacts(inputID, scope: kAudioDevicePropertyScopeInput))` with the `inputID` already read there. `reader` is an injected `RouteSnapshotReader` (default `LiveRouteSnapshotReader()`).
- Cleared in `teardownEngine()`.
- `let healthProbe = TrackHealthProbe()`; `start()` calls `reset()`; passed into `MicCaptureSession(url:encoder:onFirstBuffer:healthProbe:)`.

### 3.2 `MicCaptureSession`
- `init` gains `healthProbe: TrackHealthProbe?` (nil in existing tests).
- `processEntry` (writer thread) calls `healthProbe?.record(hostNanos: entry.hostTimeNanos != 0 ? entry.hostTimeNanos : AudioConvertHostTimeToNanos(AudioGetCurrentHostTime()), frameCount: Int(entry.frameCount), assumedRate: entry.sampleRate, samples: UnsafeBufferPointer(start: entry.data, count: Int(entry.frameCount)))` first thing. The tap callback is unchanged.

### 3.3 `reconnect(_ mode:)`
- `.followRoute`: exactly today's `reconnect()` (stale-request keep, 3 s wait for voice processing, `rebuildUnlessRestarted`, cancellation by Stop).
- `.rebuild`: skips `keepsEngineForStaleRequest`; still waits up to `voiceProcessingSettleTimeout` for a configuration-change restart (protects against #124: never disable voice processing while it reconfigures); then `rebuildUnlessRestarted(since:waited:force: true)`, which rebuilds even if `MicReconnectPolicy` would keep the engine, unless the graph generation changed during the wait (voice processing already restarted it).
- **No engine built** (`engine == nil`, after a failed attempt): both modes skip all waits and build at once on `engineQueue` (`buildAndStartEngineOrThrow()`); there is no voice-processing unit to wait for.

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
To test 3.3–3.4 without VPIO, add `struct GraphHardware: Sendable` with `build: @Sendable (LiveMicCaptureEngine) throws -> Void` (live: enable VPIO, ducking, `installCaptureGraphAndStart`) and `teardown: @Sendable (LiveMicCaptureEngine) -> Void` (live: today's `teardownEngine` body), plus `timing: MicEngineTiming` (`voiceProcessingSettleTimeout`, `reconnectFirstBufferTimeout`, `restartFirstBufferTimeout`; defaults = today's constants). `init(encoder:reader:graphHardware:timing:)` with defaults. Production behaviour is identical.

## 4. Fakes

`FakeCaptureEngine` gains the new requirements:
- `reconnect(_ mode:)` records `[ReconnectMode]`; outcome script: `.succeed`, `.fail(n)`, `.hangUntilReleased` (awaits a continuation; resumes with `CancellationError` if the task is cancelled).
- `buildInfo` settable; `healthProbe` real; `feed(hostNanos:frames:rate:zeros:)` helper.
- `setOnNeedsReconnect` stores the callback; `triggerNeedsReconnect(_:)` calls it.
- Existing controls unchanged.

`FakeDeviceChangeProvider` is deleted.

## 5. Tests

New:
- `SystemHealthProbeTests`: `processEntry` with synthetic 441-frame buffers at 44.1 kHz → reading's segment audio ≈ host span; all-zero buffers → zero run; a buffer with assumed rate 48 kHz but 44.1 kHz cadence → `rateVerdict` mismatch.
- `SystemBuildInfoTests` (with `FakeTapHardware`): set after `start()`; set with the new tap format after a reconnect at 44.1 kHz; nil after a failed attempt and after `stop()`.
- `MicCaptureSessionTests` addition: probe updated from the writer path, including host time 0 fallback.
- `LiveMicEngineFailureTests` (with `GraphHardware` fake): failed rebuild keeps `capturingFlag`, session open (a later buffer is written and decodes), `buildInfo == nil`; next `reconnect(.followRoute)` builds at once without waiting; `.rebuild` rebuilds even when the route is current; a config-change restart during the `.rebuild` wait means no extra rebuild; recovery failure calls `onNeedsReconnect`; `stop()` closes the file once.

Existing (must pass unchanged or with mechanical edits only): `SystemReconnectTests`, `SystemFormatChangeTests`, `SystemGapFillTests`, `SystemTeardownTests`, `SystemFormatConverterTests`, `MicReconnectPolicyTests`, `LiveMicCaptureEngineTests`, `MicCaptureSessionTests`, `StartAlignmentTests`, `AudioFrameCountTests`, `EncoderSettingsTests`, `RMSMonitorTests`.
