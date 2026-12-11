import CoreAudio
import Foundation
import os

private let logger = Logger(subsystem: "net.scosman.biscotti.audiocapture", category: "DeviceChange")

/// Live device-change provider using Core Audio property listeners.
///
/// Listens for `kAudioHardwarePropertyDefaultOutputDevice` and
/// `kAudioHardwarePropertyDefaultInputDevice` changes on the system
/// audio object, emitting `DeviceChangeEvent` values.
///
/// It also watches the sample rate of the current default output device
/// (`OutputDeviceFormatWatcher`). A same-device format change (AirPods
/// A2DP -> HFP, or a new nominal rate) fires no default-device event but
/// breaks the system tap (GitHub #88), so it is reported as `.outputChanged`
/// and the recorder runs the same system reconnect as for a device switch.
///
/// Every listener, including the per-device ones on whichever device they
/// are on by then, is removed when the stream terminates.
final class LiveDeviceChangeProvider: DeviceChangeProvider, @unchecked Sendable {
    func deviceChanges() -> AsyncStream<DeviceChangeEvent> {
        AsyncStream { continuation in
            let listenerQueue = DispatchQueue(
                label: "net.scosman.biscotti.device-change",
                qos: .userInitiated
            )

            let formatWatcher = OutputDeviceFormatWatcher(queue: listenerQueue) {
                continuation.yield(.outputChanged)
            }
            let outputListener = CoreAudioHelpers.addSystemPropertyListener(
                property: kAudioHardwarePropertyDefaultOutputDevice,
                queue: listenerQueue,
                handler: {
                    logger.info("Default output device changed")
                    formatWatcher.followDefaultOutputDevice()
                    continuation.yield(.outputChanged)
                }
            )
            let inputListener = CoreAudioHelpers.addSystemPropertyListener(
                property: kAudioHardwarePropertyDefaultInputDevice,
                queue: listenerQueue,
                handler: {
                    logger.info("Default input device changed")
                    continuation.yield(.inputChanged)
                }
            )
            let listeners = [outputListener, inputListener].compactMap(\.self)
            if outputListener == nil {
                logger.error("Failed to register default output device listener — output device changes will be missed")
            }
            if inputListener == nil {
                logger.error("Failed to register default input device listener — input device changes will be missed")
            }
            formatWatcher.start()

            continuation.onTermination = { @Sendable _ in
                for listener in listeners {
                    CoreAudioHelpers.removeSystemPropertyListener(listener)
                }
                formatWatcher.stop()
            }
        }
    }
}
