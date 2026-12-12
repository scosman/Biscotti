import Foundation
import STTLabCore
import Testing

@Suite("FluidRunOutput round-trip")
struct FluidRunOutputTests {

    @Test("encode/decode round-trip preserves all fields")
    func roundTrip() throws {
        let snapshot = FluidTranscriptSnapshot(
            tokens: [
                FluidTokenSnapshot(text: "▁hello", start: 0.0, end: 0.5, confidence: 0.95),
                FluidTokenSnapshot(text: "▁world", start: 0.5, end: 1.0, confidence: nil)
            ],
            words: [
                FluidWordSnapshot(text: "hello", start: 0.0, end: 0.5, probability: 0.95),
                FluidWordSnapshot(text: "world", start: 0.5, end: 1.0, probability: 0.9)
            ],
            language: "en",
            languageConfidence: 0.98,
            loadSeconds: 1.5,
            decodeSeconds: 3.2
        )

        let output = FluidRunOutput(
            meetingID: "m01",
            status: .completed,
            runTag: "parakeet-ultra-v1",
            methodID: "parakeet-ultra-v1",
            modelRevision: "abc123",
            fluidAudioVersion: "0.18.6",
            settings: ["method": "parakeet-ultra-v1", "melChunkContext": "nil"],
            machine: MachineInfo.current(),
            loadSeconds: 1.5,
            decodeSeconds: 3.2,
            audioDurationSeconds: 60.0,
            transcript: snapshot
        )

        let encoder = JSONEncoder()
        let data = try encoder.encode(output)
        let decoder = JSONDecoder()
        let decoded = try decoder.decode(FluidRunOutput.self, from: data)

        #expect(decoded.schemaVersion == SchemaVersions.fluid)
        #expect(decoded.meetingID == "m01")
        #expect(decoded.status == .completed)
        #expect(decoded.runTag == "parakeet-ultra-v1")
        #expect(decoded.methodID == "parakeet-ultra-v1")
        #expect(decoded.modelRevision == "abc123")
        #expect(decoded.fluidAudioVersion == "0.18.6")
        #expect(decoded.settings["method"] == "parakeet-ultra-v1")
        #expect(decoded.loadSeconds == 1.5)
        #expect(decoded.decodeSeconds == 3.2)
        #expect(decoded.audioDurationSeconds == 60.0)
        #expect(decoded.error == nil)

        // Transcript snapshot.
        let ts = try #require(decoded.transcript)
        #expect(ts.tokens.count == 2)
        #expect(ts.words.count == 2)
        #expect(ts.language == "en")
        #expect(ts.languageConfidence == 0.98)
        #expect(ts.loadSeconds == 1.5)
        #expect(ts.decodeSeconds == 3.2)

        // Token details preserved.
        #expect(ts.tokens[0].text == "▁hello")
        #expect(ts.tokens[0].confidence == 0.95)
        #expect(ts.tokens[1].confidence == nil)

        // Word details preserved.
        #expect(ts.words[0].text == "hello")
        #expect(ts.words[0].probability == 0.95)
    }

    @Test("schema version is SchemaVersions.fluid")
    func schemaVersion() {
        let output = FluidRunOutput(
            meetingID: "m01",
            status: .failed,
            runTag: "test",
            methodID: "test",
            modelRevision: "test",
            fluidAudioVersion: "0.18.6",
            settings: [:],
            machine: MachineInfo.current(),
            audioDurationSeconds: 10.0,
            error: ErrorInfo(domain: "TestError", code: 1, description: "test error", debugDescription: "test error")
        )
        #expect(output.schemaVersion == 1)
        #expect(output.schemaVersion == SchemaVersions.fluid)
    }

    @Test("failed output with error round-trips")
    func failedOutput() throws {
        let output = FluidRunOutput(
            meetingID: "m02",
            status: .failed,
            runTag: "parakeet-v3-v1",
            methodID: "parakeet-v3-v1",
            modelRevision: "def456",
            fluidAudioVersion: "0.18.6",
            settings: [:],
            machine: MachineInfo.current(),
            audioDurationSeconds: 0,
            error: ErrorInfo(domain: "FluidRunnerError", code: 1, description: "Model not found", debugDescription: "Model not found")
        )

        let data = try JSONEncoder().encode(output)
        let decoded = try JSONDecoder().decode(FluidRunOutput.self, from: data)

        #expect(decoded.status == .failed)
        #expect(decoded.transcript == nil)
        #expect(decoded.error?.description == "Model not found")
    }

    @Test("FluidLoadTimeEntry round-trip")
    func loadTimeEntry() throws {
        let entry = FluidLoadTimeEntry(
            runTag: "parakeet-ultra-v1",
            loadSeconds: 2.5,
            timestamp: "2026-12-09T10:00:00.000Z"
        )

        let data = try JSONEncoder().encode(entry)
        let decoded = try JSONDecoder().decode(FluidLoadTimeEntry.self, from: data)

        #expect(decoded.runTag == "parakeet-ultra-v1")
        #expect(decoded.loadSeconds == 2.5)
        #expect(decoded.timestamp == "2026-12-09T10:00:00.000Z")
    }
}
