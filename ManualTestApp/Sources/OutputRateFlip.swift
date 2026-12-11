import CoreAudio
import Foundation

/// Switches the default output device's nominal sample rate and back, so a
/// running recording sees a same-device output format change (GitHub #88):
/// the default device stays the same, only its rate changes.
enum OutputRateFlip {
    /// How long each rate is held: long enough to hear and measure the
    /// system track at each rate.
    static let holdDuration: Duration = .seconds(8)

    struct Failure: LocalizedError {
        let errorDescription: String?

        init(_ message: String) {
            errorDescription = message
        }
    }

    /// Switches the default output to another supported rate, holds it,
    /// restores the original rate and holds again. Restores the original
    /// rate if the task is cancelled mid-way.
    static func run(status: @escaping @Sendable (String) -> Void) async throws {
        let device = try defaultOutputDevice()
        let original = try nominalRate(of: device)
        guard let alternate = alternateRate(to: original, available: availableRates(of: device)) else {
            throw Failure(
                "Output device \(device) reports no usable rate other than \(Int(original)) Hz. "
                    + "Pick another output, or use Audio MIDI Setup."
            )
        }

        try setRate(alternate, on: device)
        status("Output device \(device): \(Int(original)) Hz → \(Int(alternate)) Hz. Holding \(holdDuration)…")
        do {
            try await Task.sleep(for: holdDuration)
        } catch {
            try? setRate(original, on: device)
            throw error
        }

        try setRate(original, on: device)
        status("Output device \(device): back to \(Int(original)) Hz. Holding \(holdDuration)…")
        try await Task.sleep(for: holdDuration)

        let restored = (try? nominalRate(of: device)).map { "\(Int($0)) Hz" } ?? "unreadable"
        status("Done: \(Int(original)) → \(Int(alternate)) → \(Int(original)) Hz (now \(restored)). Run Stop Recording.")
    }

    /// A rate the device supports other than `current`: 44.1 kHz from any
    /// other rate, otherwise 48 kHz, then any other common rate it supports.
    static func alternateRate(to current: Double, available: [AudioValueRange]) -> Double? {
        let preferred: [Double] = abs(current - 44100) < 1 ? [48000] : [44100, 48000]
        let candidates = preferred + [96000, 88200, 32000, 24000, 22050, 16000]
        return candidates.first { rate in
            abs(rate - current) >= 1
                && available.contains { $0.mMinimum - 0.5 <= rate && rate <= $0.mMaximum + 0.5 }
        }
    }

    // MARK: - Core Audio

    private static func defaultOutputDevice() throws -> AudioObjectID {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device
        )
        guard status == noErr, device != kAudioObjectUnknown else {
            throw Failure("Could not read the default output device (status \(status)).")
        }
        return device
    }

    private static func nominalRate(of device: AudioObjectID) throws -> Double {
        var address = rateAddress(kAudioDevicePropertyNominalSampleRate)
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &rate)
        guard status == noErr, rate > 0 else {
            throw Failure("Could not read the sample rate of output device \(device) (status \(status)).")
        }
        return rate
    }

    private static func availableRates(of device: AudioObjectID) -> [AudioValueRange] {
        var address = rateAddress(kAudioDevicePropertyAvailableNominalSampleRates)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr else { return [] }
        let count = Int(size) / MemoryLayout<AudioValueRange>.size
        guard count > 0 else { return [] }
        var ranges = [AudioValueRange](repeating: AudioValueRange(), count: count)
        let status = ranges.withUnsafeMutableBytes { buffer -> OSStatus in
            guard let base = buffer.baseAddress else { return kAudioHardwareUnspecifiedError }
            return AudioObjectGetPropertyData(device, &address, 0, nil, &size, base)
        }
        return status == noErr ? ranges : []
    }

    private static func setRate(_ rate: Double, on device: AudioObjectID) throws {
        var address = rateAddress(kAudioDevicePropertyNominalSampleRate)
        var value: Float64 = rate
        let status = AudioObjectSetPropertyData(
            device, &address, 0, nil, UInt32(MemoryLayout<Float64>.size), &value
        )
        guard status == noErr else {
            throw Failure(
                "Output device \(device) refused \(Int(rate)) Hz (status \(status)). "
                    + "Pick another output, or use Audio MIDI Setup."
            )
        }
    }

    private static func rateAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }
}
