import CoreAudio
import Foundation

/// The Core Audio device controls the route-supervisor scenarios use: the
/// default output's nominal rate, switching the default output, and muting
/// the default input.
enum ScenarioAudioDevices {
    struct CoreAudioError: LocalizedError {
        let what: String
        let status: OSStatus

        var errorDescription: String? {
            "\(what) failed (OSStatus \(status))"
        }
    }

    // MARK: - Default devices

    static func defaultOutput() -> AudioObjectID? {
        value(AudioObjectID(kAudioObjectSystemObject), propertyAddress(kAudioHardwarePropertyDefaultOutputDevice), as: AudioObjectID.self)
    }

    static func defaultInput() -> AudioObjectID? {
        value(AudioObjectID(kAudioObjectSystemObject), propertyAddress(kAudioHardwarePropertyDefaultInputDevice), as: AudioObjectID.self)
    }

    static func setDefaultOutput(_ device: AudioObjectID) throws {
        try set(
            device,
            on: AudioObjectID(kAudioObjectSystemObject),
            propertyAddress(kAudioHardwarePropertyDefaultOutputDevice),
            what: "Setting the default output"
        )
    }

    /// Another device that can be the default output, other than `current`:
    /// built-in, USB or Bluetooth first. AirPlay, display (HDMI and
    /// DisplayPort), aggregate and virtual devices are never picked.
    static func otherOutput(than current: AudioObjectID) -> AudioObjectID? {
        let all = array(AudioObjectID(kAudioObjectSystemObject), propertyAddress(kAudioHardwarePropertyDevices), of: AudioObjectID.self)
        let candidates = all.filter { device in
            guard device != current, !excludedTransports.contains(transport(of: device)) else { return false }
            let canBeDefault = value(
                device,
                propertyAddress(kAudioDevicePropertyDeviceCanBeDefaultDevice, scope: kAudioObjectPropertyScopeOutput),
                as: UInt32.self
            ) ?? 0
            let streams = array(device, propertyAddress(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput), of: AudioObjectID.self)
            return canBeDefault != 0 && !streams.isEmpty
        }
        return candidates.first { preferredTransports.contains(transport(of: $0)) } ?? candidates.first
    }

    private static let preferredTransports: Set<UInt32> = [
        UInt32(kAudioDeviceTransportTypeBuiltIn),
        UInt32(kAudioDeviceTransportTypeUSB),
        UInt32(kAudioDeviceTransportTypeBluetooth),
        UInt32(kAudioDeviceTransportTypeBluetoothLE)
    ]

    private static let excludedTransports: Set<UInt32> = [
        UInt32(kAudioDeviceTransportTypeAirPlay),
        UInt32(kAudioDeviceTransportTypeHDMI),
        UInt32(kAudioDeviceTransportTypeDisplayPort),
        UInt32(kAudioDeviceTransportTypeAggregate),
        UInt32(kAudioDeviceTransportTypeVirtual)
    ]

    private static func transport(of device: AudioObjectID) -> UInt32 {
        value(device, propertyAddress(kAudioDevicePropertyTransportType), as: UInt32.self) ?? 0
    }

    static func name(of device: AudioObjectID) -> String {
        var address = propertyAddress(kAudioObjectPropertyName)
        var size = UInt32(MemoryLayout<UnsafeRawPointer>.size)
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<UnsafeRawPointer>.alignment)
        defer { buffer.deallocate() }
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, buffer) == noErr else {
            return "device \(device)"
        }
        // String properties come back as a +1 CFStringRef.
        guard let raw = buffer.load(as: UnsafeRawPointer?.self) else { return "device \(device)" }
        let name = Unmanaged<CFString>.fromOpaque(raw).takeRetainedValue()
        return name as String
    }

    // MARK: - Nominal rate

    static func nominalRate(of device: AudioObjectID) -> Double? {
        value(device, propertyAddress(kAudioDevicePropertyNominalSampleRate), as: Float64.self)
    }

    /// Whether `device` lists `rate` among its available nominal rates.
    static func supports(_ rate: Double, on device: AudioObjectID) -> Bool {
        let ranges = array(device, propertyAddress(kAudioDevicePropertyAvailableNominalSampleRates), of: AudioValueRange.self)
        return ranges.contains { $0.mMinimum <= rate && rate <= $0.mMaximum }
    }

    /// Sets the rate and waits (up to 3 s) for the HAL to apply it.
    static func setNominalRate(_ rate: Double, on device: AudioObjectID) async throws {
        try setNominalRateNow(rate, on: device)
        var waits = 0
        while nominalRate(of: device) != rate, waits < 30 {
            try await Task.sleep(for: .milliseconds(100))
            waits += 1
        }
    }

    /// Asks for the rate without waiting for the HAL to apply it.
    static func setNominalRateNow(_ rate: Double, on device: AudioObjectID) throws {
        try set(Float64(rate), on: device, propertyAddress(kAudioDevicePropertyNominalSampleRate), what: "Setting the output rate")
    }

    // MARK: - Input mute

    private static var inputMute: AudioObjectPropertyAddress {
        propertyAddress(kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeInput)
    }

    /// Whether the app can mute `device`'s input itself.
    static func canMute(_ device: AudioObjectID) -> Bool {
        var address = inputMute
        guard AudioObjectHasProperty(device, &address) else { return false }
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(device, &address, &settable) == noErr && settable.boolValue
    }

    /// Whether `device`'s input is muted; nil when it has no mute control.
    static func isMuted(_ device: AudioObjectID) -> Bool? {
        value(device, inputMute, as: UInt32.self).map { $0 != 0 }
    }

    static func setMuted(_ muted: Bool, _ device: AudioObjectID) throws {
        try set(UInt32(muted ? 1 : 0), on: device, inputMute, what: muted ? "Muting the input" : "Unmuting the input")
    }

    // MARK: - Property access

    private static func propertyAddress(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func value<T>(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, as _: T.Type) -> T? {
        var address = address
        var size = UInt32(MemoryLayout<T>.size)
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<T>.alignment)
        defer { buffer.deallocate() }
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, buffer) == noErr else { return nil }
        return buffer.load(as: T.self)
    }

    private static func array<T>(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, of _: T.Type) -> [T] {
        var address = address
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<T>.stride
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<T>.alignment)
        defer { buffer.deallocate() }
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, buffer) == noErr else { return [] }
        let typed = buffer.bindMemory(to: T.self, capacity: count)
        return Array(UnsafeBufferPointer(start: typed, count: Int(size) / MemoryLayout<T>.stride))
    }

    private static func set(_ value: some Any, on object: AudioObjectID, _ address: AudioObjectPropertyAddress, what: String) throws {
        var address = address
        let status = withUnsafeBytes(of: value) { bytes -> OSStatus in
            guard let base = bytes.baseAddress else { return OSStatus(kAudioHardwareBadPropertySizeError) }
            return AudioObjectSetPropertyData(object, &address, 0, nil, UInt32(bytes.count), base)
        }
        guard status == noErr else { throw CoreAudioError(what: what, status: status) }
    }
}
