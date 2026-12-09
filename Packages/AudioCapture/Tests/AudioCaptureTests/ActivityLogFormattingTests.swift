import CoreAudio
import Testing
@testable import AudioCapture

@Suite("Process-activity log formatting")
struct ActivityLogFormattingTests {
    @Test("micSummary lists only input-running processes, in snapshot order")
    func micSummaryListsMicUsers() {
        let snapshot = [
            AudioProcess(id: 45, bundleID: "com.google.Chrome", pid: 123, isRunningInput: true, isRunningOutput: true),
            AudioProcess(id: 50, bundleID: "com.spotify.client", pid: 200, isRunningInput: false, isRunningOutput: true),
            AudioProcess(id: 12, bundleID: nil, pid: 88, isRunningInput: true, isRunningOutput: false)
        ]

        #expect(AudioActivityMonitor.micSummary(snapshot)
            == "[com.google.Chrome pid=123 obj=45, <no bundle ID> pid=88 obj=12]")
        #expect(AudioActivityMonitor.micSummary([]) == "[]")
    }

    @Test("propertyName names each monitored selector")
    func propertyNames() {
        #expect(LiveProcessActivitySource.propertyName(kAudioProcessPropertyIsRunning) == "IsRunning")
        #expect(LiveProcessActivitySource.propertyName(kAudioProcessPropertyIsRunningInput) == "IsRunningInput")
        #expect(LiveProcessActivitySource.propertyName(kAudioProcessPropertyIsRunningOutput) == "IsRunningOutput")
    }

    @Test("idList sorts object IDs")
    func idListSorts() {
        #expect(LiveProcessActivitySource.idList([45, 3, 12]) == "[3, 12, 45]")
        #expect(LiveProcessActivitySource.idList([]) == "[]")
    }
}
