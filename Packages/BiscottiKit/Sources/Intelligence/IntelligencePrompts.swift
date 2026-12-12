import DataStore
import Foundation

/// Swift-constant prompt catalog for all Biscotti LLM features.
///
/// The analysis conversation uses structured XML sections to present meeting
/// context once, then asks successive questions (speaker identification, then
/// summary) across multiple turns. All functions are pure (no side effects)
/// and unit-tested.
public enum IntelligencePrompts {
    // MARK: - System

    /// System instruction for the multi-turn analysis conversation.
    public static let analysisSystem = """
    You will be given a meeting transcript and asked several questions about it \
    across multiple turns (for example, identifying the speakers, then writing a \
    summary). Answer each turn precisely, following exactly the format requested \
    in that turn.

    Some words in the transcript are written as (A/B): the speech engine was \
    unsure whether the speaker said A or B. Use the context to pick the likely \
    one, and never write the (A/B) form in your output.
    """

    // MARK: - Meeting Details Block

    /// Builds the `<meeting_details>` XML section from a meeting detail.
    /// Omits individual fields when absent/empty. Always includes at least the
    /// date line (date is non-optional on `MeetingDetailData`).
    public static func meetingDetailsBlock(
        _ detail: MeetingDetailData
    ) -> String {
        var lines: [String] = []

        if !detail.title.isEmpty {
            lines.append("Title: \(detail.title)")
        }

        lines.append(contentsOf: dateLines(detail))

        if let location = detail.calendar?.location, !location.isEmpty {
            lines.append("Location: \(location)")
        }

        if let platform = detail.calendar?.conferencePlatform, !platform.isEmpty {
            lines.append("Conference: \(platform)")
        }

        let inviteeLines = inviteeBlock(detail)
        if !inviteeLines.isEmpty {
            lines.append(inviteeLines)
        }

        if let notes = detail.calendar?.eventNotes, !notes.isEmpty {
            lines.append("Description:\n\(notes)")
        }

        guard !lines.isEmpty else { return "" }
        return "<meeting_details>\n\(lines.joined(separator: "\n"))\n</meeting_details>"
    }

    // MARK: - User Speaker Mapping Block

    /// Builds the `<user_speaker_person_mapping>` XML section from human-set
    /// speaker assignments. Returns `""` when the map is empty (caller omits
    /// the block entirely).
    public static func userSpeakerMappingBlock(
        _ human: [Int: PersonData]
    ) -> String {
        guard !human.isEmpty else { return "" }
        let sorted = human.sorted { $0.key < $1.key }
        let lines = sorted.map { speakerID, person in
            let email = person.email ?? ""
            return "\(speakerID) | \(person.name) | \(email)"
        }
        return "<user_speaker_person_mapping>\n\(lines.joined(separator: "\n"))\n</user_speaker_person_mapping>"
    }

    // MARK: - Task Instructions

    /// Instructions for the speaker-identification task appended to the first
    /// user turn when the speaker turn will run.
    ///
    /// The output is name-first, one line per person ("Steve | Speaker 0 |
    /// ..."). With one line per speaker ("0 | Steve | ..."), small models
    /// (E2B, E4B) fill the lines with the invitees in list order and ignore
    /// the transcript (issue #143). Thinking also fixes that, but is ~25x
    /// slower and does not scale to long meetings.
    public static let speakerTaskInstructions = """
    Task: match people to the diarization speakers (Speaker 0, Speaker 1, ...). \
    The people are the invitees, the people named in <voiceprint_matches>, and \
    anyone named in the transcript.

    How to find who a name belongs to:
    - "I'm Jeff" or "This is Jeff": the speaker who says it is Jeff.
    - "Thanks, Jeff" or "Thanks for that, Jeff": Jeff is the previous speaker.
    - "Hi Jeff" or "Jeff, can you...": Jeff is the person being spoken to. In a \
    2-person conversation, that is the other speaker.
    - The speaker who says a name is NOT that person, except in "I'm Jeff".

    How to read the <voiceprint_matches> section (if present):
    - "High confidence match to X": that speaker is X.
    - "close to more than one known person": if the names can be the same human \
    (a short form or nickname), treat them as one person and use the entry with \
    an email. If they are different people, use the transcript to pick one.

    Rules:
    - Write "none" for a person with no clue. Never assign people to speakers in \
    list order.
    - Never give the same speaker to two different people.
    - Use the email from the invitee list or voiceprint section. Never invent an \
    email.
    - If a <user_speaker_person_mapping> section is provided, those speakers are \
    already correctly assigned. Leave them out.

    Output ONLY one line per person, in this exact format, and nothing else:
    <Name> | Speaker <number> or none | <email-or-blank>

    Example output (other names and numbers):
    Jeff Smith | Speaker 3 | jeff@example.com
    Ana | none |
    Lee | Speaker 1 |
    """

    /// The factory-default summary instruction. Editable copies start from this;
    /// an empty stored `summaryPrompt` resolves to this value.
    ///
    /// Begins with "Next" so it reads naturally as a follow-up turn (after
    /// speaker identification). When used as the *first* user turn
    /// (summary-only, no prior speaker turn), `summaryOnlyFirstUser` strips
    /// the leading "Next " so the instruction reads as a standalone directive.
    public static let defaultSummaryPrompt = summaryTaskInstructions

