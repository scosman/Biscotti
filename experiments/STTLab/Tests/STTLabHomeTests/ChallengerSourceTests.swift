import Foundation
@_spi(STTLab) import Transcription
import STTLabAnalysis
import STTLabCore
import STTLabHome
import Testing

@Suite("ChallengerSource")
struct ChallengerSourceTests {

    @Test("parse 'apple' returns .apple with resultsDir")
    func parseApple() throws {
        let dir = URL(fileURLWithPath: "/tmp/results")
        let source = try ChallengerSource.parse(
            "apple",
            resultsDir: dir,
            parameters: .tuned
        )
        if case let .apple(resultsDir) = source {
            #expect(resultsDir == dir)
        } else {
            Issue.record("Expected .apple case")
        }
    }

    @Test("parse 'apple' without resultsDir throws")
    func parseAppleNoDir() {
        #expect(throws: ChallengerParseError.self) {
            _ = try ChallengerSource.parse(
                "apple",
                resultsDir: nil,
                parameters: .tuned
            )
        }
    }

    @Test("parse 'fluid:parakeet-ultra-v2' returns .fluid")
    func parseFluid() throws {
        let params = FluidSegmenter.Parameters(
            pauseSplitSeconds: 3, sentenceSplitMinSeconds: 8, maxSegmentSeconds: 30
        )
        let source = try ChallengerSource.parse(
            "fluid:parakeet-ultra-v2",
            resultsDir: nil,
            parameters: params
        )
        if case let .fluid(tag, p) = source {
            #expect(tag == "parakeet-ultra-v2")
            #expect(p == params)
        } else {
            Issue.record("Expected .fluid case")
        }
    }

    @Test("parse 'fluid:' with empty tag throws")
    func parseFluidEmptyTag() {
        #expect(throws: ChallengerParseError.self) {
            _ = try ChallengerSource.parse(
                "fluid:",
                resultsDir: nil,
                parameters: .tuned
            )
        }
    }

    @Test("parse unknown format throws")
    func parseUnknown() {
        #expect(throws: ChallengerParseError.self) {
            _ = try ChallengerSource.parse(
                "whisper",
                resultsDir: nil,
                parameters: .tuned
            )
        }
    }

    @Test("displayName for Apple source")
    func displayNameApple() {
        let source = ChallengerSource.apple(
            resultsDir: URL(fileURLWithPath: "/tmp")
        )
        #expect(source.displayName == "Apple Speech")
    }

    @Test("displayName for known Fluid run tags")
    func displayNameFluid() {
        let source = ChallengerSource.fluid(
            runTag: "parakeet-ultra-v2",
            parameters: .tuned
        )
        #expect(source.displayName == "Parakeet Ultra")

        let cohere = ChallengerSource.fluid(
            runTag: "cohere-nano-v1",
            parameters: .tuned
        )
        #expect(cohere.displayName == "Cohere Nano")

        // Legacy v1 run data still maps to a recognizable name.
        let v1 = ChallengerSource.fluid(
            runTag: "parakeet-ultra-v1",
            parameters: .tuned
        )
        #expect(v1.displayName == "Parakeet Ultra (v1)")
    }

    @Test("Fluid loader produces EngineTranscript from synthetic output")
    func fluidLoaderIntegration() throws {
        // Create a temporary workspace with a FluidRunOutput file.
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sttlab-test-\(UUID().uuidString)")
        let fluidDir = tmpDir.appendingPathComponent("home/fluid/test-run")
        try FileManager.default.createDirectory(
            at: fluidDir, withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let snapshot = FluidTranscriptSnapshot(
            tokens: [
                FluidTokenSnapshot(text: "▁hello", start: 0.0, end: 0.5),
                FluidTokenSnapshot(text: "▁world", start: 0.5, end: 1.0)
            ],
            words: [
                FluidWordSnapshot(text: "hello", start: 0.0, end: 0.5, probability: 0.95),
                FluidWordSnapshot(text: "world", start: 0.5, end: 1.0, probability: 0.9)
            ],
            language: "en",
            languageConfidence: 0.98,
            loadSeconds: 1.0,
            decodeSeconds: 2.0
        )

        let output = FluidRunOutput(
            meetingID: "m01",
            status: .completed,
            runTag: "test-run",
            methodID: "test",
            modelRevision: "test",
            fluidAudioVersion: "0.18.6",
            settings: [:],
            machine: MachineInfo.current(),
            audioDurationSeconds: 1.0,
            transcript: snapshot
        )

        let outputURL = fluidDir.appendingPathComponent("m01.json")
        try JSONFiles.write(output, to: outputURL)

        let params = FluidSegmenter.Parameters(
            pauseSplitSeconds: 3, sentenceSplitMinSeconds: 8, maxSegmentSeconds: 30
        )

        let loaded = try ChallengerSource.loadFluidTranscript(
            workspace: tmpDir,
            meetingID: "m01",
            runTag: "test-run",
            parameters: params
        )

        let result = try #require(loaded)
        #expect(result.transcript.engine == .challenger)
        #expect(!result.transcript.words.isEmpty)
        #expect(result.transcript.displayText.contains("hello"))
        #expect(result.transcript.displayText.contains("world"))
        #expect(result.output.meetingID == "m01")
    }

    @Test("Fluid loader returns nil for missing file")
    func fluidLoaderMissing() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sttlab-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let params = FluidSegmenter.Parameters(
            pauseSplitSeconds: 3, sentenceSplitMinSeconds: 8, maxSegmentSeconds: 30
        )

        let loaded = try ChallengerSource.loadFluidTranscript(
            workspace: tmpDir,
            meetingID: "m99",
            runTag: "nonexistent",
            parameters: params
        )
        #expect(loaded == nil)
    }
}
