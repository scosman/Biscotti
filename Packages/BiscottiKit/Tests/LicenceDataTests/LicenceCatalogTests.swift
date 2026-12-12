import Testing
@testable import LicenceData

@Suite("LicenceCatalog")
struct LicenceCatalogTests {
    @Test("catalog is not empty")
    func catalogNotEmpty() {
        #expect(!LicenceCatalog.entries.isEmpty)
    }

    @Test("every entry has a non-empty name")
    func namesNonEmpty() {
        for entry in LicenceCatalog.entries {
            #expect(!entry.name.isEmpty, "Entry \(entry.id) has empty name")
        }
    }

    @Test("every entry has a non-empty licence identifier")
    func licencesNonEmpty() {
        for entry in LicenceCatalog.entries {
            #expect(!entry.licence.isEmpty, "Entry \(entry.id) has empty licence")
        }
    }

    @Test("every entry has a non-empty URL")
    func urlsNonEmpty() {
        for entry in LicenceCatalog.entries {
            #expect(!entry.url.isEmpty, "Entry \(entry.id) has empty URL")
        }
    }

    @Test("no duplicate ids")
    func uniqueIDs() {
        let ids = LicenceCatalog.entries.map(\.id)
        let uniqueIDs = Set(ids)
        #expect(
            ids.count == uniqueIDs.count,
            "Duplicate ids: \(ids.count) entries, \(uniqueIDs.count) unique"
        )
    }

    @Test("every entry has a resource file")
    func allEntriesHaveResource() {
        for entry in LicenceCatalog.entries {
            #expect(
                entry.resourceFile != nil,
                "Entry \(entry.id) has no resource file"
            )
        }
    }

    @Test("every entry has loadable non-empty text")
    func allEntriesLoadText() {
        for entry in LicenceCatalog.entries {
            let text = entry.text
            #expect(
                text != nil,
                "Entry \(entry.id) resource \(entry.resourceFile ?? "nil") not loadable"
            )
            if let text {
                #expect(
                    !text.isEmpty,
                    "Entry \(entry.id) has empty licence text"
                )
            }
        }
    }

    @Test("entry count matches expected total (21)")
    func entryCountMatchesExpected() {
        #expect(LicenceCatalog.entries.count == 21)
    }

    @Test("every referenced resource file resolves to loadable text")
    func allResourceFilesResolve() {
        for entry in LicenceCatalog.entries {
            guard let file = entry.resourceFile else { continue }
            let loaded = entry.text
            #expect(
                loaded != nil,
                "Resource \(file) for \(entry.id) not loadable"
            )
        }
    }
}
