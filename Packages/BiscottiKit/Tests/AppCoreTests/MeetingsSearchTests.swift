import BiscottiTestSupport
import DataStore
import Foundation
import Testing
@testable import AppCore

// MARK: - Helpers

/// Polls a condition until true, up to 2 seconds.
private func pollUntil(
    _ condition: @MainActor () -> Bool
) async throws {
    for _ in 0 ..< 40 {
        try await Task.sleep(for: .milliseconds(50))
        if await condition() { return }
    }
}

/// Polls a transient condition by yielding instead of sleeping, so
/// short-lived states (e.g. the spinner flag while a search is mid
/// actor-hop) are observed without 50ms sleep granularity missing them.
private func pollUntilTransient(
    _ condition: @MainActor () -> Bool
) async throws {
    for _ in 0 ..< 10000 {
        if await condition() { return }
        await Task.yield()
    }
    Issue.record("Transient condition never observed")
}

// MARK: - neighborID table tests

@Suite("AppCore -- neighborID")
struct NeighborIDTests {
    @Test("element after target (next/older)")
    @MainActor
    func elementAfterTarget() {
        let id1 = UUID()
        let id2 = UUID()
        let id3 = UUID()
        let result = AppCore.neighborID(in: [id1, id2, id3], removing: id2)
        #expect(result == id3)
    }

    @Test("target is last: returns element before (newer)")
    @MainActor
    func targetIsLast() {
        let id1 = UUID()
        let id2 = UUID()
        let id3 = UUID()
        let result = AppCore.neighborID(in: [id1, id2, id3], removing: id3)
        #expect(result == id2)
    }

    @Test("target is only element: returns nil")
    @MainActor
    func targetIsOnly() {
        let id1 = UUID()
        let result = AppCore.neighborID(in: [id1], removing: id1)
        #expect(result == nil)
    }

    @Test("target not found: returns nil")
    @MainActor
    func targetNotFound() {
        let id1 = UUID()
        let id2 = UUID()
        let result = AppCore.neighborID(in: [id1], removing: id2)
        #expect(result == nil)
    }

    @Test("empty list: returns nil")
    @MainActor
    func emptyList() {
        let result = AppCore.neighborID(in: [], removing: UUID())
        #expect(result == nil)
    }

    @Test("target is first of two: returns second")
    @MainActor
    func targetIsFirstOfTwo() {
        let id1 = UUID()
        let id2 = UUID()
        let result = AppCore.neighborID(in: [id1, id2], removing: id1)
        #expect(result == id2)
    }

    @Test("target is second of two: returns first")
    @MainActor
    func targetIsSecondOfTwo() {
        let id1 = UUID()
        let id2 = UUID()
        let result = AppCore.neighborID(in: [id1, id2], removing: id2)
        #expect(result == id1)
    }
}

// MARK: - batchNeighborID table tests

@Suite("AppCore -- batchNeighborID")
struct BatchNeighborIDTests {
    @Test("contiguous range removal: selects element after range")
    @MainActor
    func contiguousRangeAfter() {
        let ids = (0 ..< 5).map { _ in UUID() }
        // Remove indices 1, 2 (contiguous) → nearest after = ids[3]
        let result = AppCore.batchNeighborID(
            in: ids, removing: [ids[1], ids[2]]
        )
        #expect(result == ids[3])
    }

    @Test("contiguous range at end: selects element before range")
    @MainActor
    func contiguousRangeAtEnd() {
        let ids = (0 ..< 4).map { _ in UUID() }
        // Remove last two → nearest before = ids[1]
        let result = AppCore.batchNeighborID(
            in: ids, removing: [ids[2], ids[3]]
        )
        #expect(result == ids[1])
    }

    @Test("non-contiguous removal: finds survivor in gap")
    @MainActor
    func nonContiguousGap() {
        let ids = (0 ..< 3).map { _ in UUID() }
        // ordered = [C, B, A], remove {C, A} → B at index 1 survives
        let result = AppCore.batchNeighborID(
            in: ids, removing: [ids[0], ids[2]]
        )
        #expect(result == ids[1])
    }

    @Test("remove all: returns nil")
    @MainActor
    func removeAll() {
        let ids = (0 ..< 3).map { _ in UUID() }
        let result = AppCore.batchNeighborID(
            in: ids, removing: Set(ids)
        )
        #expect(result == nil)
    }

