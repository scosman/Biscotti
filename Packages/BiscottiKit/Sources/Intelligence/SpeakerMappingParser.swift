import Foundation

/// Parses LLM output into a speaker-ID-to-person mapping.
///
/// Two line shapes are accepted. Name-first, one line per person (what the
/// speaker prompt asks for; `none` marks a person with no speaker):
/// ```
/// Daniel Lee | Speaker 0 | daniel@acme.com
/// Priya | none |
/// ```
/// Index-first, one line per identified speaker:
/// ```
/// 0 | Daniel Lee | daniel@acme.com
/// Speaker 1 | Priya |
/// ```
///
/// Parsing is defensive and line-oriented: malformed lines are skipped,
/// code fences are stripped, and a fully unparseable response yields an
/// empty map rather than an error. Lines with a placeholder instead of a
/// name (`Unknown`, `no clue`, `Speaker 2`, ...) are skipped, because small
/// models write these for speakers they could not identify.
public enum SpeakerMappingParser {
    /// Parsed result for a single speaker mapping line.
    public struct SpeakerMapping: Sendable, Equatable {
        public let name: String
        public let email: String?
    }

    /// Parse raw LLM output into a speaker-index-to-mapping dictionary.
    ///
    /// - Parameter raw: The raw LLM response text.
    /// - Returns: A dictionary mapping speaker index to name+email.
    ///   Duplicate indices are resolved by last-wins, except that a line
    ///   without an email never replaces one with an email (two entries for
    ///   the same human, e.g. "Jen" with an email and "Jennifer" without).
    ///   Never throws.
    public static func parse(_ raw: String) -> [Int: SpeakerMapping] {
        let cleaned = stripCodeFences(raw)
        let lines = cleaned.components(separatedBy: .newlines)

        var result: [Int: SpeakerMapping] = [:]

        for line in lines {
            guard let mapping = parseLine(line) else { continue }
            if result[mapping.index]?.email != nil, mapping.email == nil {
                continue
            }
            result[mapping.index] = SpeakerMapping(
                name: mapping.name, email: mapping.email
            )
        }

        return result
    }

    // MARK: - Private

    private struct ParsedLine {
        let index: Int
        let name: String
        let email: String?
    }

    private static func parseLine(_ line: String) -> ParsedLine? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }

        let fields = trimmed.components(separatedBy: "|")
        guard fields.count >= 2 else { return nil }

        // Index-first ("0 | Name") or name-first ("Name | Speaker 0"). The
        // speaker field is a non-negative integer, optionally prefixed with
        // "Speaker"; anything else ("none") means no speaker for the person.
        let index: Int
        let nameField: String
        if let first = parseIndex(fields[0]) {
            index = first
            nameField = fields[1]
        } else if let second = parseIndex(fields[1]) {
            index = second
            nameField = fields[0]
        } else {
            return nil
        }

        // The name must be a real name, not empty or a placeholder
        let name = nameField.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !isPlaceholderName(name) else { return nil }

        // Field 2 (optional): email if it contains @
        let email: String? = if fields.count >= 3 {
            parseEmail(fields[2])
        } else {
            nil
        }

        return ParsedLine(index: index, name: name, email: email)
    }

    private static func parseIndex(_ field: String) -> Int? {
        var indexStr = field.trimmingCharacters(in: .whitespaces)
        if indexStr.lowercased().hasPrefix("speaker") {
            indexStr = indexStr.dropFirst("speaker".count)
                .trimmingCharacters(in: .whitespaces)
        }
        guard let index = Int(indexStr), index >= 0 else { return nil }
        return index
    }

    /// Words a model writes in the name field when it has no name.
    private static let placeholderNames: Set<String> = [
        "unknown", "unidentified", "unassigned", "no clue", "none", "n/a",
        "blank", "?", "full name", "name"
    ]

    /// Whether `name` is a placeholder, not a person's name. Matches the
    /// words in `placeholderNames` (ignoring case and surrounding brackets,
    /// quotes and punctuation) and bare speaker labels ("Speaker 2").
    private static func isPlaceholderName(_ name: String) -> Bool {
        let normalized = name.lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "()[]<>\"'*.:-_").union(.whitespaces))
        if normalized.isEmpty || placeholderNames.contains(normalized) {
            return true
        }
        if normalized.hasPrefix("speaker") {
            let rest = normalized.dropFirst("speaker".count)
                .trimmingCharacters(in: .whitespaces)
            return rest.isEmpty || Int(rest) != nil
        }
        return false
    }

    private static func parseEmail(_ field: String) -> String? {
        let trimmed = field.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("@"), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private static func stripCodeFences(_ text: String) -> String {
        var lines = text.components(separatedBy: .newlines)

        // Remove leading code fence (```anything)
        if let first = lines.first,
           first.trimmingCharacters(in: .whitespaces).hasPrefix("```")
        {
            lines.removeFirst()
        }

        // Remove trailing code fence
        if let last = lines.last,
           last.trimmingCharacters(in: .whitespaces) == "```"
        {
            lines.removeLast()
        }

        return lines.joined(separator: "\n")
    }
}
