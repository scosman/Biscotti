import CoreAudio
import Foundation
import os

private let logger = Logger(subsystem: "net.scosman.biscotti.audiocapture", category: "CoreAudioHelpers")

// MARK: - Property Listeners

extension CoreAudioHelpers {
    // Each listener struct stores the `AudioObjectPropertyListenerBlock` it
    // registered and passes that same block to the remove call: the HAL
    // matches listeners by block identity, and a Swift closure passed to
    // each call would be bridged into a different block every time, so the
    // remove would match nothing.

    // MARK: - System Property Listener

    /// A listener on a property of the system audio object. It keeps the
    /// property it was registered for, so removing it cannot name the wrong one.
    struct SystemPropertyListener: @unchecked Sendable {
        let propertySelector: AudioObjectPropertySelector
        let block: AudioObjectPropertyListenerBlock
        let queue: DispatchQueue
    }

    /// Registers a listener for a property of the system audio object
    /// (e.g. `kAudioHardwarePropertyProcessObjectList`). Returns nil on failure.
    static func addSystemPropertyListener(
        property: AudioObjectPropertySelector,
        queue: DispatchQueue,
        handler: @escaping @Sendable () -> Void
    ) -> SystemPropertyListener? {
        var address = AudioObjectPropertyAddress(
            mSelector: property,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            handler()
        }
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address, queue, block
        )
        guard status == noErr else { return nil }
        return SystemPropertyListener(propertySelector: property, block: block, queue: queue)
    }

    /// Removes a listener added with `addSystemPropertyListener`.
    static func removeSystemPropertyListener(_ listener: SystemPropertyListener) {
        var address = AudioObjectPropertyAddress(
            mSelector: listener.propertySelector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address, listener.queue, listener.block
        )
        if status != noErr {
            logger.error(
                "Removing system listener failed: selector=\(listener.propertySelector, privacy: .public) status=\(status, privacy: .public)"
            )
        }
    }

    // MARK: - Per-Process Property Listener

    struct ProcessPropertyListener: @unchecked Sendable {
        let objectID: AudioObjectID
        let propertySelector: AudioObjectPropertySelector
        let block: AudioObjectPropertyListenerBlock
        let queue: DispatchQueue
    }

    /// Registers a per-process property listener. Returns nil on failure.
    static func addProcessPropertyListener(
        processID: AudioObjectID,
        property: AudioObjectPropertySelector,
        queue: DispatchQueue,
        handler: @escaping @Sendable () -> Void
    ) -> ProcessPropertyListener? {
        var address = AudioObjectPropertyAddress(
            mSelector: property,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            handler()
        }
        let status = AudioObjectAddPropertyListenerBlock(processID, &address, queue, block)
        guard status == noErr else { return nil }
        return ProcessPropertyListener(
            objectID: processID, propertySelector: property, block: block, queue: queue
        )
    }

    /// Removes a previously-registered per-process property listener.
    /// A process that already exited is gone from the HAL; we expect its
    /// removal to fail with `kAudioHardwareBadObjectError` (not yet confirmed
    /// on hardware), so that status is only logged at `.info`.
    static func removeProcessPropertyListener(_ listener: ProcessPropertyListener) {
        var address = AudioObjectPropertyAddress(
            mSelector: listener.propertySelector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectRemovePropertyListenerBlock(
            listener.objectID, &address, listener.queue, listener.block
        )
        switch status {
        case noErr:
            break
        case kAudioHardwareBadObjectError:
            logger.info(
                "Removing process listener: obj=\(listener.objectID, privacy: .public) already gone"
            )
        default:
            logger.error(
                "Removing process listener failed: obj=\(listener.objectID, privacy: .public) selector=\(listener.propertySelector, privacy: .public) status=\(status, privacy: .public)"
            )
        }
    }
}

// MARK: - Device Property Listener

extension CoreAudioHelpers {
    /// A listener on a property of an audio device. It keeps the device and
    /// the full address it was registered for, so removing it cannot name
    /// the wrong one.
    struct DevicePropertyListener: @unchecked Sendable {
        let deviceID: AudioObjectID
        let address: AudioObjectPropertyAddress
        let block: AudioObjectPropertyListenerBlock
        let queue: DispatchQueue
    }

    /// Registers a listener for a property of `deviceID` (e.g.
    /// `kAudioDevicePropertyNominalSampleRate`). Returns nil on failure.
    static func addDevicePropertyListener(
        deviceID: AudioObjectID,
        address: AudioObjectPropertyAddress,
        queue: DispatchQueue,
        handler: @escaping @Sendable () -> Void
    ) -> DevicePropertyListener? {
        var registered = address
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            handler()
        }
        let status = AudioObjectAddPropertyListenerBlock(deviceID, &registered, queue, block)
        guard status == noErr else {
            logger.warning(
                "Adding device listener failed: device=\(deviceID, privacy: .public) selector=\(address.mSelector, privacy: .public) status=\(status, privacy: .public)"
            )
            return nil
        }
        return DevicePropertyListener(deviceID: deviceID, address: address, block: block, queue: queue)
    }

    /// Removes a listener added with `addDevicePropertyListener`. A device
    /// that has gone away (unplugged) is expected to fail with
    /// `kAudioHardwareBadObjectError`; that is logged at `.info`.
    static func removeDevicePropertyListener(_ listener: DevicePropertyListener) {
        var address = listener.address
        let status = AudioObjectRemovePropertyListenerBlock(
            listener.deviceID, &address, listener.queue, listener.block
        )
        switch status {
        case noErr:
            break
        case kAudioHardwareBadObjectError:
            logger.info("Removing device listener: device=\(listener.deviceID, privacy: .public) already gone")
        default:
            logger.error(
                "Removing device listener failed: device=\(listener.deviceID, privacy: .public) selector=\(listener.address.mSelector, privacy: .public) status=\(status, privacy: .public)"
            )
        }
    }
}
