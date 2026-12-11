import CoreAudio
import Testing
@testable import AudioCapture

/// The filtering behind `OutputDeviceFormatWatcher`: which output-device
/// notifications count as a format change that must reconnect the system tap.
@Suite("OutputFormatBaselineTests")
struct OutputFormatBaselineTests {
    private typealias Change = OutputFormatBaseline.Change

    private static let speakers: AudioObjectID = 91
    private static let airPods: AudioObjectID = 142

    private func format(_ nominal: Double, stream: Double? = nil) -> OutputDeviceFormat {
        OutputDeviceFormat(nominalRate: nominal, streamRate: stream ?? nominal)
    }

    private func watchingSpeakers(at rate: Double = 48000) -> OutputFormatBaseline {
        var baseline = OutputFormatBaseline()
        _ = baseline.follow(deviceID: Self.speakers, format: format(rate))
        return baseline
    }

    @Test("A nominal-rate change on the watched device is reported once")
    func nominalRateChangeIsReported() {
        var baseline = watchingSpeakers()
        let change = baseline.observe(format(44100))
        #expect(change == Change(previous: format(48000), current: format(44100)))
        let repeated = baseline.observe(format(44100))
        #expect(repeated == nil, "the stream-format listener fires for the same change")
    }

    @Test("A stream-rate change alone is reported")
    func streamRateChangeIsReported() {
        var baseline = watchingSpeakers()
        let change = baseline.observe(format(48000, stream: 24000))
        #expect(change == Change(previous: format(48000), current: format(48000, stream: 24000)))
    }

    @Test("A device without a readable stream rate is still watched by its nominal rate")
    func nominalRateAloneIsEnough() {
        var baseline = OutputFormatBaseline()
        _ = baseline.follow(deviceID: Self.speakers, format: OutputDeviceFormat(nominalRate: 48000, streamRate: nil))
        let change = baseline.observe(OutputDeviceFormat(nominalRate: 44100, streamRate: nil))
        #expect(change != nil)
        let streamAppears = baseline.observe(OutputDeviceFormat(nominalRate: 44100, streamRate: 44100))
        #expect(streamAppears == nil, "a stream rate becoming readable is not a change")
        let streamOnly = baseline.observe(OutputDeviceFormat(nominalRate: 44100, streamRate: 24000))
        #expect(
            streamOnly == Change(
                previous: OutputDeviceFormat(nominalRate: 44100, streamRate: 44100),
                current: OutputDeviceFormat(nominalRate: 44100, streamRate: 24000)
            ),
            "the adopted stream rate is the baseline for a later stream-only change"
        )
    }

    @Test("Repeated notifications without a change are dropped")
    func sameFormatIsDropped() {
        var baseline = watchingSpeakers()
        let same = baseline.observe(format(48000))
        let subHertz = baseline.observe(OutputDeviceFormat(nominalRate: 48000.2, streamRate: 47999.9))
        #expect(same == nil)
        #expect(subHertz == nil)
    }

    @Test("Switching back is reported as a second change")
    func switchBackIsReported() {
        var baseline = watchingSpeakers()
        let away = baseline.observe(format(44100))
        let back = baseline.observe(format(48000))
        #expect(away == Change(previous: format(48000), current: format(44100)))
        #expect(back == Change(previous: format(44100), current: format(48000)))
    }

    @Test("An unreadable format keeps the baseline")
    func unreadableFormatKeepsBaseline() {
        var baseline = watchingSpeakers()
        let unreadable = baseline.observe(nil)
        #expect(unreadable == nil)
        #expect(baseline.format == format(48000))
        let same = baseline.observe(format(48000))
        let changed = baseline.observe(format(16000))
        #expect(same == nil)
        #expect(changed == Change(previous: format(48000), current: format(16000)))
    }

    @Test("A device unreadable when followed is baselined by its first readable format, without an event")
    func firstReadableFormatOnlyBaselines() {
        var baseline = OutputFormatBaseline()
        _ = baseline.follow(deviceID: Self.airPods, format: nil)
        let first = baseline.observe(format(24000))
        #expect(first == nil)
        #expect(baseline.format == format(24000))
        let changed = baseline.observe(format(48000))
        #expect(changed == Change(previous: format(24000), current: format(48000)))
    }

    /// The mic engine sets the output rate to the input rate during startup,
    /// before the provider exists. The baseline is read when the device is
    /// followed, so the late notifications for that change report nothing.
    @Test("A rate change made before the device was followed is never reported")
    func startupRateChangeIsNotReported() {
        var baseline = watchingSpeakers(at: 24000)
        let late = baseline.observe(format(24000))
        #expect(late == nil)
    }

    @Test("Following a new device re-baselines; the same device does not")
    func followRebaselinesOnlyOnNewDevice() {
        var baseline = watchingSpeakers()
        let sameDevice = baseline.follow(deviceID: Self.speakers, format: format(44100))
        #expect(sameDevice == false)
        #expect(baseline.format == format(48000), "a same-device default notification must not hide a pending change")
        let pending = baseline.observe(format(44100))
        #expect(pending == Change(previous: format(48000), current: format(44100)))

        let newDevice = baseline.follow(deviceID: Self.airPods, format: format(24000))
        #expect(newDevice == true)
        #expect(baseline.deviceID == Self.airPods)
        let onNewDevice = baseline.observe(format(24000))
        #expect(onNewDevice == nil)
    }

    @Test("Nothing is reported before a device is followed or after clear()")
    func nothingReportedWhenNotWatching() {
        var unfollowed = OutputFormatBaseline()
        let beforeFollow = unfollowed.observe(format(44100))
        #expect(beforeFollow == nil)

        var baseline = watchingSpeakers()
        baseline.clear()
        #expect(baseline.deviceID == kAudioObjectUnknown)
        let afterClear = baseline.observe(format(44100))
        #expect(afterClear == nil)
    }
}

