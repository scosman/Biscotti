import AudioCapture
import CoreAudio
import Foundation
import MeetingCatalog
import MeetingDetection
import Testing

// MARK: - Fixtures

private let voipID = "com.example.voip"

private func voip(pid: pid_t = 10) -> AudioProcess {
    makeProcess(bundleID: voipID, isRunningInput: true, pid: pid)
}

private func voipUser(pid: pid_t = 10) -> MicUser {
    MicUser(bundleID: voipID, pid: pid, objectID: AudioObjectID(pid))
}

private func change(from previous: [MicUser], to nonSelf: [MicUser]) -> DetectionDiagnostic {
    .micUsersChanged(MicUsersChange(
        previous: previous,
        current: MicUserClassification(nonSelf: nonSelf)
    ))
}

// MARK: - Diagnostics stream

@Suite("MeetingDetection — Diagnostics stream")
@MainActor
struct DiagnosticsStreamTests {
    @Test("A dropout shorter than the debounce reports the cancel with its gap")
    func absorbedDropoutReportsGap() async {
        let clock = GateClock()
        let source = FakeActivitySource()
        let detector = makeGateDetector(clock: clock, catalog: FakeMeetingCatalog(), source: source)
        let collector = DiagnosticCollector()
        collector.start(from: detector)
        detector.start()

        source.emit([voip()])
        await collector.waitFor(count: 1)
        source.emit([])
        await collector.waitFor(count: 3)
        clock.advance(by: .milliseconds(2500))
        source.emit([voip()])
        await collector.waitFor(count: 5)

        #expect(collector.diagnostics == [
            change(from: [], to: [voipUser()]),
            change(from: [voipUser()], to: []),
            .micStopDebounceStarted(debounce: .seconds(5)),
            change(from: [], to: [voipUser()]),
            .micStopDebounceCancelled(gap: .milliseconds(2500))
        ])
        detector.stop()
        collector.cancel()
    }

    @Test("A fired debounce reports stop and resume gaps measured from the drop")
    func firedDebounceReportsStopAndResumeGaps() async {
        let clock = GateClock()
        let source = FakeActivitySource()
        let detector = makeGateDetector(clock: clock, catalog: FakeMeetingCatalog(), source: source)
        let collector = DiagnosticCollector()
        collector.start(from: detector)
        detector.start()

        source.emit([voip()])
        source.emit([])
        await collector.waitFor(count: 3)
        clock.advance(by: .seconds(5))
        clock.open()
        await collector.waitFor(count: 4)
        clock.advance(by: .seconds(3))
        source.emit([voip(pid: 11)])
        await collector.waitFor(count: 6)

        #expect(collector.diagnostics == [
            change(from: [], to: [voipUser()]),
            change(from: [voipUser()], to: []),
            .micStopDebounceStarted(debounce: .seconds(5)),
            .allMicUsersStopped(gap: .seconds(5)),
            change(from: [], to: [voipUser(pid: 11)]),
            .micUsersResumed(gap: .seconds(8))
        ])
        detector.stop()
        collector.cancel()
    }

    @Test("A member swap reports a change but starts no debounce")
    func memberSwapIsChangeOnly() async {
        let source = FakeActivitySource()
        let detector = makeNeverDetector(catalog: FakeMeetingCatalog(), source: source)
        let collector = DiagnosticCollector()
        collector.start(from: detector)
        detector.start()

        source.emit([voip(pid: 10)])
        source.emit([voip(pid: 11)])
        await collector.waitFor(count: 2)
        await collector.waitFor(count: 3, maxIterations: 5)

        #expect(collector.diagnostics == [
            change(from: [], to: [voipUser(pid: 10)]),
            change(from: [voipUser(pid: 10)], to: [voipUser(pid: 11)])
        ])
        if case let .micUsersChanged(swap) = collector.diagnostics.last {
            #expect(swap.kind == .changed)
        }
        detector.stop()
        collector.cancel()
    }

    @Test("Snapshots with the same non-self set report nothing new")
    func unchangedSetIsSilent() async {
        let source = FakeActivitySource()
        let detector = makeNeverDetector(catalog: FakeMeetingCatalog(), source: source)
        let collector = DiagnosticCollector()
        collector.start(from: detector)
        detector.start()

        source.emit([voip()])
        // Output toggles and self/system mic use do not change the counted set.
        source.emit([
            makeProcess(bundleID: voipID, isRunningInput: true, isRunningOutput: true, pid: 10),
            makeProcess(bundleID: "com.apple.CoreSpeech", isRunningInput: true, pid: 20)
        ])
        await collector.waitFor(count: 1)
        await collector.waitFor(count: 2, maxIterations: 5)

        #expect(collector.diagnostics == [change(from: [], to: [voipUser()])])
        detector.stop()
        collector.cancel()
    }

    @Test("Meeting start is mirrored, and stop() reports the stop then finishes the stream")
    func meetingEventsMirroredAndStopFinishes() async {
        let source = FakeActivitySource()
        let catalog = FakeMeetingCatalog(
            meetingBundleIDs: ["us.zoom.xos"],
            displayNames: ["us.zoom.xos": "Zoom"]
        )
        let detector = makeImmediateDetector(catalog: catalog, source: source)
        let collector = DiagnosticCollector()
        collector.start(from: detector)
        detector.start()

        source.emit([makeProcess(bundleID: "us.zoom.xos", isRunningInput: true, pid: 5)])
        await collector.waitFor(count: 2)
        detector.stop()
        await collector.waitForFinish()

        let zoom = DetectedApp(bundleID: "us.zoom.xos", displayName: "Zoom")
        let zoomUser = MicUser(bundleID: "us.zoom.xos", pid: 5, objectID: 5)
        #expect(collector.diagnostics == [
            change(from: [], to: [zoomUser]),
            .meetingStarted(zoom),
            .meetingStopped(zoom)
        ])
        #expect(collector.finished)
    }
}

