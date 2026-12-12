import DataStore
import Foundation
import os

/// Assembles the effective custom vocabulary for a transcription job.
///
/// Not `@MainActor`: assembly reads a bundled word list from disk and scans it,
/// which must not run on the main actor. Callers `await` from wherever they are.
public final class VocabularyService: Sendable {
    private let store: DataStore
    private let logger = Logger(subsystem: "net.scosman.biscotti", category: "Vocabulary")

    public init(store: DataStore) {
        self.store = store
    }

    /// The effective vocabulary for one transcription job, already ordered,
    /// de-duplicated, and capped. Empty when the feature is off.
    ///
    /// Never throws: a missing word list, an unreadable store, or a missing
    /// snapshot degrades the result, it does not fail the caller.
    public func effectiveVocabulary(meetingID: UUID) async -> [String] {
        guard let settings = try? await store.settings() else {
            logger.error("Failed to read settings for vocabulary assembly")
            return []
        }

        guard settings.customVocabularyResolved else { return [] }

        let calendarContext: CalendarContextData? = if settings.calendarVocabularyEnabled {
            try? await store.calendarContext(meetingID: meetingID)
        } else {
            nil
        }

        let inputs = buildInputs(settings: settings, calendar: calendarContext, forceCalendar: false)
        let filter = CommonWordList.uncommonFilter(logger: logger)
        return VocabularyAssembler.assemble(inputs, uncommon: filter)
    }

    /// Assemble the vocabulary for a meeting, optionally forcing calendar
    /// vocabulary on regardless of the settings toggle.
    ///
    /// Custom vocabulary (user terms) is always included. When
    /// `forceCalendarEnabled` is `true`, calendar-derived terms (attendees,
    /// companies, uncommon calendar words) are included even if the user's
    /// `calendarVocabularyEnabled` setting is off.
    ///
    /// Used by STTLab's `vocab export` to get the realistic vocabulary for
    /// offline evaluation (the user's settings state is irrelevant there).
    public func assembledVocabulary(
        meetingID: UUID, forceCalendarEnabled: Bool
    ) async -> [String] {
        guard let settings = try? await store.settings() else {
            logger.error("Failed to read settings for vocabulary assembly")
            return []
        }

        let calendarContext: CalendarContextData? =
            if forceCalendarEnabled || settings.calendarVocabularyEnabled {
                try? await store.calendarContext(meetingID: meetingID)
            } else {
                nil
            }

        let inputs = buildInputs(
            settings: settings, calendar: calendarContext,
            forceCalendar: forceCalendarEnabled
        )
        let filter = CommonWordList.uncommonFilter(logger: logger)
        return VocabularyAssembler.assemble(inputs, uncommon: filter)
    }

    /// Builds `VocabularyInputs` from the settings DTO and optional calendar context.
    ///
    /// - Parameter forceCalendar: When `true`, treats calendar as enabled whenever
    ///   a calendar context is present (ignoring the settings toggle).
    private func buildInputs(
        settings: AppSettingsData,
        calendar: CalendarContextData?,
        forceCalendar: Bool
    ) -> VocabularyInputs {
        let calendarOn = forceCalendar ? calendar != nil
            : settings.calendarVocabularyEnabled && calendar != nil
        var inputs = VocabularyInputs(
            userTerms: settings.customVocabulary,
            calendarEnabled: calendarOn
        )

        guard let calendar else { return inputs }

        inputs.eventTitle = calendar.title
        inputs.eventNotes = calendar.eventNotes

        // Build attendee names: organizer first, then participants.
        var names: [String] = []
        if let organizer = calendar.organizer {
            names.append(organizer.name)
        }
        names.append(contentsOf: calendar.attendees.map(\.name))
        inputs.attendeeNames = names

        // Build attendee emails.
        var emails: [String] = []
        if let organizerEmail = calendar.organizer?.email {
            emails.append(organizerEmail)
        }
        emails.append(contentsOf: calendar.attendees.compactMap(\.email))
        inputs.attendeeEmails = emails

        // Raw invitee count: organizer (if present) + participants, before dedup.
        inputs.rawInviteeCount = (calendar.organizer != nil ? 1 : 0) + calendar.attendees.count

        return inputs
    }
}
