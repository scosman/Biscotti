import AudioCapture
import MeetingCatalog
import MeetingDetection
import Testing

@Suite("MeetingDetection — AudioApps")
struct AudioAppsTests {
    private let selfPrefix = "net.scosman.biscotti"

    private func bundleIDs(
        _ snapshot: [AudioProcess],
        catalog: FakeMeetingCatalog = FakeMeetingCatalog()
    ) -> [String] {
        AudioApps.bundleIDs(in: snapshot, selfBundlePrefix: selfPrefix, catalog: catalog)
    }

    @Test("Lists apps running input or output; skips idle processes")
    func inputOrOutput() {
        let result = bundleIDs([
            makeProcess(bundleID: "com.example.mic", isRunningInput: true, pid: 1),
            makeProcess(bundleID: "com.example.speaker", isRunningOutput: true, pid: 2),
            makeProcess(bundleID: "com.example.idle", pid: 3)
        ])
        #expect(result == ["com.example.mic", "com.example.speaker"])
    }

    @Test("Skips processes without a bundle ID and Biscotti's own processes")
    func skipsNilAndSelf() {
        let result = bundleIDs([
            makeProcess(bundleID: nil, isRunningInput: true, pid: 1),
            makeProcess(bundleID: "net.scosman.biscotti", isRunningInput: true, pid: 2),
            makeProcess(bundleID: "net.scosman.biscotti.transcriber", isRunningOutput: true, pid: 3),
            makeProcess(bundleID: "us.zoom.xos", isRunningInput: true, pid: 4)
        ])
        #expect(result == ["us.zoom.xos"])
    }

    @Test("Resolves helpers to their parent and de-duplicates")
    func resolvesHelpersAndDedupes() {
        let catalog = FakeMeetingCatalog(
            parentMapping: ["com.apple.WebKit.GPU": "com.apple.Safari"]
        )
        let result = bundleIDs([
            makeProcess(bundleID: "com.apple.WebKit.GPU", isRunningOutput: true, pid: 1),
            makeProcess(bundleID: "com.apple.Safari", isRunningInput: true, pid: 2),
            makeProcess(bundleID: "us.zoom.xos", isRunningInput: true, pid: 3),
            makeProcess(bundleID: "us.zoom.xos", isRunningOutput: true, pid: 4)
        ], catalog: catalog)
        #expect(result == ["com.apple.Safari", "us.zoom.xos"])
    }

    @Test("Sorted by bundle ID, ignoring case, whatever the snapshot order")
    func sortedStably() {
        let result = bundleIDs([
            makeProcess(bundleID: "us.zoom.xos", isRunningInput: true, pid: 1),
            makeProcess(bundleID: "Cisco-Systems.Spark", isRunningInput: true, pid: 2),
            makeProcess(bundleID: "com.google.Chrome", isRunningOutput: true, pid: 3)
        ])
        #expect(result == ["Cisco-Systems.Spark", "com.google.Chrome", "us.zoom.xos"])
    }

    @Test("Detector reads the current state without being started")
    @MainActor
    func detectorReadsCurrentSnapshot() async {
        let source = FakeActivitySource()
        source.setCurrentWithoutNotification([
            makeProcess(bundleID: "com.spotify.client", isRunningOutput: true, pid: 1),
            makeProcess(bundleID: "net.scosman.biscotti", isRunningInput: true, pid: 2)
        ])
        let detector = makeImmediateDetector(catalog: FakeMeetingCatalog(), source: source)

        let result = await detector.currentAudioAppBundleIDs()

        #expect(result == ["com.spotify.client"])
    }
}
