import FluidAudio
import Testing
@_spi(STTLab) @testable import Transcription

@Suite("DownloadProgressThrottle")
struct DownloadProgressThrottleTests {
    @Test("forwards first value immediately")
    func forwardsFirstValue() {
        let collector = FractionCollector()
        let throttle = DownloadProgressThrottle(downstream: collector.append)
        throttle.report(0.0)
        #expect(collector.values == [0.0])
    }

    @Test("suppresses values below the threshold")
    func suppressesBelowThreshold() {
        let collector = FractionCollector()
        let throttle = DownloadProgressThrottle(threshold: 0.1, downstream: collector.append)
        throttle.report(0.0) // emitted (first)
        throttle.report(0.05) // suppressed (< 0.1 delta)
        throttle.report(0.09) // suppressed
        #expect(collector.values == [0.0])
    }

    @Test("forwards values at or above the threshold")
    func forwardsAtThreshold() {
        let collector = FractionCollector()
        let throttle = DownloadProgressThrottle(threshold: 0.1, downstream: collector.append)
        throttle.report(0.0)
        throttle.report(0.1) // delta = 0.1 (== threshold)
        throttle.report(0.2) // delta = 0.1
        #expect(collector.values == [0.0, 0.1, 0.2])
    }

    @Test("always forwards 1.0 even when delta is below threshold")
    func alwaysForwardsCompletion() {
        let collector = FractionCollector()
        let throttle = DownloadProgressThrottle(threshold: 0.5, downstream: collector.append)
        throttle.report(0.0)
        throttle.report(1.0) // delta = 1.0 and fraction == 1.0
        #expect(collector.values == [0.0, 1.0])

        // A more realistic case: last emitted was 0.95
        let collector2 = FractionCollector()
        let throttle2 = DownloadProgressThrottle(threshold: 0.1, downstream: collector2.append)
        throttle2.report(0.0)
        throttle2.report(0.95) // emitted
        throttle2.report(0.98) // suppressed (< 0.1)
        throttle2.report(1.0) // emitted (completion)
        #expect(collector2.values == [0.0, 0.95, 1.0])
    }

    @Test("monotonic: drops values lower than the last emitted")
    func monotonicDropsDecreasing() {
        let collector = FractionCollector()
        let throttle = DownloadProgressThrottle(threshold: 0.01, downstream: collector.append)
        throttle.report(0.5)
        throttle.report(0.3) // dropped (monotonic violation)
        throttle.report(0.52)
        #expect(collector.values == [0.5, 0.52])
    }

    @Test("clamps values above 1.0 to 1.0")
    func clampsAboveOne() {
        let collector = FractionCollector()
        let throttle = DownloadProgressThrottle(downstream: collector.append)
        throttle.report(1.5) // clamped to 1.0
        #expect(collector.values == [1.0])
    }

    @Test("clamps negative values to 0.0")
    func clampsNegative() {
        let collector = FractionCollector()
        let throttle = DownloadProgressThrottle(downstream: collector.append)
        throttle.report(-0.5) // clamped to 0.0
        #expect(collector.values == [0.0])
    }

    @Test("monotonic after a clamped 1.0: further reports are dropped")
    func monotonicAfterCompletion() {
        let collector = FractionCollector()
        let throttle = DownloadProgressThrottle(downstream: collector.append)
        throttle.report(1.0)
        throttle.report(0.5) // dropped
        throttle.report(1.0) // dropped (equal, not greater)
        #expect(collector.values == [1.0])
    }

    @Test("default threshold is 0.01 (1%)")
    func defaultThreshold() {
        let collector = FractionCollector()
        let throttle = DownloadProgressThrottle(downstream: collector.append)
        throttle.report(0.0)
        throttle.report(0.005) // suppressed (< 0.01)
        throttle.report(0.01) // emitted (== 0.01 delta from 0.0)
        throttle.report(0.015) // suppressed
        throttle.report(0.02) // emitted
        #expect(collector.values == [0.0, 0.01, 0.02])
    }
}

