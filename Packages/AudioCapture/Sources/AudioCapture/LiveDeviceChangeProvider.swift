import CoreAudio
import Foundation
import os

private let logger = Logger(subsystem: "net.scosman.biscotti.audiocapture", category: "DeviceChange")

/// Live device-change provider using Core Audio property listeners.
///
/// Listens for `kAudioHardwarePropertyDefaultOutputDevice` and
/// `kAudioHardwarePropertyDefaultInputDevice` changes on the system
/// audio object, emitting `DeviceChangeEvent` values.
final class LiveDeviceChangeProvider: DeviceChangeProvider, @unchecked Sendable {
    func deviceChanges() -> AsyncStream<DeviceChangeEvent> {
        AsyncStream { continuation in
            let listenerQueue = DispatchQueue(
                label: "net.scosman.biscotti.device-change",
                qos: .userInitiated
            )

            let outputListener = CoreAudioHelpers.addSystemPropertyListener(
                property: kAudioHardwarePropertyDefaultOutputDevice,
                queue: listenerQueue,
                handler: {
                    logger.info("Default output device changed")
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

            continuation.onTermination = { @Sendable _ in
                for listener in listeners {
                    CoreAudioHelpers.removeSystemPropertyListener(listener)
                }
            }
        }
    }
}
