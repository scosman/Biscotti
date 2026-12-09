import Foundation
import Testing
@testable import Transcription

@Suite("FluidLanguageLabeler")
struct FluidLanguageLabelerTests {
    @Test("returns unknown for empty text")
    func emptyText() {
        let result = FluidLanguageLabeler.label(text: "", allowed: ["en", "fr"])
        #expect(result.code == "unknown")
        #expect(result.confidence == nil)
    }

    @Test("returns unknown for whitespace-only text")
    func whitespaceOnly() {
        let result = FluidLanguageLabeler.label(text: "   \n  ", allowed: ["en"])
        #expect(result.code == "unknown")
        #expect(result.confidence == nil)
    }

    @Test("returns unknown when guesser returns empty")
    func guesserReturnsEmpty() {
        let result = FluidLanguageLabeler.label(
            text: "hello world",
            allowed: ["en"]
        ) { _, _ in [] }
        #expect(result.code == "unknown")
        #expect(result.confidence == nil)
    }

    @Test("returns unknown when confidence is below threshold")
    func belowThreshold() {
        let result = FluidLanguageLabeler.label(
            text: "hello world",
            allowed: ["en"]
        ) { _, _ in [(code: "en", p: 0.3)] }
        #expect(result.code == "unknown")
        #expect(result.confidence == nil)
    }

    @Test("returns top result when above threshold")
    func aboveThreshold() {
        let result = FluidLanguageLabeler.label(
            text: "hello world",
            allowed: ["en", "fr"]
        ) { _, _ in [(code: "en", p: 0.9), (code: "fr", p: 0.05)] }
        #expect(result.code == "en")
        #expect(result.confidence == 0.9)
    }

    @Test("normalizes zh-Hans to zh")
    func normalizesChineseVariant() {
        let result = FluidLanguageLabeler.label(
            text: "some text",
            allowed: ["zh"]
        ) { _, _ in [(code: "zh-Hans", p: 0.95)] }
        #expect(result.code == "zh")
    }

    @Test("strips region subtag")
    func stripsRegionSubtag() {
        let result = FluidLanguageLabeler.label(
            text: "some text",
            allowed: ["en"]
        ) { _, _ in [(code: "en-US", p: 0.8)] }
        #expect(result.code == "en")
    }

    @Test("minimum confidence constant is 0.6")
    func minimumConfidence() {
        #expect(FluidLanguageLabeler.minimumConfidence == 0.6)
    }
}