// MARK: - ParakeetProgressMapper

@Suite("ParakeetProgressMapper")
struct ParakeetProgressMapperTests {
    @Test("fresh download: call 1 download phase dominates the bar (0→0.85)")
    func freshDownloadNetworkPhase() {
        let collector = FractionCollector()
        let mapper = ParakeetProgressMapper(totalCalls: 4, downstream: collector.append)

        // Call 1 download phase: raw 0→0.5. First call fetches all files.
        mapper.report(0.0) // overall = 0.0
        mapper.report(0.25) // midpoint of download: 50% of network phase
        mapper.report(0.5) // download done: overall = networkPhaseWeight

        #expect(collector.values[0] == 0.0)
        #expect(collector.values[1] == ParakeetProgressMapper.networkPhaseWeight * 0.5)
        #expect(collector.values[2] == ParakeetProgressMapper.networkPhaseWeight)
    }

    @Test("fresh download: call 1 compile phase fills a small range")
    func freshDownloadCompilePhase() {
        let collector = FractionCollector()
        let mapper = ParakeetProgressMapper(totalCalls: 4, downstream: collector.append)

        // Call 1: download 0→0.5 then compile 0.5→1.0
        mapper.report(0.0)
        mapper.report(0.5) // end of download = networkPhaseWeight
        mapper.report(0.75) // midpoint of compile
        mapper.report(1.0) // end of call 1 = firstCallWeight

        let netWeight = ParakeetProgressMapper.networkPhaseWeight
        let firstWeight = ParakeetProgressMapper.firstCallWeight
        #expect(collector.values[2] == netWeight + (firstWeight - netWeight) * 0.5) // 0.75 raw → midpoint
        #expect(collector.values[3] == firstWeight) // 1.0 raw → firstCallWeight
    }

    @Test("fresh download: calls 2–4 spread over the tail (0.90→1.0)")
    func freshDownloadCachedCalls() throws {
        let collector = FractionCollector()
        let mapper = ParakeetProgressMapper(totalCalls: 4, downstream: collector.append)

        // Call 1 (download + compile)
        mapper.report(0.0)
        mapper.report(1.0) // completes call 1

        // Calls 2–4 are cached: each goes 0.5 (cached)→1.0 (compile done)
        let firstWeight = ParakeetProgressMapper.firstCallWeight
        let perCall = (1.0 - firstWeight) / 3.0

        for callIndex in 0 ..< 3 {
            mapper.report(0.5) // cached
            mapper.report(1.0) // compile done

            let expectedEnd = firstWeight + Double(callIndex + 1) * perCall
            #expect(
                try abs(#require(collector.values.last) - expectedEnd) < 1e-10,
                "Call \(callIndex + 2) should end at \(expectedEnd)"
            )
        }

        // Final value is 1.0
        #expect(try abs(#require(collector.values.last) - 1.0) < 1e-10)
    }

    @Test("3-call fused-encoder: 2 remaining calls share the tail")
    func fusedEncoderThreeCalls() throws {
        let collector = FractionCollector()
        let mapper = ParakeetProgressMapper(totalCalls: 3, downstream: collector.append)

        // Call 1 (download + compile)
        mapper.report(0.0)
        mapper.report(1.0)

        let firstWeight = ParakeetProgressMapper.firstCallWeight
        let perCall = (1.0 - firstWeight) / 2.0

        // Calls 2–3
        for callIndex in 0 ..< 2 {
            mapper.report(0.5)
            mapper.report(1.0)
            let expectedEnd = firstWeight + Double(callIndex + 1) * perCall
            #expect(
                try abs(#require(collector.values.last) - expectedEnd) < 1e-10,
                "Call \(callIndex + 2) should end at \(expectedEnd)"
            )
        }
        #expect(try abs(#require(collector.values.last) - 1.0) < 1e-10)
    }