    @Test("remove none (empty set): returns nil")
    @MainActor
    func removeNone() {
        let ids = (0 ..< 3).map { _ in UUID() }
        let result = AppCore.batchNeighborID(
            in: ids, removing: []
        )
        #expect(result == nil)
    }

    @Test("single removal: selects element after")
    @MainActor
    func singleRemoval() {
        let ids = (0 ..< 3).map { _ in UUID() }
        let result = AppCore.batchNeighborID(
            in: ids, removing: [ids[1]]
        )
        #expect(result == ids[2])
    }

    @Test("remove first element: selects second")
    @MainActor
    func removeFirst() {
        let ids = (0 ..< 3).map { _ in UUID() }
        let result = AppCore.batchNeighborID(
            in: ids, removing: [ids[0]]
        )
        #expect(result == ids[1])
    }

    @Test("remove last element: selects second-to-last")
    @MainActor
    func removeLast() {
        let ids = (0 ..< 3).map { _ in UUID() }
        let result = AppCore.batchNeighborID(
            in: ids, removing: [ids[2]]
        )
        // No element after → falls back to nearest before
        #expect(result == ids[1])
    }

    @Test("remove only element: returns nil")
    @MainActor
    func removeOnly() {
        let sole = UUID()
        let result = AppCore.batchNeighborID(
            in: [sole], removing: [sole]
        )
        #expect(result == nil)
    }

    @Test("non-contiguous with multiple gaps: finds nearest after last removed")
    @MainActor
    func nonContiguousMultipleGaps() {
        // [A, B, C, D, E] — remove {A, C, E} (indices 0, 2, 4)
        // After last removed (4): nothing. Before first removed (0): nothing.
        // Fallback finds B (index 1) or D (index 3) — first in order is B.
        let ids = (0 ..< 5).map { _ in UUID() }
        let result = AppCore.batchNeighborID(
            in: ids, removing: [ids[0], ids[2], ids[4]]
        )
        #expect(result == ids[1])
    }

    @Test("IDs not in ordered list are ignored")
    @MainActor
    func unknownIDsIgnored() {
        let ids = (0 ..< 3).map { _ in UUID() }
        let stranger = UUID()
        // Removing a stranger → removedIndices is empty → nil
        let result = AppCore.batchNeighborID(
            in: ids, removing: [stranger]
        )
        #expect(result == nil)
    }
}

// MARK: - Debounced search via FakeScheduler

@Suite("AppCore -- setMeetingsQuery with FakeScheduler")
struct MeetingsSearchDebouncedTests {
    @Test("search fires after 50ms debounce")
    @MainActor
    func debouncedSearchFiresAfterDelay() async throws {
        let fix = try makeCoreFixture(
            useFakeScheduler: true,
            testName: "MeetingsSearch"
        )
        defer { fix.cleanup() }

        guard let fakeScheduler = fix.fakeScheduler else {
            Issue.record("Expected FakeScheduler")
            return
        }

        _ = try await fix.store.createMeeting(title: "Budget review")
        await fix.core.reloadSummaries()

        fix.core.setMeetingsQuery("Budget")

        // Before debounce fires: searching should be true, no results
        #expect(fix.core.isSearchingMeetings == true)
        #expect(fix.core.meetingsResults.isEmpty)

        // Yield to let the search task register its sleep on FakeScheduler
        try await pollUntil { fakeScheduler.pendingCount > 0 }

        // Advance past the 50ms debounce (spinner grace of 150ms not
        // yet reached -- its sleep stays pending)
        fakeScheduler.advance(by: .milliseconds(50))
        // Poll until the search completes (store query is an async actor hop)
        try await pollUntil { fix.core.isSearchingMeetings == false }

        // Results should be populated
        #expect(fix.core.isSearchingMeetings == false)
        #expect(fix.core.meetingsResults.count == 1)
        #expect(fix.core.meetingsResults.first?.title == "Budget review")

        // Drain the still-parked spinner sleep
        fakeScheduler.cancelAll()
    }

