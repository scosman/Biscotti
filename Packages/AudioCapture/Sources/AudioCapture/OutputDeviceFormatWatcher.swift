import CoreAudio
import Foundation
import os

private let logger = Logger(subsystem: "net.scosman.biscotti.audiocapture", category: "DeviceChange")

/// The parts of the default output device's format that the system tap
/// depends on: the tap runs at the output's rate.
struct OutputDeviceFormat: Equatable, CustomStringConvertible {
    /// `kAudioDevicePropertyNominalSampleRate`.
    var nominalRate: Double
    /// Sample rate of the device's output stream format, or nil when the
    /// device does not report one. The nominal rate alone still works then.
    var streamRate: Double?

    /// Rates are compared with a tolerance: the HAL reports exact values,
    /// but a sub-hertz difference cannot matter to the tap. Stream rates are
    /// compared only when both are known.
    func differs(from other: OutputDeviceFormat) -> Bool {
        if abs(nominalRate - other.nominalRate) > 0.5 { return true }
        guard let streamRate, let otherStreamRate = other.streamRate else { return false }
        return abs(streamRate - otherStreamRate) > 0.5
    }

    var description: String {
        "nominal \(nominalRate) Hz, stream \(streamRate.map { "\($0) Hz" } ?? "unreadable")"
    }

    /// Reads the device's format, or nil if its nominal rate cannot be read
    /// (e.g. the device is mid-transition or gone).
    static func current(for deviceID: AudioObjectID) -> OutputDeviceFormat? {
        guard let nominal = CoreAudioHelpers.nominalSampleRate(for: deviceID) else { return nil }
        let stream = CoreAudioHelpers.streamFormat(for: deviceID, scope: kAudioDevicePropertyScopeOutput)
        return OutputDeviceFormat(nominalRate: nominal, streamRate: stream?.mSampleRate)
    }
}

/// Which device is watched and the format last seen on it. Pure state, so
/// the filtering is unit-tested without hardware.
struct OutputFormatBaseline: Equatable {
    struct Change: Equatable {
        let previous: OutputDeviceFormat
        let current: OutputDeviceFormat
    }

    private(set) var deviceID: AudioObjectID = kAudioObjectUnknown
    private(set) var format: OutputDeviceFormat?

    /// Starts watching `deviceID`, baselined at `format`. Returns false, and
    /// changes nothing, when that device is already the one watched: a
    /// default-device notification for the same device must not re-baseline
    /// past a format change it has not reported yet.
    mutating func follow(deviceID newID: AudioObjectID, format newFormat: OutputDeviceFormat?) -> Bool {
        guard newID != deviceID else { return false }
        deviceID = newID
        format = newFormat
        return true
    }

    /// Records the watched device's format after a property notification.
    /// Returns the change, or nil when the format is unreadable or the same
    /// as last seen (Core Audio repeats notifications, and the nominal-rate
    /// and stream-format listeners both fire for one change). An unreadable
    /// format keeps the old baseline; a first readable one only sets it.
    mutating func observe(_ newFormat: OutputDeviceFormat?) -> Change? {
        guard deviceID != kAudioObjectUnknown, let newFormat else { return nil }
        guard let old = format else {
            format = newFormat
            return nil
        }
        guard newFormat.differs(from: old) else {
            // A stream rate that became readable is adopted without a report,
            // so a later stream-only change is compared against it.
            if old.streamRate == nil, newFormat.streamRate != nil { format = newFormat }
            return nil
        }
        format = newFormat
        return Change(previous: old, current: newFormat)
    }

    /// Stops watching.
    mutating func clear() {
        deviceID = kAudioObjectUnknown
        format = nil
    }
}

/// Coalesces the notifications of one format switch into one check. The
/// nominal-rate and stream-format listeners both fire for one switch, and
/// Core Audio can repeat them; checking once, a short delay after the first,
/// sees the settled format. Pure state, so it is unit-tested.
struct NotificationCoalescer {
    /// Bumped by `reset()`, so a check scheduled before it is dropped.
    private(set) var generation = 0
    private(set) var checkPending = false

    /// A notification arrived. Returns the generation to schedule a check
    /// for, or nil when a check is already scheduled.
    mutating func notificationArrived() -> Int? {
        guard !checkPending else { return nil }
        checkPending = true
        return generation
    }

    /// A scheduled check is due. Returns false when `reset()` has dropped it.
    mutating func checkDue(generation due: Int) -> Bool {
        guard checkPending, due == generation else { return false }
        checkPending = false
        return true
    }