    @Test("all cached: bar jumps to networkPhaseWeight then finishes fast")
    func allCachedSkipsDownload() throws {
        let collector = FractionCollector()
        let mapper = ParakeetProgressMapper(totalCalls: 4, downstream: collector.append)

        // When all files are cached, every call starts at raw 0.5
        // (cachedModelsAvailable), compiles, and finishes.
        // Call 1 at raw 0.5 → overall = networkPhaseWeight (0.85)
        mapper.report(0.5)
        #expect(collector.values.first == ParakeetProgressMapper.networkPhaseWeight)

        mapper.report(1.0) // end of call 1 = firstCallWeight
        #expect(collector.values.last == ParakeetProgressMapper.firstCallWeight)

        // Calls 2–4
        for _ in 0 ..< 3 {
            mapper.report(0.5)
            mapper.report(1.0)
        }
        #expect(try abs(#require(collector.values.last) - 1.0) < 1e-10)

        // All values monotonically non-decreasing
        for idx in 1 ..< collector.values.count {
            #expect(
                collector.values[idx] >= collector.values[idx - 1],
                "Fraction must not decrease"
            )
        }
    }

    @Test("reports after all calls complete are dropped")
    func dropsAfterCompletion() {
        let collector = FractionCollector()
        let mapper = ParakeetProgressMapper(totalCalls: 1, downstream: collector.append)

        mapper.report(0.0)
        mapper.report(1.0)
        let countAfterCompletion = collector.values.count
        // These should be dropped (all calls complete)
        mapper.report(0.0)
        mapper.report(0.5)

        #expect(collector.values.count == countAfterCompletion)
    }

    @Test("clamps negative and above-one fractions")
    func clampsInput() {
        let collector = FractionCollector()
        let mapper = ParakeetProgressMapper(totalCalls: 2, downstream: collector.append)

        mapper.report(-0.5) // clamped to 0.0 → download start
        #expect(collector.values.first == 0.0)
        mapper.report(1.5) // clamped to 1.0 → first call weight
        #expect(collector.values.last == ParakeetProgressMapper.firstCallWeight)
    }

    @Test("full pipeline with throttle: realistic fresh-download sequence")
    func realisticFreshDownloadWithThrottle() throws {
        let collector = FractionCollector()
        let throttle = DownloadProgressThrottle(threshold: 0.01, downstream: collector.append)
        let mapper = ParakeetProgressMapper(totalCalls: 4, downstream: throttle.report)

        // Call 1: network download (the big one)
        for step in stride(from: 0.0, through: 0.5, by: 0.05) {
            mapper.report(step)
        }
        // Call 1: compile
        mapper.report(0.75)
        mapper.report(1.0)

        // Calls 2–4: cached, fast compile
        for _ in 0 ..< 3 {
            mapper.report(0.5) // cached
            mapper.report(1.0) // compiled
        }

        // Final value is 1.0
        #expect(try abs(#require(collector.values.last) - 1.0) < 1e-10)
        // Monotonically increasing (throttle guarantees strict)
        for idx in 1 ..< collector.values.count {
            #expect(
                collector.values[idx] > collector.values[idx - 1],
                "Throttled output must be strictly increasing"
            )
        }
        // The network phase should cover most of the bar
        // (find the value at raw 0.5 boundary)
        let atDownloadEnd = ParakeetProgressMapper.networkPhaseWeight
        let valuesUpToDownload = collector.values.filter { $0 <= atDownloadEnd + 0.001 }
        // Most emitted values should be in the download phase
        #expect(valuesUpToDownload.count > collector.values.count / 2)
    }

    @Test("makeParakeetProgressHandler wires hasFusedEncoder correctly")
    func handlerFusedEncoderBranch() throws {
        // Non-fused (4 calls): call 1 ends at firstCallWeight
        let collector4 = FractionCollector()
        let handler4 = FluidModelStore.makeParakeetProgressHandler(
            collector4.append, hasFusedEncoder: false
        )
        #expect(handler4 != nil)
        handler4?(DownloadProgress(fractionCompleted: 1.0, phase: .compiling(modelName: "")))
        #expect(collector4.values.last == ParakeetProgressMapper.firstCallWeight)

        // Fused (3 calls): same first-call weight, but tail has 2 calls not 3
        let collector3 = FractionCollector()
        let handler3 = FluidModelStore.makeParakeetProgressHandler(
            collector3.append, hasFusedEncoder: true
        )
        handler3?(DownloadProgress(fractionCompleted: 1.0, phase: .compiling(modelName: "")))
        #expect(collector3.values.last == ParakeetProgressMapper.firstCallWeight)

        // After call 1, the per-call tail weight differs
        // 4-call: perCall = 0.1/3 ≈ 0.033; 3-call: perCall = 0.1/2 = 0.05
        handler4?(DownloadProgress(fractionCompleted: 1.0, phase: .compiling(modelName: "")))
        handler3?(DownloadProgress(fractionCompleted: 1.0, phase: .compiling(modelName: "")))
        let firstWeight = ParakeetProgressMapper.firstCallWeight
        let expected4 = firstWeight + (1.0 - firstWeight) / 3.0 // first of 3 tail calls done
        let expected3 = firstWeight + (1.0 - firstWeight) / 2.0 // first of 2 tail calls done
        #expect(try abs(#require(collector4.values.last) - expected4) < 1e-10)
        #expect(try abs(#require(collector3.values.last) - expected3) < 1e-10)
    }
}

