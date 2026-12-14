import AudioCapture
import Recording
import Testing

@Suite("RecordingStatusText.seriousNote")
struct RecordingStatusTextTests {
    struct Case: CustomTestStringConvertible {
        let name: String
        let state: PipelineState
        let warnings: CaptureWarnings
        let expected: String?

        var testDescription: String {
            name
        }
    }

    static let reconnectingText = "Reconnecting audio\u{2026}"

    static let seriousCases: [Case] = [
        Case(name: "long reconnect, mic", state: .reconnecting, warnings: [.noMicAudio], expected: reconnectingText),
        Case(
            name: "long reconnect, Mac audio", state: .reconnecting, warnings: [.noSystemAudio],
            expected: reconnectingText
        ),
        Case(
            name: "long reconnect beats every warning", state: .reconnecting,
            warnings: [.noMicAudio, .silentMicAudio, .noSystemAudio, .silentSystemAudio],
            expected: reconnectingText
        ),
        Case(name: "no mic audio", state: .recording, warnings: [.noMicAudio], expected: "No mic audio"),
        Case(name: "silent mic", state: .recording, warnings: [.silentMicAudio], expected: "Mic is silent"),
        Case(name: "no Mac audio", state: .recording, warnings: [.noSystemAudio], expected: "No Mac audio"),
        Case(
            name: "no mic audio beats silent mic", state: .recording,
            warnings: [.noMicAudio, .silentMicAudio], expected: "No mic audio"
        ),
        Case(
            name: "no mic audio beats no Mac audio", state: .recording,
            warnings: [.noMicAudio, .noSystemAudio], expected: "No mic audio"
        ),
        Case(
            name: "silent mic beats no Mac audio", state: .recording,
            warnings: [.silentMicAudio, .noSystemAudio], expected: "Mic is silent"
        ),
        Case(
            name: "silent Mac audio does not hide no mic audio", state: .recording,
            warnings: [.noMicAudio, .silentSystemAudio], expected: "No mic audio"
        ),
        Case(
            name: "silent Mac audio does not hide silent mic", state: .recording,
            warnings: [.silentMicAudio, .silentSystemAudio], expected: "Mic is silent"
        ),
        Case(
            name: "short reconnect with a silent mic shows the mic", state: .reconnecting,
            warnings: [.silentMicAudio], expected: "Mic is silent"
        )
    ]

    @Test("Serious issues by priority", arguments: seriousCases)
    func priorityTable(_ testCase: Case) {
        let note = RecordingStatusText.seriousNote(
            pipelineState: testCase.state,
            warnings: testCase.warnings
        )
        #expect(note == testCase.expected)
    }

    static let nilCases: [Case] = [
        Case(name: "healthy", state: .recording, warnings: [], expected: nil),
        Case(name: "silent Mac audio", state: .recording, warnings: [.silentSystemAudio], expected: nil),
        Case(name: "short reconnect", state: .reconnecting, warnings: [], expected: nil),
        Case(
            name: "short reconnect, silent Mac audio", state: .reconnecting,
            warnings: [.silentSystemAudio], expected: nil
        )
    ]

    @Test("Nil for a healthy recording, silent Mac audio and a short reconnect", arguments: nilCases)
    func nilForInformationalOrShort(_ testCase: Case) {
        let note = RecordingStatusText.seriousNote(
            pipelineState: testCase.state,
            warnings: testCase.warnings
        )
        #expect(note == nil)
    }
}