    /// Drops any scheduled check: the watched device changed, or watching stopped.
    mutating func reset() {
        generation &+= 1
        checkPending = false
    }
}

/// Follows the default output device and reports changes of its sample rate.
///
/// A same-device format change fires no default-device notification: AirPods
/// switching A2DP -> HFP because another app opened their mic, or another app
/// (or Audio MIDI Setup) changing the output's nominal rate. The system tap
/// was created for the old rate, so it needs the same reconnect as a device
/// switch (GitHub #88).
///
/// Listens for `kAudioDevicePropertyNominalSampleRate` and
/// `kAudioDevicePropertyStreamFormat` (output scope) on the current default
/// output device; `followDefaultOutputDevice()` moves the listeners when the
/// default changes. The format is baselined when the device is followed, so
/// rate changes made before `start()` (the mic engine matching the output
/// rate to the input at startup) are never reported. Notifications are
/// checked `debounceDelay` after the first one, so the two listeners'
/// notifications for one switch give one report.
///
/// **Threading:** all state is touched only on `queue`, the queue the Core
/// Audio listeners run on. The public methods hop onto it, so `stop()` is
/// ordered after any notification already queued and nothing is registered
/// after it.
final class OutputDeviceFormatWatcher: @unchecked Sendable {
    private static let watchedAddresses = [
        AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        ),
        AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamFormat,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
    ]

    /// How long after the first notification the format is read. Long
    /// enough for both listeners of one switch to fire, short next to the
    /// reconnect's own settle delay and the gap it leaves.
    static let debounceDelay: DispatchTimeInterval = .milliseconds(300)

    private let queue: DispatchQueue
    private let onChange: @Sendable () -> Void

    // -- queue-only state --
    private var started = false
    private var stopped = false
    private var baseline = OutputFormatBaseline()
    private var coalescer = NotificationCoalescer()
    private var listeners: [CoreAudioHelpers.DevicePropertyListener] = []

    /// - Parameters:
    ///   - queue: serial queue for the listeners and all watcher state.
    ///   - onChange: called on `queue` for each real format change.
    init(queue: DispatchQueue, onChange: @escaping @Sendable () -> Void) {
        self.queue = queue
        self.onChange = onChange
    }

    /// Starts watching the current default output device.
    func start() {
        queue.async { [self] in
            guard !stopped else { return }
            started = true
            followOnQueue()
        }
    }

    /// Moves the listeners to the current default output device. Call when
    /// the default output changes. No-op before `start()` and after `stop()`.
    func followDefaultOutputDevice() {
        queue.async { [self] in followOnQueue() }
    }

    /// Removes every listener, from whichever device they are on. Idempotent.
    func stop() {
        queue.async { [self] in
            stopped = true
            removeListeners()
            baseline.clear()
            coalescer.reset()
        }
    }

    // MARK: - On queue

    private func followOnQueue() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard started, !stopped else { return }
        let deviceID = CoreAudioHelpers.defaultOutputDeviceID() ?? kAudioObjectUnknown
        let format = deviceID == kAudioObjectUnknown ? nil : OutputDeviceFormat.current(for: deviceID)
        guard baseline.follow(deviceID: deviceID, format: format) else { return }
        coalescer.reset()
        removeListeners()
        guard deviceID != kAudioObjectUnknown else { return }
        listeners = Self.watchedAddresses.compactMap { address in
            CoreAudioHelpers.addDevicePropertyListener(
                deviceID: deviceID, address: address, queue: queue
            ) { [weak self] in
                self?.handlePropertyChange()
            }
        }
        logger.info("Watching output device \(deviceID, privacy: .public) format: \(format?.description ?? "unreadable", privacy: .public)")
    }

    private func handlePropertyChange() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard started, !stopped, let generation = coalescer.notificationArrived() else { return }
        queue.asyncAfter(deadline: .now() + Self.debounceDelay) { [weak self] in
            self?.checkFormat(generation: generation)
        }
    }

    private func checkFormat(generation: Int) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard started, !stopped, coalescer.checkDue(generation: generation) else { return }
        let deviceID = baseline.deviceID
        guard let change = baseline.observe(OutputDeviceFormat.current(for: deviceID)) else { return }
        logger.notice(
            "Output device format changed: device \(deviceID, privacy: .public) \(change.previous.description, privacy: .public) -> \(change.current.description, privacy: .public)"
        )
        onChange()
    }

    private func removeListeners() {
        for listener in listeners {
            CoreAudioHelpers.removeDevicePropertyListener(listener)
        }
        listeners = []
    }
}