    @Test("rapid-fire queries cancel prior debounces")
    @MainActor
    func rapidFireCancelsPrior() async throws {
        let fix = try makeCoreFixture(
            useFakeScheduler: true,
            testName: "MeetingsSearch"
        )
        defer { fix.cleanup() }

        guard let fakeScheduler = fix.fakeScheduler else {
            Issue.record("Expected FakeScheduler")
            return
        }

        _ = try await fix.store.createMeeting(title: "Alpha Meeting")
        _ = try await fix.store.createMeeting(title: "Beta Meeting")
        await fix.core.reloadSummaries()

        // Rapid-fire queries
        fix.core.setMeetingsQuery("Alp")
        fix.core.setMeetingsQuery("Alpha")

        // Yield to let the search task register its sleep
        try await pollUntil { fakeScheduler.pendingCount > 0 }

        // Only the last query should execute after debounce. 300ms
        // clears every pending sleep (both queries' debounce + spinner).
        fakeScheduler.advance(by: .milliseconds(300))
        try await pollUntil { fix.core.isSearchingMeetings == false }

        #expect(fix.core.meetingsQuery == "Alpha")
        #expect(fix.core.meetingsResults.count == 1)
        #expect(fix.core.meetingsResults.first?.title == "Alpha Meeting")
        #expect(fix.core.showsMeetingsSearchSpinner == false)
    }

    @Test("empty query clears results synchronously (no debounce)")
    @MainActor
    func emptyQueryClearsSynchronously() async throws {
        let fix = try makeCoreFixture(
            useFakeScheduler: true,
            testName: "MeetingsSearch"
        )
        defer { fix.cleanup() }

        guard let fakeScheduler = fix.fakeScheduler else {
            Issue.record("Expected FakeScheduler")
            return
        }

        _ = try await fix.store.createMeeting(title: "Test")
        await fix.core.reloadSummaries()

        // Run a search first
        fix.core.setMeetingsQuery("Test")
        try await pollUntil { fakeScheduler.pendingCount > 0 }
        fakeScheduler.advance(by: .milliseconds(300))
        try await pollUntil { !fix.core.meetingsResults.isEmpty }
        #expect(fix.core.meetingsResults.count == 1)

        // Clear with empty query
        fix.core.setMeetingsQuery("")
        // Should clear immediately, no debounce needed
        #expect(fix.core.meetingsResults.isEmpty)
        #expect(fix.core.isSearchingMeetings == false)
        #expect(fix.core.showsMeetingsSearchSpinner == false)
        #expect(fix.core.meetingsQuery == "")

        // Armed case: a fresh query's sleeps are pending when the empty
        // query lands -- the clear must reset the flags synchronously
        fix.core.setMeetingsQuery("Test")
        try await pollUntil { fakeScheduler.pendingCount == 2 }
        fix.core.setMeetingsQuery("")
        #expect(fix.core.meetingsResults.isEmpty)
        #expect(fix.core.isSearchingMeetings == false)
        #expect(fix.core.showsMeetingsSearchSpinner == false)

        // Drain the parked sleeps from the cancelled query
        fakeScheduler.cancelAll()
    }
}

// MARK: - Spinner grace window via FakeScheduler

@Suite("AppCore -- meetings search spinner grace window")
struct MeetingsSearchSpinnerTests {
    @Test("both debounce and spinner sleeps are scheduled; spinner deadline is later")
    @MainActor
    func schedulesTwoSleepsSpinnerLater() async throws {
        let fix = try makeCoreFixture(
            useFakeScheduler: true,
            testName: "MeetingsSpinner"
        )
        defer { fix.cleanup() }

        guard let fakeScheduler = fix.fakeScheduler else {
            Issue.record("Expected FakeScheduler")
            return
        }

        fix.core.setMeetingsQuery("anything")

        // Debounce sleep (50ms) + spinner grace sleep (150ms)
        try await pollUntil { fakeScheduler.pendingCount == 2 }

        // Just before the debounce deadline: neither has fired
        fakeScheduler.advance(by: .milliseconds(49))
        #expect(fakeScheduler.pendingCount == 2)

        // At the debounce deadline: search fires, spinner still pending
        fakeScheduler.advance(by: .milliseconds(1))
        #expect(fakeScheduler.pendingCount == 1)

        // Drain the still-parked spinner sleep
        fakeScheduler.cancelAll()
    }

