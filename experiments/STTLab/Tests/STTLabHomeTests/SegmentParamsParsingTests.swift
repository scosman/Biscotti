@_spi(STTLab) import Transcription
import STTLabHome
import Testing

@Suite("Segment params CLI parsing")
struct SegmentParamsParsingTests {

    @Test("Valid 'gap=3,sentence=8,max=30' parses correctly")
    func validParsing() throws {
        let params = try SegmentParamsParser.parse("gap=3,sentence=8,max=30")
        #expect(params.pauseSplitSeconds == 3.0)
        #expect(params.sentenceSplitMinSeconds == 8.0)
        #expect(params.maxSegmentSeconds == 30.0)
    }

    @Test("Fractional values work")
    func fractionalValues() throws {
        let params = try SegmentParamsParser.parse("gap=2.5,sentence=7.5,max=25.0")
        #expect(params.pauseSplitSeconds == 2.5)
        #expect(params.sentenceSplitMinSeconds == 7.5)
        #expect(params.maxSegmentSeconds == 25.0)
    }

    @Test("Missing key throws error")
    func missingKey() {
        // Only two of three keys.
        #expect(throws: SegmentParamsError.self) {
            _ = try SegmentParamsParser.parse("gap=3,sentence=8")
        }
    }

    @Test("Unknown key throws error")
    func unknownKey() {
        #expect(throws: SegmentParamsError.self) {
            _ = try SegmentParamsParser.parse("gap=3,sentence=8,max=30,extra=1")
        }
    }

    @Test("Invalid value throws error")
    func invalidValue() {
        #expect(throws: SegmentParamsError.self) {
            _ = try SegmentParamsParser.parse("gap=abc,sentence=8,max=30")
        }
    }
}