    /// Instructions for the summary task.
    static let summaryTaskInstructions = """
    Next produce a clear, well-organized markdown summary of the meeting.

    Important: Your response must contain ONLY a summary of the meeting and \
    nothing else: no speaker mapping, no preamble, no commentary, and no \
    content that is not in the transcript. Output markdown only, and begin \
    your response directly with the summary.

    Some words in the transcript are written as (A/B): the speech engine was \
    unsure whether the speaker said A or B. Use the context to pick the likely \
    one, and never write the (A/B) form in your output.

    Your summary should include the following sections (and optional \
    sub-sections at your discretion):

    ## Summary
    A summary covering the key decisions, discussion topics, and outcomes.

    ## Action Items
    A checklist using `- [ ]` format, with owners noted when clear from the \
    transcript. You may reference the speaker names identified earlier, but \
    do NOT repeat or restate the speaker mapping/list.
    """

    // MARK: - User Turn Builders

    /// First user turn when the speaker turn WILL run.
    /// Transcript uses Speaker-N labels (no resolved names).
    public static func analysisFirstUser(
        detail: MeetingDetailData,
        human: [Int: PersonData],
        voiceprintBlock: String = "",
        transcriptSpeakerLabeled: String
    ) -> String {
        var parts: [String] = []

        let details = meetingDetailsBlock(detail)
        if !details.isEmpty { parts.append(details) }

        let mapping = userSpeakerMappingBlock(human)
        if !mapping.isEmpty { parts.append(mapping) }

        if !voiceprintBlock.isEmpty { parts.append(voiceprintBlock) }

        parts.append("<transcript>\n\(transcriptSpeakerLabeled)\n</transcript>")
        parts.append(speakerTaskInstructions)

        return parts.joined(separator: "\n\n")
    }

    /// First user turn when ONLY the summary runs (no speaker turn).
    /// Transcript uses resolved human names where available.
    ///
    /// When the instructions are the built-in default, strips the leading
    /// "Next " framing word so the prompt reads as a standalone directive
    /// ("Produce a clear...") rather than a follow-up ("Next produce a
    /// clear..."). Custom prompts are passed through verbatim -- a user
    /// who writes "Next " at the start of their own prompt intends it.
    public static func summaryOnlyFirstUser(
        detail: MeetingDetailData,
        transcriptNamed: String,
        summaryInstructions: String = defaultSummaryPrompt
    ) -> String {
        var parts: [String] = []

        let details = meetingDetailsBlock(detail)
        if !details.isEmpty { parts.append(details) }

        parts.append("<transcript>\n\(transcriptNamed)\n</transcript>")

        // Only strip "Next " from the built-in default prompt. Custom
        // prompts are passed through verbatim so user text is never
        // silently modified.
        if summaryInstructions == defaultSummaryPrompt,
           summaryInstructions.hasPrefix("Next ")
        {
            var stripped = String(summaryInstructions.dropFirst(5))
            if let first = stripped.first {
                stripped = first.uppercased() + stripped.dropFirst()
            }
            parts.append(stripped)
        } else {
            parts.append(summaryInstructions)
        }

        return parts.joined(separator: "\n\n")
    }

    /// Follow-up user turn for the summary task (transcript already in context).
    /// Defaults to the factory-default summary instructions.
    public static func summaryFollowUpUser(
        summaryInstructions: String = defaultSummaryPrompt
    ) -> String {
        summaryInstructions
    }

    // MARK: - Title Task

    /// Instructions for the title generation task.
    public static let titleTaskInstructions = """
    Give this meeting a concise, specific title (a few words or a short phrase) \
    that captures the main topic discussed. Output a single bare line with no \
    quotes, no "Title:" label, and no trailing punctuation.
    """

    /// Follow-up user turn for the title task (transcript already in context).
    public static let titleFollowUpUser = titleTaskInstructions

    /// First user turn when ONLY the title runs (no prior turns).
    /// Transcript uses resolved human names where available.
    public static func titleOnlyFirstUser(
        detail: MeetingDetailData,
        transcriptNamed: String
    ) -> String {
        var parts: [String] = []

        let details = meetingDetailsBlock(detail)
        if !details.isEmpty { parts.append(details) }

        parts.append("<transcript>\n\(transcriptNamed)\n</transcript>")
        parts.append(titleTaskInstructions)

        return parts.joined(separator: "\n\n")
    }

    // MARK: - Private helpers

    private static func dateLines(
        _ detail: MeetingDetailData
    ) -> [String] {
        let startStr = Self.dateFormatter.string(from: detail.date)
        if let endDate = detail.endDate {
            let endStr = Self.dateFormatter.string(from: endDate)
            return ["Date: \(startStr) - \(endStr)"]
        }
        return ["Date: \(startStr)"]
    }

    private static func inviteeBlock(
        _ detail: MeetingDetailData
    ) -> String {
        guard let calendar = detail.calendar else { return "" }

        var people: [PersonData] = []

        if let organizer = calendar.organizer {
            people.append(organizer)
        }

        let organizerID = calendar.organizer?.id
        for attendee in calendar.attendees where attendee.id != organizerID {
            people.append(attendee)
        }

        guard !people.isEmpty else { return "" }

        let lines = people.map { person in
            var line = if let email = person.email, !email.isEmpty {
                "- \(person.name) <\(email)>"
            } else {
                "- \(person.name)"
            }
            if person.isCurrentUser {
                line += " (the person who recorded this meeting)"
            }
            return line
        }
        return "Invitees:\n\(lines.joined(separator: "\n"))"
    }

    /// Shared date formatter for meeting details.
    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.locale = Locale(identifier: "en_US")
        return formatter
    }()
}
