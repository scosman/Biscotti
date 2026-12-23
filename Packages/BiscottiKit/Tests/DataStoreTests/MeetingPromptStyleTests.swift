import DataStore
import Testing

@Suite("MeetingPromptStyle")
struct MeetingPromptStyleTests {
    @Test("rawValue stability")
    func rawValueStability() {
        #expect(MeetingPromptStyle.overlay.rawValue == "overlay")
        #expect(MeetingPromptStyle.notification.rawValue == "notification")
    }

    @Test("displayText for each case")
    func displayText() {
        #expect(MeetingPromptStyle.overlay.displayText == "On-Screen Prompt")
        #expect(MeetingPromptStyle.notification.displayText == "Notification")
    }

    @Test("init(raw:) returns correct case for known values")
    func initRawKnown() {
        #expect(MeetingPromptStyle(raw: "overlay") == .overlay)
        #expect(MeetingPromptStyle(raw: "notification") == .notification)
    }

    @Test("init(raw:) defaults to .overlay for unknown values")
    func initRawUnknown() {
        #expect(MeetingPromptStyle(raw: "bogus") == .overlay)
        #expect(MeetingPromptStyle(raw: "") == .overlay)
    }

    @Test("id is rawValue")
    func idIsRawValue() {
        for style in MeetingPromptStyle.allCases {
            #expect(style.id == style.rawValue)
        }
    }
}

@Suite("DataStore -- meeting prompt style round-trip")
struct MeetingPromptStyleRoundTripTests {
    @Test("the default is the on-screen prompt")
    func defaultIsOverlay() async throws {
        let store = try DataStore(storage: .inMemory)
        let settings = try await store.settings()
        #expect(settings.meetingPromptStyle == .overlay)
    }

    @Test("each style round-trips through the store")
    func roundTrip() async throws {
        let store = try DataStore(storage: .inMemory)
        for style in MeetingPromptStyle.allCases {
            try await store.updateSettings { settings in
                settings.meetingPromptStyle = style
            }
            let result = try await store.settings()
            #expect(result.meetingPromptStyle == style)
        }
    }

    @Test("changing another setting keeps the style")
    func otherEditsKeepStyle() async throws {
        let store = try DataStore(storage: .inMemory)
        try await store.updateSettings { $0.meetingPromptStyle = .notification }
        try await store.updateSettings { $0.monitorForMeetings = false }

        let result = try await store.settings()
        #expect(result.meetingPromptStyle == .notification)
    }
}

@Suite("DataStore -- browser tab detection setting")
struct DetectMeetingTabsRoundTripTests {
    @Test("browser tab detection is off by default")
    func defaultIsOff() async throws {
        let store = try DataStore(storage: .inMemory)
        let settings = try await store.settings()
        #expect(settings.detectMeetingTabs == false)
    }

    @Test("the setting round-trips through the store")
    func roundTrip() async throws {
        let store = try DataStore(storage: .inMemory)
        try await store.updateSettings { $0.detectMeetingTabs = true }
        #expect(try await store.settings().detectMeetingTabs == true)

        try await store.updateSettings { $0.monitorForMeetings = false }
        #expect(try await store.settings().detectMeetingTabs == true)
    }
}
