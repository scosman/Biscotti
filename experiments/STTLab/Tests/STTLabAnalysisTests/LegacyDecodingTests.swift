import Foundation
@testable import STTLabAnalysis
import Testing

@Suite("Legacy decoding (apple -> challenger)")
struct LegacyDecodingTests {

    @Test("EngineID 'apple' decodes as .challenger")
    func appleDecodesAsChallenger() throws {
        let json = Data(#""apple""#.utf8)
        let decoded = try JSONDecoder().decode(EngineID.self, from: json)
        #expect(decoded == .challenger)
    }

    @Test("EngineID 'challenger' decodes as .challenger")
    func challengerDecodes() throws {
        let json = Data(#""challenger""#.utf8)
        let decoded = try JSONDecoder().decode(EngineID.self, from: json)
        #expect(decoded == .challenger)
    }

    @Test("EngineID encodes as 'challenger'")
    func challengerEncodes() throws {
        let data = try JSONEncoder().encode(EngineID.challenger)
        let str = String(data: data, encoding: .utf8)!
        #expect(str == #""challenger""#)
    }

    @Test("EngineID 'whisper' and 'reference' unchanged")
    func otherEngineIDs() throws {
        let w = try JSONDecoder().decode(EngineID.self, from: Data(#""whisper""#.utf8))
        #expect(w == .whisper)
        let r = try JSONDecoder().decode(EngineID.self, from: Data(#""reference""#.utf8))
        #expect(r == .reference)
    }

    @Test("DecisionParser accepts 'apple_wins' as challengerWins")
    func appleWinsLegacy() {
        var warnings: [String] = []
        let result = DecisionParser.parseDecisionValue(
            "apple_wins", id: "d001", meetingID: "m01", warnings: &warnings
        )
        #expect(result == .challengerWins)
        #expect(warnings.isEmpty)
    }

    @Test("DecisionParser accepts 'challenger_wins'")
    func challengerWins() {
        var warnings: [String] = []
        let result = DecisionParser.parseDecisionValue(
            "challenger_wins", id: "d001", meetingID: "m01", warnings: &warnings
        )
        #expect(result == .challengerWins)
        #expect(warnings.isEmpty)
    }

    @Test("LLMDecisionValue.challengerWins encodes as 'challenger_wins'")
    func challengerWinsEncoding() throws {
        let data = try JSONEncoder().encode(LLMDecisionValue.challengerWins)
        let str = String(data: data, encoding: .utf8)!
        #expect(str == #""challenger_wins""#)
    }
}
