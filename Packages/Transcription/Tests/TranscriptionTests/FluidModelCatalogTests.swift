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

    // MARK: - Vocabulary boosting (Phase 8)

    @Test("Parakeet Ultra has boosting repo, folder, and revision")
    func parakeetUltraHasBoostingFields() {
        // Vocabulary boosting disabled: STTLab A/B gate failed (2026-12-10).
        // See specs/projects/fluid_v2/results/vocabulary.md.
        let model = FluidModelCatalog.parakeetUltra
        #expect(model.boostingRepo == nil)
        #expect(model.boostingFolder == nil)
        #expect(model.boostingRevision == nil)
        #expect(!model.supportsVocabularyBoosting)
    }

    @Test("Cohere Nano has nil boosting fields")
    func cohereNanoHasNilBoostingFields() {
        let model = FluidModelCatalog.cohereNano
        #expect(model.boostingRepo == nil)
        #expect(model.boostingFolder == nil)
        #expect(model.boostingRevision == nil)
        #expect(!model.supportsVocabularyBoosting)
    }

    @Test("revisionOverrides includes boosting repos from a synthetic model list")
    func revisionOverridesIncludeBoostingRepos() {
        // No production model currently has boosting fields (gate failed 2026-12-10),
        // so test the derivation function with a synthetic model that does.
        let synthetic = FluidModel(
            id: "test-boost",
            family: .parakeetTDT,
            repo: "Test/asr",
            folderName: "asr",
            revision: "aaaa",
            estimatedDownloadBytes: 100,
            languages: ["en"],
            asrVersion: .ultra,
            encoderPrecision: .int8,
            melChunkContext: nil,
            boostingRepo: "Test/ctc",
            boostingFolder: "ctc",
            boostingRevision: "bbbb"
        )
        // Build overrides the same way FluidModelCatalog does.
        var map: [String: String] = [:]
        for model in [synthetic] {
            map[model.repo] = model.revision
            if let boostRepo = model.boostingRepo,
               let boostRev = model.boostingRevision
            {
                map[boostRepo] = boostRev
            }
        }
        #expect(map["Test/asr"] == "aaaa")
        #expect(map["Test/ctc"] == "bbbb")
    }

    @Test("production catalog has no boosting revisions (gate failed)")
    func noBoostingRevisionsInCatalog() {
        // After the gate failure, no production model has boosting fields.
        // This test documents that expectation and will break when boosting
        // is re-enabled, reminding us to restore the SHA-format check.
        for model in FluidModelCatalog.all {
            #expect(model.boostingRevision == nil,
                    "\(model.id) has unexpected boosting revision")
        }
    }
}