/// The debounce in `OutputDeviceFormatWatcher`: one check per burst of
/// notifications, dropped when the watched device changes.
@Suite("NotificationCoalescerTests")
struct NotificationCoalescerTests {
    @Test("The notifications of one switch schedule a single check")
    func burstSchedulesOneCheck() throws {
        var coalescer = NotificationCoalescer()
        let nominalRate = coalescer.notificationArrived()
        let streamFormat = coalescer.notificationArrived()
        let generation = try #require(nominalRate)
        #expect(streamFormat == nil)

        let due = coalescer.checkDue(generation: generation)
        #expect(due)
        #expect(coalescer.checkPending == false)
    }

    @Test("A notification after the check schedules the next one")
    func laterNotificationSchedulesAgain() throws {
        var coalescer = NotificationCoalescer()
        let scheduled = coalescer.notificationArrived()
        let first = try #require(scheduled)
        _ = coalescer.checkDue(generation: first)
        let second = coalescer.notificationArrived()
        #expect(second == first)
    }

    @Test("Following another device drops a scheduled check")
    func resetDropsScheduledCheck() throws {
        var coalescer = NotificationCoalescer()
        let staleScheduled = coalescer.notificationArrived()
        let stale = try #require(staleScheduled)
        coalescer.reset()
        let staleDue = coalescer.checkDue(generation: stale)
        #expect(staleDue == false)

        let freshScheduled = coalescer.notificationArrived()
        let fresh = try #require(freshScheduled)
        #expect(fresh != stale)
        let freshDue = coalescer.checkDue(generation: fresh)
        #expect(freshDue)
    }

    @Test("A check that already ran does not run twice")
    func checkRunsOnce() throws {
        var coalescer = NotificationCoalescer()
        let scheduled = coalescer.notificationArrived()
        let generation = try #require(scheduled)
        let first = coalescer.checkDue(generation: generation)
        let again = coalescer.checkDue(generation: generation)
        #expect(first)
        #expect(again == false)
    }
}