    @Test("spinner stays hidden when the search finishes within the grace window")
    @MainActor
    func fastSearchNeverShowsSpinner() async throws {
        let fix = try makeCoreFixture(
            useFakeScheduler: true,
            testName: "MeetingsSpinner"
        )
        defer { fix.cleanup() }

        guard let fakeScheduler = fix.fakeScheduler else {
            Issue.record("Expected FakeScheduler")
            return
        }

        _ = try await fix.store.createMeeting(title: "Budget review")
        await fix.core.reloadSummaries()

        fix.core.setMeetingsQuery("Budget")
        try await pollUntil { fakeScheduler.pendingCount == 2 }

        // Advance to t+100ms: the 50ms debounce fires, the 150ms spinner
        // grace has NOT elapsed. The in-memory search completes well
        // inside the remaining grace.
        fakeScheduler.advance(by: .milliseconds(100))
        try await pollUntil { fix.core.isSearchingMeetings == false }
        #expect(fix.core.meetingsResults.count == 1)
        #expect(fix.core.showsMeetingsSearchSpinner == false)

        // Fire the (long-cancelled) spinner sleep: it must be a no-op.
        fakeScheduler.advance(by: .milliseconds(200))
        try await pollUntil { fakeScheduler.pendingCount == 0 }
        #expect(fix.core.showsMeetingsSearchSpinner == false)
    }

    @Test("spinner appears when the search outlasts the grace window, then clears")
    @MainActor
    func slowSearchShowsSpinnerThenClears() async throws {
        let fix = try makeCoreFixture(
            useFakeScheduler: true,
            testName: "MeetingsSpinner"
        )
        defer { fix.cleanup() }

        guard let fakeScheduler = fix.fakeScheduler else {
            Issue.record("Expected FakeScheduler")
            return
        }

        _ = try await fix.store.createMeeting(title: "Budget review")
        await fix.core.reloadSummaries()

        fix.core.setMeetingsQuery("Budget")
        try await pollUntil { fakeScheduler.pendingCount == 2 }

        // One advance past both deadlines: the spinner task is enqueued
        // ahead of the search task, and the search task must suspend on
        // the DataStore actor hop -- so the spinner flag becomes true
        // while the search is still in flight.
        fakeScheduler.advance(by: .milliseconds(200))
        try await pollUntilTransient { fix.core.showsMeetingsSearchSpinner }

        // The search then completes and clears the spinner
        try await pollUntil { fix.core.isSearchingMeetings == false }
        #expect(fix.core.meetingsResults.count == 1)
        #expect(fix.core.showsMeetingsSearchSpinner == false)
    }

    @Test("re-query during the grace window resets the spinner state")
    @MainActor
    func rapidRequeryDuringGraceResetsSpinner() async throws {
        let fix = try makeCoreFixture(
            useFakeScheduler: true,
            testName: "MeetingsSpinner"
        )
        defer { fix.cleanup() }

        guard let fakeScheduler = fix.fakeScheduler else {
            Issue.record("Expected FakeScheduler")
            return
        }

        _ = try await fix.store.createMeeting(title: "Alpha Meeting")
        await fix.core.reloadSummaries()

        fix.core.setMeetingsQuery("Alp")
        try await pollUntil { fakeScheduler.pendingCount == 2 }

        // Second query before any deadline fires: cancels the first
        // search (its two sleeps stay parked but their tasks cancelled)
        fix.core.setMeetingsQuery("Alpha")
        #expect(fix.core.showsMeetingsSearchSpinner == false)
        #expect(fix.core.isSearchingMeetings == true)

        // Wait for the second query's sleeps to register (2 new + the
        // first query's 2 still-parked cancelled entries)
        try await pollUntil { fakeScheduler.pendingCount == 4 }

        // Fire everything: cancelled tasks must no-op; only "Alpha" runs
        fakeScheduler.advance(by: .milliseconds(300))
        try await pollUntil { fix.core.isSearchingMeetings == false }

        #expect(fix.core.meetingsResults.count == 1)
        #expect(fix.core.meetingsResults.first?.title == "Alpha Meeting")
        #expect(fix.core.showsMeetingsSearchSpinner == false)
    }
}

// MARK: - autoSelectTopResult

@Suite("AppCore -- autoSelectTopResult")
struct AutoSelectTopResultTests {
    @Test("search auto-selects top result when no current selection matches")
    @MainActor
    func autoSelectsTopResult() async throws {
        let fix = try makeCoreFixture(
            useFakeScheduler: true,
            testName: "MeetingsSearch"
        )
        defer { fix.cleanup() }

        guard let fakeScheduler = fix.fakeScheduler else {
            Issue.record("Expected FakeScheduler")
            return
        }

        let id1 = try await fix.store.createMeeting(title: "Alpha")
        _ = try await fix.store.createMeeting(title: "Beta")
        await fix.core.reloadSummaries()

        // No selection set
        fix.core.setMeetingsQuery("Alpha")
        try await pollUntil { fakeScheduler.pendingCount > 0 }
        fakeScheduler.advance(by: .milliseconds(300))
        try await pollUntil { fix.core.isSearchingMeetings == false }

        // Should auto-select the top result (Alpha)
        #expect(fix.core.meetingsResults.count == 1)
        #expect(fix.core.meetingsSelection == [id1])
    }

