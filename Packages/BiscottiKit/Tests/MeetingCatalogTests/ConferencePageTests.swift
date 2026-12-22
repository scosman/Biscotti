import Foundation
import MeetingCatalog
import Testing

@Suite("BundledMeetingCatalog — conference pages")
struct ConferencePageTests {
    private let catalog = BundledMeetingCatalog()

    @Test("An address that is a conference link is a conference page", arguments: [
        "https://meet.google.com/abc-defg-hij",
        "https://meet.google.com/abc-defg-hij?authuser=0",
        "HTTPS://Meet.Google.com/abc-defg-hij",
        "https://zoom.us/j/123456789",
        "https://us02web.zoom.us/j/123456789?pwd=abc",
        "https://company.zoomgov.com/j/123456789",
        "https://teams.microsoft.com/l/meetup-join/abc"
    ])
    func conferencePage(address: String) {
        #expect(catalog.isConferencePage(address: address))
    }

    @Test("A conference link inside another address is not a conference page", arguments: [
        "https://www.google.com/search?q=https://meet.google.com/abc-defg-hij",
        "https://example.com/?next=https://zoom.us/j/123456789",
        "https://example.com/#https://meet.google.com/abc-defg-hij",
        "view-source:https://meet.google.com/abc-defg-hij",
        "https://meet.google.com/",
        "https://example.com/"
    ])
    func embeddedLink(address: String) {
        #expect(!catalog.isConferencePage(address: address))
    }

    @Test("A page is recognised even when its query carries another platform's link")
    func pageWithForeignLinkInQuery() {
        #expect(catalog.isConferencePage(
            address: "https://meet.google.com/abc-defg-hij?next=https://zoom.us/j/123456789"
        ))
    }

    @Test("Look-alike Zoom hosts are not Zoom", arguments: [
        "https://notzoom.us/j/123456789",
        "https://evil-zoom.us/j/123456789",
        "https://notzoomgov.com/j/123456789"
    ])
    func lookAlikeHost(address: String) {
        #expect(!catalog.isConferencePage(address: address))
        #expect(catalog.conferenceMatch(inURL: nil, location: address, notes: nil) == nil)
    }

    @Test("Zoom subdomains still match in calendar text")
    func zoomSubdomainInText() {
        let match = catalog.conferenceMatch(
            inURL: nil, location: nil, notes: "Join: https://acme.zoom.us/j/987654321 see you"
        )
        #expect(match?.platform == "Zoom")
        #expect(match?.url.absoluteString == "https://acme.zoom.us/j/987654321")
    }
}

/// A catalog that only implements the requirements, to exercise the
/// protocol's default `isConferencePage`.
private struct TextOnlyCatalog: MeetingCatalog {
    func displayName(forBundleID _: String) -> String? {
        nil
    }

    func isMeetingApp(bundleID _: String) -> Bool {
        false
    }

    func parentBundleID(forHelperBundleID _: String) -> String? {
        nil
    }

    func conferenceMatch(
        inURL _: URL?, location: String?, notes _: String?
    ) -> (platform: String, url: URL)? {
        guard let location, let range = location.range(of: "https://meet.example/room"),
              let url = URL(string: String(location[range]))
        else { return nil }
        return ("Example", url)
    }
}

@Suite("MeetingCatalog — default conference page check")
struct DefaultConferencePageTests {
    @Test("The default accepts a link only at the start of the address")
    func defaultIsPrefixBased() {
        let catalog = TextOnlyCatalog()
        #expect(catalog.isConferencePage(address: "https://meet.example/room?x=1"))
        #expect(!catalog.isConferencePage(address: "https://other.example/?u=https://meet.example/room"))
        #expect(!catalog.isConferencePage(address: "https://other.example/"))
    }
}
