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

    @Test("all catalog entries derive fluid engine")
    func allEntriesAreFluid() {
        for model in FluidModelCatalog.all {
            let method = TranscriptionMethod(id: model.id)
            #expect(method.engine == .fluid, "\(model.id) should map to .fluid")
        }
    }

    @Test("fluidCurrent is in the catalog")
    func fluidCurrentInCatalog() {
        let currentID = TranscriptionMethod.fluidCurrent.id
        let found = FluidModelCatalog.model(forMethodID: currentID)
        #expect(found != nil, "fluidCurrent must be a catalog entry")
        #expect(found?.id == currentID)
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
        // TODO: Phase 5b — record the real Cohere Nano HF revision SHA on hardware
        // and remove this exception set.
        let pendingRevisionModels: Set<String> = [TranscriptionMethod.cohereNanoV1.id]
        for model in FluidModelCatalog.all where !pendingRevisionModels.contains(model.id) {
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

    @Test("cohereNanoV1 method maps to fluid engine")
    func cohereEngineIsFluid() {
        #expect(TranscriptionMethod.cohereNanoV1.engine == .fluid)
    }

    @Test("Cohere entry has nil Parakeet-only fields")
    func cohereHasNilParakeetFields() {
        let model = FluidModelCatalog.model(forMethodID: TranscriptionMethod.cohereNanoV1.id)
        #expect(model?.asrVersion == nil)
        #expect(model?.encoderPrecision == nil)
        #expect(model?.melChunkContext == nil)
    }
}