    @Test("search always selects top result even when prior selection survives")
    @MainActor
    func searchAlwaysSelectsTopResult() async throws {
        let fix = try makeCoreFixture(
            useFakeScheduler: true,
            testName: "MeetingsSearch"
        )
        defer { fix.cleanup() }

        guard let fakeScheduler = fix.fakeScheduler else {
            Issue.record("Expected FakeScheduler")
            return
        }

        _ = try await fix.store.createMeeting(title: "Alpha One")
        try await Task.sleep(for: .milliseconds(10))
        let id2 = try await fix.store.createMeeting(title: "Alpha Two")
        await fix.core.reloadSummaries()

        // Pre-select id2 (not the top result for "Alpha")
        fix.core.selectFromList([id2])
        #expect(fix.core.meetingsSelection == [id2])

        // Search for "Alpha" -- both match; selection should jump to the
        // top result, NOT stick to id2.
        fix.core.setMeetingsQuery("Alpha")
        try await pollUntil { fakeScheduler.pendingCount > 0 }
        fakeScheduler.advance(by: .milliseconds(300))
        try await pollUntil { fix.core.isSearchingMeetings == false }

        #expect(fix.core.meetingsResults.count == 2)
        let topResultID = fix.core.meetingsResults.first?.id
        #expect(fix.core.meetingsSelection == Set([topResultID].compactMap(\.self)))
    }

    @Test("search results change moves selection to new top result")
    @MainActor
    func searchResultsChangeSelectsNewTop() async throws {
        let fix = try makeCoreFixture(
            useFakeScheduler: true,
            testName: "MeetingsSearch"
        )
        defer { fix.cleanup() }

        guard let fakeScheduler = fix.fakeScheduler else {
            Issue.record("Expected FakeScheduler")
            return
        }

        let id1 = try await fix.store.createMeeting(title: "Alpha One")
        try await Task.sleep(for: .milliseconds(10))
        _ = try await fix.store.createMeeting(title: "Alpha Two")
        try await Task.sleep(for: .milliseconds(10))
        _ = try await fix.store.createMeeting(title: "Beta Only")
        await fix.core.reloadSummaries()

        // First search: "Alpha" matches two meetings
        fix.core.setMeetingsQuery("Alpha")
        try await pollUntil { fakeScheduler.pendingCount > 0 }
        fakeScheduler.advance(by: .milliseconds(300))
        try await pollUntil { fix.core.isSearchingMeetings == false }

        #expect(fix.core.meetingsResults.count == 2)
        let firstTopID = fix.core.meetingsResults.first?.id
        #expect(fix.core.meetingsSelection == Set([firstTopID].compactMap(\.self)))

        // Refine search: "One" matches only id1; selection moves to new top
        fix.core.setMeetingsQuery("One")
        try await pollUntil { fakeScheduler.pendingCount > 0 }
        fakeScheduler.advance(by: .milliseconds(300))
        try await pollUntil { fix.core.isSearchingMeetings == false }

        #expect(fix.core.meetingsResults.count == 1)
        #expect(fix.core.meetingsSelection == [id1])
    }

    @Test("search with no results sets selection to nil")
    @MainActor
    func noResultsSetsNilSelection() async throws {
        let fix = try makeCoreFixture(
            useFakeScheduler: true,
            testName: "MeetingsSearch"
        )
        defer { fix.cleanup() }

        guard let fakeScheduler = fix.fakeScheduler else {
            Issue.record("Expected FakeScheduler")
            return
        }

        _ = try await fix.store.createMeeting(title: "Alpha")
        await fix.core.reloadSummaries()

        fix.core.setMeetingsQuery("nonexistent")
        try await pollUntil { fakeScheduler.pendingCount > 0 }
        fakeScheduler.advance(by: .milliseconds(300))
        try await pollUntil { fix.core.isSearchingMeetings == false }

        #expect(fix.core.meetingsResults.isEmpty)
        #expect(fix.core.meetingsSelection.isEmpty)
    }
}

