# Test carry-over: AudioCapture tests from `main` to the supervisor

Baseline: every test in `Packages/AudioCapture/Tests` at `f93e255f` (the spec commit; its tests are `main`'s). 175 tests in 19 files. Each one below is mapped to where it runs now. None was deleted without a replacement covering the same case (functional spec §12.2).

Summary:

- **136 tests in 16 files: unchanged.** The files are byte-identical to `main`, except `MicCaptureSessionTests.swift`, which only gained a test.
- **39 tests in 3 files used the deleted device-change seam** (`AudioRecorderTests`, `StartAlignmentTests`, `RouteChangeTests`): 36 kept their name and scenario, 2 were renamed because main's behaviour they asserted ("exhausts retries") deliberately changed, and 1 (`deviceChangeEventEquality`) tested the deleted `DeviceChangeEvent` type and is replaced by a test of what replaced it.

## Unchanged files

These run as on `main`. `PermissionInferenceTests` and `ProbeSystemAudioTests` reach the recorder through `TestRecorderFactory`, whose seams changed (below); their own code did not.

| File | Tests | Notes |
|---|---|---|
| `ActivityLogFormattingTests.swift` | 3: `micSummaryListsMicUsers`, `propertyNames`, `idListSorts` |  |
| `AudioActivityMonitorTests.swift` | 9: `initialSnapshot`, `processListChange`, `runningStateChange`, `noEmissionWhenUnchanged`, `multipleConsumers`, `notificationsReRegister`, `retryBackoff`, `lastConsumerLeavingStopsRetries`, `releasingMonitorEndsStreams` |  |
| `AudioFrameCountTests.swift` | 28: `monoStandardBuffer`, `monoSmallBuffer`, `stereoStandardBuffer`, `stereoOddByteSize`, `stereoFrameCountIsHalfOfNaive`, `zeroByteSizeReturnsZero`, `zeroChannelCountTreatedAsMono`, `highChannelCount`, `nonAlignedByteSizeTruncates`, `positiveGap`, `zeroMicAnchor`, `negativeMicAnchor`, `zeroSystemHostTime`, `nonPositiveGap`, `gapExactlyZero`, `wallTimeBoundClampsGap`, `absoluteMaxClamps`, `zeroSampleRate`, `positiveGapAboveThreshold`, `gapBelowThreshold`, `gapAtThreshold`, `negativeGap`, `zeroGap`, `zeroExpected`, `zeroActual`, `zeroSampleRate`, `maxFillCaps`, `customThreshold` |  |
| `AudioProcessTests.swift` | 12: `knownMeetingApp`, `teamsRecognized`, `teamsSubProcessRecognized`, `chromeRecognized`, `unknownApp`, `nilBundleID`, `avconferencedRecognized`, `webKitGPURecognized`, `allKnownHaveDisplayNames`, `allDisplayNamesAreKnown`, `runningState`, `equatable` |  |
| `EncoderSettingsTests.swift` | 9: `voiceSampleRate`, `voiceChannels`, `voiceBitRate`, `voiceFormatID`, `voiceFileType`, `outputASBD`, `processingFormatMatchesSettings`, `customSettings`, `equatable` |  |
| `LiveMicCaptureEngineTests.swift` | 15: `extractChannel0Multichannel`, `extractChannel0Mono`, `extractChannel0EmptyBuffer`, `extractChannel0PreservesSampleRate`, `convertResamplesMono`, `convertZeroFrames`, `returnsWhenGraphRebuilt`, `timesOutWithoutRebuild`, `staleRequestKeepsEngine`, `freshEngineKeptAfterFirstBuffer`, `silentEngineNotKept`, `routeChangeDoesNotWait`, `stopsWhenCaptureStops`, `cancelledWaitDoesNotRebuild`, `mayRebuildOnlyWhileCapturing` | Covers `.followRoute`, which is main's `reconnect()` unchanged (#129, `7b48e143`). |
| `MicCaptureSessionTests.swift` | 15: `lateAttemptCallback`, `replacedTapCallback`, `currentTapPreservesSession`, `emptyBufferDoesNotConfirmStartup`, `gapFilledWithSilence`, `jitterGapNotFilled`, `gapFillAcrossReconnect`, `continuousResampledBuffersNoGapFill`, `realGapFilledThroughConverter`, `realGapAcrossReconnectThroughConverter`, `longGapFillPreservesAllBuffers`, `longGapFillConverterPathPreservesAllBuffers`, `gapTriggeringTapReturnsImmediately`, `largeBuffersAccepted`, `resampledToneIsClean` | Phase 2 added `healthProbeRecordsWriterBuffers`; the 15 old tests are untouched (`healthProbe` defaults to nil). |
| `MicReconnectPolicyTests.swift` | 7: `keepsEngineOnCurrentRoute`, `awaitsFirstBufferOfFreshEngine`, `rebuildsOnInputChange`, `rebuildsOnOutputChange`, `rebuildsStoppedEngine`, `rebuildsOnUnknownRoute`, `airPodsRemovalFlapLeavesOneGap` |  |
| `PermissionInferenceTests.swift` | 2: `returnsTrueWhenAllZero`, `returnsFalseWhenNonZero` | Builds its recorder with the new `TestRecorderFactory`; never starts recording, so no supervisor is involved. |
| `ProbeSystemAudioTests.swift` | 5: `probeReturnsTrueWhenObserved`, `probeReturnsFalseOnTimeout`, `probeReturnsFalseWhenEngineStartFails`, `observedSystemAudioReflectsChecker`, `probeAlwaysStopsEngine` | Same: the probe starts and stops only the system engine, never the supervisor. |
| `RMSMonitorTests.swift` | 9: `rmsOfSilence`, `rmsOfConstantSignal`, `rmsOfAlternatingSignal`, `rmsOfEmptyBuffer`, `consecutiveZeroTracking`, `resetsOnSignal`, `resetClearsState`, `notFailureBelowWindow`, `exactlyAtWindow` |  |
| `SystemFormatChangeTests.swift` | 4: `formatChangeKeepsTrackContinuous`, `repeatedFormatChanges`, `gapAcrossFormatChangeIsFilled`, `leadingSilenceAtClientRate` |  |
| `SystemFormatConverterTests.swift` | 4: `clientFormatMatchesPreviousCommonPath`, `clientFormatPassesThrough`, `multichannelKeepsChannelZero`, `resamplingKeepsEveryBuffer` |  |
| `SystemGapFillTests.swift` | 8: `continuousBuffersNoGapFill`, `realGapFilled`, `gapAcrossReconnect`, `gapFillWithRateMismatch`, `gapFillAtClientRateForOtherTapRate`, `jitterGapNotFilled`, `successfulGapFillNoError`, `resetClearsError` |  |
| `SystemReconnectTests.swift` | 5: `failedReconnectThenRecovery`, `unusableTapRateFailsReconnect`, `startRejectsUnusableRate`, `repeatedFailuresKeepRetrying`, `stopDuringSettleDelay` | Calls `reconnect()`, which the `CaptureEngine` extension maps to `reconnect(.followRoute)`. |
| `SystemTeardownTests.swift` | 1: `stopDuringReconnectWriterJoin` |  |

## `AudioRecorderTests.swift` (18)

Phase 2 removed every `ctx.deviceChangeProvider.finish()` call. `finish()` ended main's route-change listener; the supervisor (and its listeners) now ends in `recorder.stop()`. Tests that already stopped the recorder needed nothing else; `stateStreamEmitsUpdates` never stopped, so phase 3 added `await ctx.recorder.stop()` at its end.

| Old test | Now | Change |
|---|---|---|
| `startAndStopLifecycle` | same file, same name | `finish()` dropped |
| `stopWhenNotRecordingIsNoOp` | same | none |
| `singleUseStartAfterStopThrows` | same | `finish()` dropped |
| `startWhileRecordingIsNoOp` | same | `finish()` dropped |
| `failedStartIsRetryable` | same | `finish()` dropped |
| `requestPermissionsDoesNotConsume` | same | `finish()` dropped |
| `stateStreamEmitsUpdates` | same | `finish()` replaced by `recorder.stop()` |
| `idleStateBeforeStart` | same | none |
| `captureStateIdle` | same | also expects `state == .recording` and empty `warnings` (the new defaulted fields) |
| `capturePathsStoresURLs` | same | none |
| `deviceChangeEventEquality` | **replaced** by `CoreAudioEventSourceTests.registrations` | `DeviceChangeEvent` is deleted. It told an output change from an input change; that distinction now lives in the listener table, which the replacement checks selector by selector (default output → structural system poke, default input → structural mic poke, coreaudiod restart → both, rebuild, re-register) |
| `startThrowsOnMicDenied` | same | none |
| `startProceedsOnNotDeterminedGranted` | same | `finish()` dropped |
| `startThrowsOnNotDeterminedDenied` | same | none |
| `startThrowsOnMicRestricted` | same | none |
| `stopSurfacesSystemWriteError` | same | `finish()` dropped |
| `stopSurfacesMicWriteError` | same | `finish()` dropped |
| `startClearsPreviousWriteErrors` | same | `finish()` dropped |

Added next to them: `captureStateStatusFields` (phase 2).

## `StartAlignmentTests.swift` (11)

Start-up is unchanged (the supervisor is created after both engines run). Phase 2 removed the `finish()` calls; phase 3 added `await ctx.recorder.stop()` to the four tests that started a recording and never stopped it, so each ends its supervisor as `finish()` ended main's listener.

| Old test | Now | Change |
|---|---|---|
| `bothStreamsShareStartTimestamp` | same file, same name | `finish()` replaced by `recorder.stop()` |
| `micStartsFirst` | same | `finish()` replaced by `recorder.stop()` |
| `micFailureDoesNotStartSystem` | same | none |
| `systemFailureStopsMic` | same | none |
| `micAnchorForwardedToSystem` (both arguments) | same | `finish()` replaced by `recorder.stop()` |
| `stalledMicFailsStartup` | same | none |
| `stalledMicRecovers` | same | none |
| `cancelledMicStartup` | same | none |
| `transientSystemStartRetries` | same | `finish()` dropped |
| `permanentSystemStartFailureThrows` | same | none |
| `systemStartGatedOnMicFirstBuffer` | same | `finish()` replaced by `recorder.stop()` |

## `RouteChangeTests.swift` (10)

Ported in phase 2 from `FakeDeviceChangeProvider.send(_:)` plus real-time sleeps to listener pokes (`FakeEventSource`) and the supervisor's manual clock (`ctx.fire`, `ctx.advance`). Each scenario keeps its assertions; where main reconnected at once, the port first passes the 300 ms debounce.

| Old test | Now | Change |
|---|---|---|
| `outputChangeReconnectsSystemCapture` | same file, same name | output-changed poke; also expects mode `.followRoute` |
| `inputChangeReconnectsMicCapture` | same | input-changed poke; also expects mode `.followRoute` |
| `multipleRouteChanges` | same | pokes 1 s apart instead of 200 ms (each change gets its own debounce) |
| `routeChangeWhileNotRecording` | same | pokes before start reach nothing; also expects no listener registration |
| `transientReconnectFailureRetries` | same | retried 0.3 s after the failure; also expects `.recording` and no warnings afterwards |
| `permanentReconnectFailureExhaustsRetries` | **renamed** `permanentReconnectFailureKeepsRetrying` | Behaviour change by design (functional spec §4.5): main gave up after 3 attempts; the supervisor retries at 0.3, 0.3, then every 2 s. Expects 5 attempts in 5 s, the mic untouched (as before), and `.reconnecting` with `noSystemAudio` |
| `stopWaitsForReconnectInProgress` | same name; title now "stop() ends a reconnect in progress…" | the reconnect hangs until cancelled; `stop()` cancels it and the engines stop after it ended (no stop during the reconnect, as before) |
| — | new: `stopWaitsForUncancellableReconnect` | keeps main's original case: a reconnect that ignores cancellation (400 ms, as main's test) still finishes before the engines stop |
| `transientMicReconnectFailureRetries` | same | also expects the retry to be `.rebuild` |
| `permanentMicReconnectFailureExhaustsRetries` | **renamed** `permanentMicReconnectFailureKeepsRetrying` | as the system case: keeps retrying, the system untouched (as before), `noMicAudio` |
| `reconnectDistinguishedFromStart` | same | pokes and the clock instead of sleeps; same counts |

