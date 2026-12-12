import Testing
@testable @_spi(STTLab) import STTLabHome

@Suite("FluidRunner.runTag")
struct FluidRunnerRunTagTests {
    @Test("plain method id")
    func plainMethodId() {
        let tag = FluidRunner.runTag(methodID: "cohere-nano-v1", melChunkContext: nil)
        #expect(tag == "cohere-nano-v1")
    }

    @Test("melChunkContext on")
    func mccOn() {
        let tag = FluidRunner.runTag(methodID: "parakeet-ultra-v2", melChunkContext: true)
        #expect(tag == "parakeet-ultra-v2+mcc-on")
    }

    @Test("transcript mode clean")
    func transcriptModeClean() {
        let tag = FluidRunner.runTag(
            methodID: "cohere-nano-v1", melChunkContext: nil,
            cohereTranscriptMode: "clean"
        )
        #expect(tag == "cohere-nano-v1+clean")
    }

    @Test("transcript mode verbatim")
    func transcriptModeVerbatim() {
        let tag = FluidRunner.runTag(
            methodID: "cohere-nano-v1", melChunkContext: nil,
            cohereTranscriptMode: "verbatim"
        )
        #expect(tag == "cohere-nano-v1+verbatim")
    }

    @Test("transcript mode with suffix")
    func transcriptModeWithSuffix() {
        let tag = FluidRunner.runTag(
            methodID: "cohere-nano-v1", melChunkContext: nil,
            cohereTranscriptMode: "clean", suffix: "+extra"
        )
        #expect(tag == "cohere-nano-v1+clean+extra")
    }

    @Test("melChunkContext and transcript mode combined")
    func mccAndTranscriptMode() {
        let tag = FluidRunner.runTag(
            methodID: "cohere-nano-v1", melChunkContext: true,
            cohereTranscriptMode: "clean"
        )
        #expect(tag == "cohere-nano-v1+mcc-on+clean")
    }

    @Test("nil transcript mode produces no suffix")
    func nilTranscriptMode() {
        let tag = FluidRunner.runTag(
            methodID: "cohere-nano-v1", melChunkContext: nil,
            cohereTranscriptMode: nil
        )
        #expect(tag == "cohere-nano-v1")
    }
}