// MARK: - Delete-select-next

@Suite("AppCore -- delete selects neighbor")
struct DeleteSelectNeighborTests {
    @Test("delete in browse mode selects next meeting")
    @MainActor
    func deleteSelectsNextInBrowseMode() async throws {
        let fix = try makeCoreFixture(testName: "DeleteSelect")
        defer { fix.cleanup() }

        // Create meetings in order: A (oldest), B, C (newest)
        let idA = try await fix.store.createMeeting(title: "Meeting A")
        try await Task.sleep(for: .milliseconds(10))
        let idB = try await fix.store.createMeeting(title: "Meeting B")
        try await Task.sleep(for: .milliseconds(10))
        let idC = try await fix.store.createMeeting(title: "Meeting C")
        await fix.core.reloadSummaries()

        // Summaries are newest-first: [C, B, A]
        #expect(fix.core.summaries.map(\.id) == [idC, idB, idA])

        // Select B, then show the list (neighbor selection is list mode)
        fix.core.select(idB)
        fix.core.showMeetings()
        #expect(fix.core.meetingsSelection == [idB])

        // Delete B -> should select the NEXT element (A, since B is at index 1)
        await fix.core.deleteMeeting(meetingID: idB)

        #expect(fix.core.route == .meetings)
        #expect(fix.core.meetingsSelection == [idA])
    }

    @Test("delete last meeting in browse mode selects previous")
    @MainActor
    func deleteLastSelectsPreviousInBrowseMode() async throws {
        let fix = try makeCoreFixture(testName: "DeleteSelect")
        defer { fix.cleanup() }

        let idA = try await fix.store.createMeeting(title: "Meeting A")
        try await Task.sleep(for: .milliseconds(10))
        let idB = try await fix.store.createMeeting(title: "Meeting B")
        await fix.core.reloadSummaries()

        // Summaries: [B, A]. Select A (last in the list).
        fix.core.select(idA)
        fix.core.showMeetings()

        // Delete A -> should select B (the one before)
        await fix.core.deleteMeeting(meetingID: idA)

        #expect(fix.core.meetingsSelection == [idB])
    }

    @Test("delete only meeting sets selection to nil")
    @MainActor
    func deleteOnlyMeetingSetsNil() async throws {
        let fix = try makeCoreFixture(testName: "DeleteSelect")
        defer { fix.cleanup() }

        let id = try await fix.store.createMeeting(title: "Sole Meeting")
        await fix.core.reloadSummaries()

        fix.core.select(id)
        fix.core.showMeetings()
        await fix.core.deleteMeeting(meetingID: id)

        #expect(fix.core.meetingsSelection.isEmpty)
        #expect(fix.core.route == .meetings)
    }

    @Test("delete with the list hidden goes Home, no neighbor")
    @MainActor
    func deleteFullWidthGoesHome() async throws {
        let fix = try makeCoreFixture(testName: "DeleteSelect")
        defer { fix.cleanup() }

        let idA = try await fix.store.createMeeting(title: "Meeting A")
        try await Task.sleep(for: .milliseconds(10))
        let idB = try await fix.store.createMeeting(title: "Meeting B")
        await fix.core.reloadSummaries()

        // select() opens full-width (list hidden)
        fix.core.select(idB)
        #expect(!fix.core.isMeetingListVisible)

        await fix.core.deleteMeeting(meetingID: idB)

        #expect(fix.core.route == .home)
        #expect(fix.core.meetingsSelection.isEmpty)
        #expect(fix.core.summaries.map(\.id) == [idA])
    }

