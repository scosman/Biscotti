import MeetingCatalog
import Testing

@Suite("BundledMeetingCatalog — browsers")
struct BrowserCatalogTests {
    private let catalog = BundledMeetingCatalog()

    @Test("Major browsers are meeting hosts", arguments: [
        ("com.apple.Safari", "Safari"),
        ("com.google.Chrome", "Google Chrome"),
        ("company.thebrowser.Browser", "Arc Browser"),
        ("com.brave.Browser", "Brave"),
        ("com.microsoft.edgemac", "Microsoft Edge"),
        ("com.vivaldi.Vivaldi", "Vivaldi"),
        ("com.operasoftware.Opera", "Opera"),
        ("org.chromium.Chromium", "Chromium"),
        ("ai.perplexity.comet", "Comet"),
        ("org.mozilla.firefox", "Firefox")
    ])
    func browserIsMeetingApp(bundleID: String, name: String) {
        #expect(catalog.isMeetingApp(bundleID: bundleID))
        #expect(catalog.displayName(forBundleID: bundleID) == name)
        #expect(catalog.parentBundleID(forHelperBundleID: bundleID) == nil)
    }

    @Test("A Chromium browser's audio helper resolves to the browser", arguments: [
        ("com.google.Chrome.helper", "com.google.Chrome", "Google Chrome"),
        ("company.thebrowser.Browser.helper", "company.thebrowser.Browser", "Arc Browser"),
        ("company.thebrowser.browser.helper", "company.thebrowser.Browser", "Arc Browser"),
        ("com.brave.Browser.helper", "com.brave.Browser", "Brave"),
        ("com.microsoft.edgemac.helper", "com.microsoft.edgemac", "Microsoft Edge"),
        ("com.vivaldi.Vivaldi.helper", "com.vivaldi.Vivaldi", "Vivaldi"),
        ("com.operasoftware.Opera.helper", "com.operasoftware.Opera", "Opera"),
        ("org.chromium.Chromium.helper", "org.chromium.Chromium", "Chromium"),
        ("ai.perplexity.comet.helper", "ai.perplexity.comet", "Comet")
    ])
    func helperResolvesToBrowser(helperID: String, parentID: String, name: String) {
        #expect(catalog.isMeetingApp(bundleID: helperID))
        #expect(catalog.parentBundleID(forHelperBundleID: helperID) == parentID)
        #expect(catalog.displayName(forBundleID: helperID) == name)
    }

    @Test("Renderer helpers are not meeting apps")
    func rendererHelperIgnored() {
        #expect(!catalog.isMeetingApp(bundleID: "com.google.Chrome.helper.renderer"))
    }
}
