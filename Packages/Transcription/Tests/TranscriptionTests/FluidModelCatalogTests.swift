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
}
