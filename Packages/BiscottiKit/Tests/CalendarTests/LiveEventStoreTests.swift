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

/// EventKit normally derives the occurrence date from the start for unsaved events.
private final class FixtureEvent: EKEvent {
    var originalStart: Date?
    override var occurrenceDate: Date! {
        originalStart
    }

    override var eventIdentifier: String! {
        "fixture"
    }

    override var calendarItemExternalIdentifier: String! {
        "external"
    }
}

@Test
func mapsOccurrenceDateForMissingAndMovedEvents() throws {
    let store = EKEventStore()
    // Swift exposes the EventKit factory only on EKEvent. Invoke it on the
    // subclass so the fixture is initialized with a real, unsaved calendar.
    let result = FixtureEvent.perform(#selector(EKEvent.init(eventStore:)), with: store)
    let event = try #require(result?.takeUnretainedValue() as? FixtureEvent)
    event.calendar = EKCalendar(for: .event, eventStore: store)
    event.calendar.title = "Calendar"
    event.title = "Meeting"
    let start = Date(timeIntervalSince1970: 3600)
    event.startDate = start
    event.endDate = start.addingTimeInterval(600)

    event.originalStart = nil
    let missing = try #require(LiveEventStore.mapEvent(event))
    #expect(missing.occurrenceDate == start)

    let original = start.addingTimeInterval(-600)
    event.originalStart = original
    let moved = try #require(LiveEventStore.mapEvent(event))
    #expect(moved.occurrenceDate == original)
    #expect(moved.startDate == start)
}
