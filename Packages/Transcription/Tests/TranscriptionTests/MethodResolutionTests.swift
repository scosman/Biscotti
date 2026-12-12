import Foundation
import Testing
@testable import Transcription

@Suite("Method resolution")
struct MethodResolutionTests {
    @Test("current method id is v2")
    func currentIsV2() {
        #expect(TranscriptionMethod.current.id == "v2")
        #expect(TranscriptionMethod.v2.id == "v2")
        #expect(TranscriptionMethod.v1.id == "v1")
    }

    // MARK: - RAM-aware resolution (now internal to the method resolver)

    @Test("v1 resolves to the single STT model + sequential loading at 8 GB")
    func resolvesWithSequentialLoadingAt8GB() {
        let eightGB: UInt64 = 8 * 1024 * 1024 * 1024
        let settings = MethodResolver.resolve(.v1, physicalMemory: eightGB)

        #expect(settings.sttModel == MethodResolver.sttModel)
        #expect(settings.sequentialLoading == true)
        // Non-RAM-dependent settings are fixed for v1.
        #expect(settings.sttModelRepo == MethodResolver.defaultRepo)
        #expect(settings.enableWordTimestamps == true)
        #expect(settings.detectLanguage == false)
        #expect(settings.diarizationStrategy == .subsegment)
    }

    @Test("v2 matches v1 but enables language detection")
    func v2EnablesLanguageDetection() {
        let sixteenGB: UInt64 = 16 * 1024 * 1024 * 1024
        let v1Settings = MethodResolver.resolve(.v1, physicalMemory: sixteenGB)
        let v2Settings = MethodResolver.resolve(.v2, physicalMemory: sixteenGB)

        #expect(v2Settings.sttModel == v1Settings.sttModel)
        #expect(v2Settings.sttModelRepo == v1Settings.sttModelRepo)
        #expect(v2Settings.enableWordTimestamps == v1Settings.enableWordTimestamps)
        #expect(v2Settings.diarizationStrategy == v1Settings.diarizationStrategy)
        #expect(v2Settings.sequentialLoading == v1Settings.sequentialLoading)
        #expect(v1Settings.detectLanguage == false)
        #expect(v2Settings.detectLanguage == true)
    }

    @Test("v1 resolves to the single STT model + sequential loading below 8 GB")
    func resolvesWithSequentialLoadingBelow8GB() {
        let fourGB: UInt64 = 4 * 1024 * 1024 * 1024
        let settings = MethodResolver.resolve(.v1, physicalMemory: fourGB)

        #expect(settings.sttModel == MethodResolver.sttModel)
        #expect(settings.sequentialLoading == true)
    }

    @Test("v1 resolves to the single STT model + no sequential loading at 16 GB")
    func resolvesNoSequentialLoadingAt16GB() {
        let sixteenGB: UInt64 = 16 * 1024 * 1024 * 1024
        let settings = MethodResolver.resolve(.v1, physicalMemory: sixteenGB)

        #expect(settings.sttModel == MethodResolver.sttModel)
        #expect(settings.sequentialLoading == false)
    }

    @Test("v1 resolves to the single STT model + no sequential loading above 8 GB")
    func resolvesNoSequentialLoadingAbove8GB() {
        let twelveGB: UInt64 = 12 * 1024 * 1024 * 1024
        let settings = MethodResolver.resolve(.v1, physicalMemory: twelveGB)

        #expect(settings.sttModel == MethodResolver.sttModel)
        #expect(settings.sequentialLoading == false)
    }

    @Test("unknown method id falls back to v1 behavior")
    func unknownFallsBackToV1() {
        let sixteenGB: UInt64 = 16 * 1024 * 1024 * 1024
        let settings = MethodResolver.resolve(
            TranscriptionMethod(id: "v999"), physicalMemory: sixteenGB
        )

        #expect(settings.sttModel == MethodResolver.sttModel)
        #expect(settings.diarizationStrategy == .subsegment)
    }

    // MARK: - Fluid (Parakeet + Cohere)

    @Test("parakeet-ultra-v2 resolves with parakeet engine")
    func parakeetUltraResolvesCorrectly() {
        let sixteenGB: UInt64 = 16 * 1024 * 1024 * 1024
        let settings = MethodResolver.resolve(.parakeetUltraV2, physicalMemory: sixteenGB)

        #expect(settings.engine == .parakeet)
        #expect(settings.diarizationStrategy == .subsegment)
        #expect(settings.enableWordTimestamps == true)
        #expect(settings.sequentialLoading == false)
    }

    @Test("cohere-nano-v1 resolves with cohere engine")
    func cohereNanoResolvesCorrectly() {
        let sixteenGB: UInt64 = 16 * 1024 * 1024 * 1024
        let settings = MethodResolver.resolve(.cohereNanoV1, physicalMemory: sixteenGB)

        #expect(settings.engine == .cohere)
        #expect(settings.diarizationStrategy == .subsegment)
        #expect(settings.enableWordTimestamps == true)
        #expect(settings.sequentialLoading == false)
    }

    @Test("fluid methods enable sequential loading on low RAM")
    func fluidLowRAM() {
        let eightGB: UInt64 = 8 * 1024 * 1024 * 1024
        let settings = MethodResolver.resolve(.parakeetUltraV2, physicalMemory: eightGB)

        #expect(settings.engine == .parakeet)
        #expect(settings.sequentialLoading == true)
    }
}
