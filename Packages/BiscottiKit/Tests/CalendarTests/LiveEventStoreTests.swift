import EventKit
import Foundation
import Testing
@testable import Calendar

@Test
func skipsEventWithoutDates() {
    let store = EKEventStore()
    let event = EKEvent(eventStore: store)
    let mapped: EKEventDTO? = LiveEventStore.mapEvent(event)
    #expect(mapped == nil)
}

@Test
func occurrenceFallsBackToStartOnlyWhenMissing() {
    let start = Date(timeIntervalSince1970: 1000)
    let original = start.addingTimeInterval(-600)
    #expect(LiveEventStore.occurrence(nil, start: start) == start)
    #expect(LiveEventStore.occurrence(original, start: start) == original)
    #expect(LiveEventStore.occurrence(nil, start: nil) == nil)
}
