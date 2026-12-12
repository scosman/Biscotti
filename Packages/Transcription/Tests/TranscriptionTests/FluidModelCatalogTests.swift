import Foundation
import Testing
@_spi(STTLab) @testable import Transcription

@Suite("FluidModelCatalog")
struct FluidModelCatalogTests {
    @Test("all catalog ids are unique")
    func idsAreUnique() {
        let ids = FluidModelCatalog.all.map(\.id)
        #expect(Set(ids).count == ids.count, "Duplicate model ids in catalog")
    }

    @Test("all catalog entries derive a Fluid engine (cohere or parakeet)")
    func allEntriesAreFluid() {
        for model in FluidModelCatalog.all {
            let method = TranscriptionMethod(id: model.id)
            #expect(method.engine.isFluid, "\(model.id) should map to a Fluid engine")
        }
    }

    @Test("parakeetUltra convenience accessor returns the catalog entry")
    func parakeetUltraInCatalog() {
        let model = FluidModelCatalog.parakeetUltra
        #expect(model.id == TranscriptionMethod.parakeetUltraV2.id)
        #expect(model.family == .parakeetTDT)
    }

    @Test("cohereNano convenience accessor returns the catalog entry")
    func cohereNanoInCatalog() {
        let model = FluidModelCatalog.cohereNano
        #expect(model.id == TranscriptionMethod.cohereNanoV1.id)
        #expect(model.family == .cohere)
    }

    @Test("revision overrides table is populated for all models")
    func revisionOverridesPopulated() {
        let overrides = FluidModelCatalog.revisionOverrides
        for model in FluidModelCatalog.all {
            #expect(overrides[model.repo] == model.revision,
                    "Missing override for \(model.repo)")
        }
    }

    @Test("language lists are non-empty for all models")
    func languageListsNonEmpty() {
        for model in FluidModelCatalog.all {
            #expect(!model.languages.isEmpty, "\(model.id) has no languages")
        }
    }

    @Test("revision SHAs are 40-char hex strings (not placeholders)")
    func revisionsAreSHAs() {
        let hexPattern = /^[0-9a-f]{40}$/
        for model in FluidModelCatalog.all {
            #expect(model.revision.wholeMatch(of: hexPattern) != nil,
                    "\(model.id) has non-SHA revision: \(model.revision)")
        }
    }

    @Test("model(forMethodID:) returns nil for unknown ids")
    func unknownMethodReturnsNil() {
        #expect(FluidModelCatalog.model(forMethodID: "nonexistent") == nil)
        #expect(FluidModelCatalog.model(forMethodID: "v1") == nil)
    }

    // MARK: - Cohere catalog entry

    @Test("cohereNanoV1 is in catalog with correct family")
    func cohereNanoV1InCatalog() {
        let model = FluidModelCatalog.model(forMethodID: TranscriptionMethod.cohereNanoV1.id)
        #expect(model != nil, "cohereNanoV1 must be in catalog")
        #expect(model?.family == .cohere)
    }

    @Test("cohereNanoV1 has 14 languages matching the model card")
    func cohereLanguages() {
        let model = FluidModelCatalog.model(forMethodID: TranscriptionMethod.cohereNanoV1.id)
        #expect(model?.languages.count == 14)
        // Spot-check a few
        let langs = model?.languages ?? []
        #expect(langs.contains("en"))
        #expect(langs.contains("ja"))
        #expect(langs.contains("zh"))
        #expect(langs.contains("ko"))
    }

    @Test("cohereNanoV1 method maps to cohere engine")
    func cohereEngineIsCohere() {
        #expect(TranscriptionMethod.cohereNanoV1.engine == .cohere)
    }

    @Test("Cohere entry has nil Parakeet-only fields")
    func cohereHasNilParakeetFields() {
        let model = FluidModelCatalog.model(forMethodID: TranscriptionMethod.cohereNanoV1.id)
        #expect(model?.asrVersion == nil)
        #expect(model?.encoderPrecision == nil)
        #expect(model?.melChunkContext == nil)
    }

    @Test("Parakeet has nil cohereTranscriptMode, Cohere Nano defaults to clean")
    func catalogDefaultTranscriptMode() {
        #expect(FluidModelCatalog.parakeetUltra.cohereTranscriptMode == nil)
        #expect(FluidModelCatalog.cohereNano.cohereTranscriptMode == "clean")
    }

    @Test("explicit verbatim override replaces catalog clean default")
    func verbatimOverrideReplacesClean() {
        let model = FluidModelCatalog.cohereNano.with(cohereTranscriptMode: "verbatim")
        #expect(model.cohereTranscriptMode == "verbatim")
    }

    @Test("catalog contains exactly two locked models")
    func catalogCountIsTwo() {
        #expect(FluidModelCatalog.all.count == 2)
    }

    @Test("deleted method ids return nil")
    func deletedIdsReturnNil() {
        #expect(FluidModelCatalog.model(forMethodID: "parakeet-ultra-v1") == nil)
        #expect(FluidModelCatalog.model(forMethodID: "parakeet-v3-v1") == nil)
    }

    // MARK: - Vocabulary boosting

    @Test("Parakeet Ultra has boosting repo, folder, and revision")
    func parakeetUltraHasBoostingFields() {
        let model = FluidModelCatalog.parakeetUltra
        #expect(model.boostingRepo == "FluidInference/parakeet-ctc-110m-coreml")
        #expect(model.boostingFolder == "parakeet-ctc-110m-coreml")
        #expect(model.boostingRevision != nil)
        #expect(model.boostingEstimatedBytes == 100_000_000)
        #expect(model.supportsVocabularyBoosting)
    }

    @Test("Cohere Nano has nil boosting fields")
    func cohereNanoHasNilBoostingFields() {
        let model = FluidModelCatalog.cohereNano
        #expect(model.boostingRepo == nil)
        #expect(model.boostingFolder == nil)
        #expect(model.boostingRevision == nil)
        #expect(model.boostingEstimatedBytes == 0)
        #expect(!model.supportsVocabularyBoosting)
    }

    @Test("revisionOverrides includes boosting repos")
    func revisionOverridesIncludeBoostingRepos() {
        let overrides = FluidModelCatalog.revisionOverrides
        let model = FluidModelCatalog.parakeetUltra
        #expect(overrides[model.repo] == model.revision)
        if let boostRepo = model.boostingRepo,
           let boostRev = model.boostingRevision
        {
            #expect(overrides[boostRepo] == boostRev)
        }
    }

    @Test("Parakeet boosting revision is a valid SHA format")
    func boostingRevisionShaFormat() {
        let model = FluidModelCatalog.parakeetUltra
        if let rev = model.boostingRevision {
            #expect(rev.count == 40, "boosting revision should be a 40-char SHA")
            let allHex = rev.allSatisfy(\.isHexDigit)
            #expect(allHex)
        }
    }
}
