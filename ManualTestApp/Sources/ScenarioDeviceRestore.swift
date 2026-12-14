import AppKit
import CoreAudio
import Synchronization

/// The device settings a running scenario changed, and how to put them back.
///
/// Put back when the scenario ends (also after Stop), and when the app quits
/// mid-scenario (`NSApplication.willTerminateNotification`). A crash or a
/// force quit skips it: the scenario labels say which settings they change.
final class ScenarioDeviceRestore: Sendable {
    struct Pending {
        /// The output device and the nominal rate it had before the run.
        var rate: (device: AudioObjectID, rate: Double)?
        /// The default output before the app switched it.
        var output: AudioObjectID?
        /// The input device and whether it was muted before the app muted it.
        var mute: (device: AudioObjectID, muted: Bool)?
    }

    static let shared = ScenarioDeviceRestore()

    private let pending = Mutex(Pending())

    @MainActor private static var hookInstalled = false

    /// Puts the settings back when the app quits. Idempotent.
    @MainActor static func installTerminationHook() {
        guard !hookInstalled else { return }
        hookInstalled = true
        _ = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: nil
        ) { _ in
            ScenarioDeviceRestore.shared.putBack()
        }
    }

    func update(_ change: (inout Pending) -> Void) {
        pending.withLock { change(&$0) }
    }

    var current: Pending {
        pending.withLock { $0 }
    }

    /// Sets every saved setting back, then forgets them, without waiting
    /// for the HAL to apply them (so it can run in `willTerminate`). Each is
    /// set even when it reads as already right, as a read can miss a change
    /// still in flight. That is not enough for the rate on its own: see
    /// `putBackConfirmingRate()`.
    func putBack() {
        let saved = pending.withLock { value -> Pending in
            defer { value = Pending() }
            return value
        }
        if let rate = saved.rate {
            try? ScenarioAudioDevices.setNominalRateNow(rate.rate, on: rate.device)
        }
        if let output = saved.output {
            try? ScenarioAudioDevices.setDefaultOutput(output)
        }
        if let mute = saved.mute {
            try? ScenarioAudioDevices.setMuted(mute.muted, mute.device)
        }
    }

    /// `putBack()`, then for about 3 s re-requests the saved rate whenever
    /// the device reads otherwise. The mic engine's own restore in `stop()`
    /// may still be pending, and a driver can drop a request for the rate it
    /// currently reports, so the pending one would land after ours. For the
    /// normal end of a run; quitting uses plain `putBack()`.
    func putBackConfirmingRate() async {
        let rate = current.rate
        putBack()
        guard let rate else { return }
        for _ in 0 ..< 15 {
            try? await Task.sleep(for: .milliseconds(200))
            if ScenarioAudioDevices.nominalRate(of: rate.device) != rate.rate {
                try? ScenarioAudioDevices.setNominalRateNow(rate.rate, on: rate.device)
            }
        }
    }
}