// MARK: - Classification

@Suite("MeetingDetection — Mic user classification")
struct MicUserClassificationTests {
    @Test("Splits mic users into non-self, self and Apple system services")
    func classifiesEachKind() {
        let catalog = FakeMeetingCatalog(meetingBundleIDs: ["com.apple.FaceTime"])
        let snapshot = [
            makeProcess(bundleID: "com.example.voip", isRunningInput: true, pid: 40),
            makeProcess(bundleID: "net.scosman.biscotti.manualtest", isRunningInput: true, pid: 30),
            makeProcess(bundleID: "com.apple.CoreSpeech", isRunningInput: true, pid: 20),
            makeProcess(bundleID: "com.apple.FaceTime", isRunningInput: true, pid: 50),
            makeProcess(bundleID: nil, isRunningInput: true, pid: 10),
            makeProcess(bundleID: "com.spotify.client", isRunningOutput: true, pid: 60)
        ]

        let result = MicUserClassification(
            snapshot: snapshot,
            selfBundlePrefix: "net.scosman.biscotti",
            catalog: catalog
        )

        #expect(result.nonSelf == [
            MicUser(bundleID: nil, pid: 10, objectID: 10),
            MicUser(bundleID: "com.example.voip", pid: 40, objectID: 40),
            MicUser(bundleID: "com.apple.FaceTime", pid: 50, objectID: 50)
        ])
        #expect(result.ignoredSelf == [
            MicUser(bundleID: "net.scosman.biscotti.manualtest", pid: 30, objectID: 30)
        ])
        #expect(result.ignoredSystemServices == [
            MicUser(bundleID: "com.apple.CoreSpeech", pid: 20, objectID: 20)
        ])
    }

    @Test("Change kind follows the before/after counts")
    func changeKinds() {
        let user = MicUser(bundleID: "a", pid: 1, objectID: 1)
        let other = MicUser(bundleID: "b", pid: 2, objectID: 2)
        let dropped = MicUsersChange(previous: [user], current: MicUserClassification())
        let appeared = MicUsersChange(previous: [], current: MicUserClassification(nonSelf: [user]))
        let changed = MicUsersChange(previous: [user], current: MicUserClassification(nonSelf: [other]))
        #expect(dropped.kind == .dropped)
        #expect(appeared.kind == .appeared)
        #expect(changed.kind == .changed)
    }
}

