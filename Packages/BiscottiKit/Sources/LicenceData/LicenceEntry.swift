import Foundation

/// A single third-party licence entry. Each entry references a verbatim
/// licence resource file copied from the upstream source.
public struct LicenceEntry: Sendable, Identifiable {
    public let id: String
    /// Human-readable component name shown in the UI.
    public let name: String
    /// SPDX licence identifier (e.g. "MIT", "Apache-2.0") or a short
    /// label for non-SPDX terms (e.g. "Gemma Terms of Use").
    public let licence: String
    /// Copyright line, copied verbatim from the upstream file.
    public let copyright: String
    /// Canonical upstream URL (repo or model card).
    public let url: String
    /// Resource file name within this module's bundle (the verbatim
    /// upstream text). `nil` when the licence could not be fetched
    /// (the entry is listed but the text is unavailable).
    public let resourceFile: String?

    public init(
        name: String,
        licence: String,
        copyright: String,
        url: String,
        resourceFile: String?
    ) {
        id = name
        self.name = name
        self.licence = licence
        self.copyright = copyright
        self.url = url
        self.resourceFile = resourceFile
    }

    /// Loads the verbatim licence text from the resource bundle.
    /// Returns `nil` when the resource is missing or unreadable.
    public var text: String? {
        guard let resourceFile else { return nil }
        // Strip .txt extension for the resource lookup
        let baseName = resourceFile.hasSuffix(".txt")
            ? String(resourceFile.dropLast(4))
            : resourceFile
        guard let url = Bundle.module.url(
            forResource: baseName, withExtension: "txt"
        ) else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }
}