    @Test("delete in search mode selects neighbor from search results order")
    @MainActor
    func deleteSelectsNeighborFromSearchResults() async throws {
        let fix = try makeCoreFixture(
            useFakeScheduler: true,
            testName: "DeleteSelect"
        )
        defer { fix.cleanup() }

        guard let fakeScheduler = fix.fakeScheduler else {
            Issue.record("Expected FakeScheduler")
            return
        }

        // Create meetings: A (oldest), B, C (newest)
        let idA = try await fix.store.createMeeting(title: "Sprint Alpha")
        try await Task.sleep(for: .milliseconds(10))
        let idB = try await fix.store.createMeeting(title: "Sprint Beta")
        try await Task.sleep(for: .milliseconds(10))
        _ = try await fix.store.createMeeting(title: "Sprint Gamma")
        await fix.core.reloadSummaries()

        // Search for "Sprint" -- all three match; search results order
        // is determined by the DataStore (relevance / newest-first).
        fix.core.setMeetingsQuery("Sprint")
        try await pollUntil { fakeScheduler.pendingCount > 0 }
        fakeScheduler.advance(by: .milliseconds(300))
        try await pollUntil { fix.core.isSearchingMeetings == false }

        #expect(fix.core.meetingsResults.count == 3)

        // Select B in the search results
        fix.core.selectFromList([idB])
        #expect(fix.core.meetingsSelection == [idB])

        // The search results list is the active order. Find B's index
        // and verify the neighbor is computed from meetingsResults.
        let searchOrder = fix.core.meetingsResults.map(\.id)
        let expectedNeighbor = AppCore.neighborID(
            in: searchOrder, removing: idB
        )

        // Delete B
        await fix.core.deleteMeeting(meetingID: idB)

        // Should NOT fall back to summaries order; should use search
        // results order. The neighbor should match what neighborID
        // computes from the pre-delete search order.
        #expect(fix.core.meetingsSelection == Set([expectedNeighbor].compactMap(\.self)))
        #expect(fix.core.route == .meetings)
        // Query preserved after delete
        #expect(fix.core.meetingsQuery == "Sprint")
        // Results refreshed (B removed)
        #expect(!fix.core.meetingsResults.contains { $0.id == idB })
        _ = idA // silence unused warning
    }
}

// MARK: - DataStore meetingSummaries limit tests

@Suite("DataStore -- meetingSummaries limit parameter")
struct MeetingSummariesLimitTests {
    @Test("meetingSummaries with no limit returns all")
    @MainActor
    func noLimitReturnsAll() async throws {
        let store = try DataStore(storage: .inMemory)
        _ = try await store.createMeeting(title: "A")
        _ = try await store.createMeeting(title: "B")
        _ = try await store.createMeeting(title: "C")

        let all = try await store.meetingSummaries()
        #expect(all.count == 3)
    }

    @Test("meetingSummaries with limit caps results")
    @MainActor
    func limitCapsResults() async throws {
        let store = try DataStore(storage: .inMemory)
        _ = try await store.createMeeting(title: "A")
        _ = try await store.createMeeting(title: "B")
        _ = try await store.createMeeting(title: "C")

        let limited = try await store.meetingSummaries(limit: 2)
        #expect(limited.count == 2)
    }
}

// MARK: - Meeting list visibility

@Suite("AppCore -- meeting list visibility")
struct MeetingListVisibilityTests {
    @Test("select hides the list; showMeetings shows it")
    @MainActor
    func selectHidesShowMeetingsShows() throws {
        let fix = try makeCoreFixture(testName: "ListVisibility")
        defer { fix.cleanup() }

        #expect(fix.core.isMeetingListVisible)

        let id = UUID()
        fix.core.select(id)
        #expect(fix.core.route == .meetings)
        #expect(fix.core.meetingsSelection == [id])
        #expect(!fix.core.isMeetingListVisible)

        fix.core.showMeetings()
        #expect(fix.core.isMeetingListVisible)
        // Selection is kept (D4)
        #expect(fix.core.meetingsSelection == [id])
    }

    @Test("a non-empty search shows the list; clearing it keeps it")
    @MainActor
    func searchShowsList() throws {
        let fix = try makeCoreFixture(
            useFakeScheduler: true,
            testName: "ListVisibility"
        )
        defer { fix.cleanup() }

        fix.core.select(UUID())
        #expect(!fix.core.isMeetingListVisible)

        fix.core.setMeetingsQuery("budget")
        #expect(fix.core.route == .meetings)
        #expect(fix.core.isMeetingListVisible)

        fix.core.setMeetingsQuery("")
        #expect(fix.core.isMeetingListVisible)
    }

    @Test("setMeetingListVisible toggles without changing route or selection")
    @MainActor
    func toggleKeepsRouteAndSelection() throws {
        let fix = try makeCoreFixture(testName: "ListVisibility")
        defer { fix.cleanup() }

        let id = UUID()
        fix.core.select(id)

        fix.core.setMeetingListVisible(true)
        #expect(fix.core.isMeetingListVisible)
        fix.core.setMeetingListVisible(false)
        #expect(!fix.core.isMeetingListVisible)

        #expect(fix.core.route == .meetings)
        #expect(fix.core.meetingsSelection == [id])
    }
}