Main's retry limits (`systemReconnectMaxRetries`, `micReconnectMaxRetries`) are gone with the code; the "never give up" schedule is also covered by `RouteSupervisorRecoveryTests.retriesUntilSuccess` (10 failures, then success).

## Fakes

| On `main` | Now |
|---|---|
| `FakeDeviceChangeProvider` | Deleted with `DeviceChangeProvider`. Replaced by `FakeEventSource` (pokes, listener start/re-register/stop counts), `FakeSnapshotReader` (the route snapshot) and `ManualSupervisorClock` (debounce, tick, retries) |
| `TestRecorderFactory` | Builds the recorder with `SupervisorDependencies` over those three fakes; both fake engines start built for the fake snapshot. Adds `fire(_:)`, `advance(_:silent:)`, `settle()`, `currentState()`. `cleanup` no longer calls `finish()` |
| `FakeCaptureEngine` | Conforms to the internal `CaptureEngine`; records reconnect modes, holds build info and a real health probe, can hang a reconnect until cancelled, and stores `setOnNeedsReconnect` |
| `FakeTapHardware` | Adds `outputFacts` (the default output a tap is built for) and `duringCreate` |
| — | New: `FakeMicGraph` (the mic engine's `buildGraph` seam, no voice processing) and `SupervisedRecorderRig` (an `AudioRecorder` on both real engines under the supervisor, writing real AAC) |
| `FakeProcessActivitySource`, `FakeSystemPermissionChecker`, `RecordingSleeper`, `WaitUntil` | Unchanged |

## Functional spec §12.1: where each risk is tested

| Risk | Tests |
|---|---|
| Track alignment after reconnects | `SupervisedRecordingTests.reconnectsKeepTracksAligned` (real AAC through the 48 → 24 kHz path; output switch with a failed tap build, input switch with a failed mic rebuild, a watchdog rebuild; durations and a burst within 0.1 s); `tapFormatChangeKeepsSpeed`, `micFailureKeepsFile` (alignment after those); engine level: `SystemGapFillTests`, `MicCaptureSessionTests` gap-fill tests |
| Gap fill on silence | `SupervisedRecordingTests.exactZerosNeverFill` (30 s of exact zeros: no reconnect, file lengths match the timeline, only `silent_*`); `SystemGapFillTests.continuousBuffersNoGapFill`, `MicCaptureSessionTests.continuousResampledBuffersNoGapFill` |
| Flaps | `RouteSupervisorFlapTests` (`inputFlapReconnectsMicOnce`, `inputFlapWithQuickReconnects`, `inputAndOutputFlap`, `coveredPokeBackstop`); `MicReconnectPolicyTests.airPodsRemovalFlapLeavesOneGap` |
| A reconnect lost compared with today | `RouteSupervisorTests.inputChangeMode`, `outputChangeMode` (a default-device poke reconnects even when the snapshot shows no change); `RouteChangeTests` (every change reconnects the affected engine, once per change); `RouteSupervisorTests.deviceSwitchedWithoutPoke` |
| Stop hangs or rebuilds after stop | `RouteSupervisorRecoveryTests.stopDuringDebounce`, `stopDuringRetryWait`, `stopDuringAttempt`, `stopDuringGrace`; `RouteChangeTests.stopWaitsForReconnectInProgress`, `stopWaitsForUncancellableReconnect`; real engines: `SupervisedRecordingTests.stopDuringMicVoiceProcessingWait`, `stopDuringSystemSettle` |
| Give-up regressions | `RouteSupervisorRecoveryTests.retriesUntilSuccess`; `RouteChangeTests.permanentReconnectFailureKeepsRetrying`, `permanentMicReconnectFailureKeepsRetrying` |
| Mic failure ends the track | `LiveMicEngineFailureTests` (engine level); `SupervisedRecordingTests.micFailureKeepsFile` (end to end: one file, silence across the outage, audio after recovery) |
| False stall during silence or a reconnect | `RouteSupervisorTests.silenceIsNotAStall`, `ReconnectPolicyTests.silenceIsNotAStall`, `RouteSupervisorRecoveryTests.ordinarySwitchStatus`, `SupervisedRecordingTests.exactZerosNeverFill` |
| Same-device rate or format change (#88) | `ReconnectPolicyTests.rateChanged`, `tapFormatChanged`; `RouteSupervisorTests.outputRateChange`, `tapFormatChangeRebuildsSystem`; `SupervisedRecordingTests.tapFormatChangeKeepsSpeed` |
| coreaudiod restart | `RouteSupervisorTests.serviceRestart` (both rebuilt, listeners re-registered once); without the poke: `RouteSupervisorStallStatusTests.bothStallNoBlink` (the watchdog rebuilds both) |
| Sleep/wake | Covered by the snapshot and watchdog cases above (`deviceSwitchedWithoutPoke`, `stallRebuilds`); host time not advancing in sleep is manual only (`ac_sleep_wake`) |
| Our own rate change | `ReconnectPolicyTests.ownOutputRateChange`, `RouteSupervisorTests.outputRateChange` |
| Listener leaks | `AudioRecorderSupervisorTests.listenerLifecycle`, `RouteSupervisorTests.serviceRestart`, `RouteSupervisorRecoveryTests.listenerRegistration`, `stopBeforeStart`; `CoreAudioEventSourceTests` |
| Status correctness | `StatusPolicyTests` (every §7 row), `RouteSupervisorStallStatusTests`, `RouteSupervisorRecoveryTests.ordinarySwitchStatus`, `AudioRecorderSupervisorTests.statusReachesCaptureState`, `SupervisedRecordingTests.exactZerosNeverFill`, `micFailureKeepsFile` |
