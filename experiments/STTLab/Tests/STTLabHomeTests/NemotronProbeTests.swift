import Foundation
@testable import STTLabHome
import Testing

@Suite("NemotronProbe CLI output parsing")
struct NemotronProbeTests {

    // MARK: - Fixture captured from fluidaudiocli at revision 4f2da071 (upstream main)

    /// Real output from `fluidaudiocli transcribe --model-version nemotron-unified
    /// --output-json` on a synthetic clip (`say "Hello world, this is a test of
    /// speech recognition."`).  Paths redacted; timings authentic.
    static let cliOutputJSON = """
    {
      "audioFile" : "synthetic_test.wav",
      "confidence" : 0.9475911,
      "durationSeconds" : 2.9915625,
      "mode" : "batch",
      "modelVersion" : "unified",
      "processingTimeSeconds" : 0.058953046798706055,
      "rtfx" : 50.74483,
      "text" : "Hello world, this is a test of speech recognition.",
      "wordTimings" : [
        { "confidence" : 0.9987793,  "endTime" : 0.64, "startTime" : 0.56, "word" : "Hello" },
        { "confidence" : 0.8826497,  "endTime" : 1.12, "startTime" : 0.72, "word" : "world," },
        { "confidence" : 0.99902344, "endTime" : 1.36, "startTime" : 1.28, "word" : "this" },
        { "confidence" : 0.99902344, "endTime" : 1.52, "startTime" : 1.44, "word" : "is" },
        { "confidence" : 0.8779297,  "endTime" : 1.6,  "startTime" : 1.52, "word" : "a" },
        { "confidence" : 0.99902344, "endTime" : 1.76, "startTime" : 1.68, "word" : "test" },
        { "confidence" : 0.9980469,  "endTime" : 2.0,  "startTime" : 1.92, "word" : "of" },
        { "confidence" : 0.99934894, "endTime" : 2.24, "startTime" : 2.08, "word" : "speech" },
        { "confidence" : 0.9080078,  "endTime" : 2.96, "startTime" : 2.48, "word" : "recognition." }
      ]
    }
    """

    @Test("Parses word timings and text from real CLI output")
    func parseCLIOutput() throws {
        let data = Data(Self.cliOutputJSON.utf8)
        let output = try JSONDecoder().decode(NemotronCLIOutput.self, from: data)

        #expect(output.text == "Hello world, this is a test of speech recognition.")
        #expect(output.wordTimings.count == 9)
        #expect(output.wordTimings[0].word == "Hello")
        #expect(output.wordTimings[0].startTime == 0.56)
        #expect(output.wordTimings[0].endTime == 0.64)
        #expect(output.wordTimings[0].confidence > 0.99)
        #expect(output.wordTimings[8].word == "recognition.")
        #expect(output.wordTimings[8].endTime == 2.96)
    }

    @Test("Decodes optional top-level metadata")
    func parsesMetadata() throws {
        let data = Data(Self.cliOutputJSON.utf8)
        let output = try JSONDecoder().decode(NemotronCLIOutput.self, from: data)

        #expect(output.audioFile == "synthetic_test.wav")
        #expect(output.mode == "batch")
        #expect(output.modelVersion == "unified")
        #expect(output.durationSeconds != nil)
        #expect(output.rtfx != nil)
    }

    @Test("Handles empty word timings")
    func emptyTimings() throws {
        let json = """
        {
            "text": "",
            "wordTimings": []
        }
        """
        let output = try JSONDecoder().decode(
            NemotronCLIOutput.self, from: Data(json.utf8)
        )
        #expect(output.wordTimings.isEmpty)
        #expect(output.text == "")
    }

    @Test("Tolerates missing optional fields")
    func minimalJSON() throws {
        let json = """
        {
            "text": "hi",
            "wordTimings": [
                {"word": "hi", "startTime": 0.0, "endTime": 0.5, "confidence": 0.9}
            ]
        }
        """
        let output = try JSONDecoder().decode(
            NemotronCLIOutput.self, from: Data(json.utf8)
        )
        #expect(output.wordTimings.count == 1)
        #expect(output.audioFile == nil)
        #expect(output.confidence == nil)
    }
}