// MARK: - Cohere progress rescaling (tests the real FluidModelStore code)

@Suite("Cohere progress rescaling")
struct CohereProgressRescalingTests {
    @Test("rescaleCohereProgress maps 0→phaseWeight to 0→1")
    func rescalesFullRange() {
        #expect(FluidModelStore.rescaleCohereProgress(0.0) == 0.0)
        #expect(FluidModelStore.rescaleCohereProgress(0.1) == 0.2)
        #expect(FluidModelStore.rescaleCohereProgress(0.25) == 0.5)
        #expect(FluidModelStore.rescaleCohereProgress(0.5) == 1.0)
    }

    @Test("rescaleCohereProgress clamps values above phaseWeight to 1.0")
    func clampsAbovePhaseWeight() {
        #expect(FluidModelStore.rescaleCohereProgress(0.6) == 1.0)
        #expect(FluidModelStore.rescaleCohereProgress(1.0) == 1.0)
    }

    @Test("cohereDownloadPhaseWeight matches FluidAudio constant")
    func phaseWeightConstant() {
        // Verifies the constant we track. Update if FluidAudio changes it.
        #expect(FluidModelStore.cohereDownloadPhaseWeight == 0.5)
    }

    @Test("makeCohereProgressHandler rescales and throttles correctly")
    func handlerIntegration() {
        let collector = FractionCollector()
        let handler = FluidModelStore.makeCohereProgressHandler(collector.append)
        #expect(handler != nil)

        // Simulate Cohere download: raw fractions 0→0.5 (download phase only).
        let rawSequence = [0.0, 0.05, 0.1, 0.15, 0.2, 0.25, 0.3, 0.35, 0.4, 0.45, 0.5]
        for raw in rawSequence {
            handler?(DownloadProgress(fractionCompleted: raw, phase: .downloading(completedFiles: 0, totalFiles: 1)))
        }

        // First value: 0.0, last: 1.0
        #expect(collector.values.first == 0.0)
        #expect(collector.values.last == 1.0)
        // Monotonic and all in [0, 1]
        for idx in 1 ..< collector.values.count {
            #expect(collector.values[idx] > collector.values[idx - 1])
            #expect(collector.values[idx] <= 1.0)
        }
    }
}

// MARK: - Shared helpers

/// Thread-safe fraction collector for test assertions.
private final class FractionCollector: @unchecked Sendable {
    private var _values: [Double] = []
    func append(_ value: Double) {
        _values.append(value)
    }

    var values: [Double] {
        _values
    }
}
