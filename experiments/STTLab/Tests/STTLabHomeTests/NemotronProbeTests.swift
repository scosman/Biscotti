import Foundation
@testable import STTLabHome
import Testing

@Suite("NemotronProbe CLI output parsing")
struct NemotronProbeTests {

    /// A fixture modelled on FluidAudioCLI 0.18.6 output format.
    static let cliOutputJSON = """
    {
        "transcription": {
            "wordTimings": [
                {"token": "Hello", "startTime": 0.0, "endTime": 0.5},
                {"token": "world", "startTime": 0.5, "endTime": 1.0},
                {"token": "this", "startTime": 1.1, "endTime": 1.4},
                {"token": "is", "startTime": 1.4, "endTime": 1.6},
                {"token": "a", "startTime": 1.6, "endTime": 1.7},
                {"token": "test", "startTime": 1.7, "endTime": 2.0}
            ]
        }
    }
    """

    @Test("NemotronCLIOutput parses word timings from fixture")
    func parseCLIOutput() throws {
        let data = Data(Self.cliOutputJSON.utf8)
        let output = try JSONDecoder().decode(NemotronCLIOutput.self, from: data)

        #expect(output.transcription.wordTimings.count == 6)
        #expect(output.transcription.wordTimings[0].token == "Hello")
        #expect(output.transcription.wordTimings[0].startTime == 0.0)
        #expect(output.transcription.wordTimings[0].endTime == 0.5)
        #expect(output.transcription.wordTimings[5].token == "test")
        #expect(output.transcription.wordTimings[5].endTime == 2.0)
    }

    @Test("NemotronCLIOutput handles empty word timings")
    func emptyTimings() throws {
        let json = """
        {
            "transcription": {
                "wordTimings": []
            }
        }
        """
        let output = try JSONDecoder().decode(
            NemotronCLIOutput.self, from: Data(json.utf8)
        )
        #expect(output.transcription.wordTimings.isEmpty)
    }
}