// MARK: - Log formatting

@Suite("MeetingDetection — Diagnostic log lines")
struct DiagnosticLogLineTests {
    @Test("Set changes list current, previous and ignored users")
    func setChangeLine() {
        let diagnostic = DetectionDiagnostic.micUsersChanged(MicUsersChange(
            previous: [MicUser(bundleID: "com.google.Chrome.helper", pid: 123, objectID: 45)],
            current: MicUserClassification(
                ignoredSelf: [MicUser(bundleID: "net.scosman.biscotti", pid: 9, objectID: 3)],
                ignoredSystemServices: [MicUser(bundleID: nil, pid: 88, objectID: 12)]
            )
        ))

        #expect(diagnostic.logDescription
            == "mic users dropped (1->0): now=[] "
            + "was=[com.google.Chrome.helper pid=123 obj=45] "
            + "ignoredSelf=[net.scosman.biscotti pid=9 obj=3] "
            + "ignoredSystem=[<no bundle ID> pid=88 obj=12]")
    }

    @Test("Debounce and event lines carry gap seconds")
    func debounceAndEventLines() {
        let zoom = DetectedApp(bundleID: "us.zoom.xos", displayName: "Zoom")
        #expect(DetectionDiagnostic.micStopDebounceStarted(debounce: .seconds(5)).logDescription
            == "mic-stop debounce started (5.00s)")
        #expect(DetectionDiagnostic.micStopDebounceCancelled(gap: .milliseconds(2346)).logDescription
            == "mic-stop debounce cancelled: dropout absorbed, gap=2.35s")
        #expect(DetectionDiagnostic.allMicUsersStopped(gap: .seconds(5)).logDescription
            == "EVENT allMicUsersStopped: mic-stop debounce fired, gap=5.00s")
        #expect(DetectionDiagnostic.micUsersResumed(gap: .milliseconds(8120)).logDescription
            == "EVENT micUsersResumed: total gap=8.12s")
        #expect(DetectionDiagnostic.meetingStarted(zoom).logDescription == "EVENT started: Zoom (us.zoom.xos)")
        #expect(DetectionDiagnostic.meetingStopped(zoom).logDescription == "EVENT stopped: Zoom (us.zoom.xos)")
    }

    @Test("emittedEvent maps only event-emitting diagnostics")
    func emittedEventMapping() {
        let zoom = DetectedApp(bundleID: "us.zoom.xos", displayName: "Zoom")
        #expect(DetectionDiagnostic.micStopDebounceStarted(debounce: .seconds(5)).emittedEvent == nil)
        #expect(DetectionDiagnostic.micStopDebounceCancelled(gap: .zero).emittedEvent == nil)
        #expect(DetectionDiagnostic.allMicUsersStopped(gap: .zero).emittedEvent == .allMicUsersStopped)
        #expect(DetectionDiagnostic.micUsersResumed(gap: .zero).emittedEvent == .micUsersResumed)
        #expect(DetectionDiagnostic.meetingStarted(zoom).emittedEvent == .started(app: zoom))
        #expect(DetectionDiagnostic.meetingStopped(zoom).emittedEvent == .stopped(app: zoom))
    }
}

// MARK: - AnyClock

@Suite("MeetingDetection — AnyClock elapsed")
struct AnyClockElapsedTests {
    @Test("elapsed() measures from wrapper creation on the wrapped clock")
    func elapsedTracksWrappedClock() {
        let clock = GateClock()
        clock.advance(by: .seconds(10))
        let anyClock = AnyClock(clock)
        #expect(anyClock.elapsed() == .zero)
        clock.advance(by: .milliseconds(1500))
        #expect(anyClock.elapsed() == .milliseconds(1500))
    }
}
