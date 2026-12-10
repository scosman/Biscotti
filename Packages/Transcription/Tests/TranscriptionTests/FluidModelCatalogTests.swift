import Foundation
import Testing
@testable import Transcription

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

    @Test("catalog contains exactly two locked models")
    func catalogCountIsTwo() {
        #expect(FluidModelCatalog.all.count == 2)
    }

    @Test("deleted method ids return nil")
    func deletedIdsReturnNil() {
        #expect(FluidModelCatalog.model(forMethodID: "parakeet-ultra-v1") == nil)
        #expect(FluidModelCatalog.model(forMethodID: "parakeet-v3-v1") == nil)
    }
}
