/// Formats a transcript result into a single multi-line string for display
/// in manual test action steps.
///
/// The formatter shows all segments without truncation so the human tester
/// can judge readability and speaker-turn plausibility in the following
/// humanQuestion step.
public enum TranscriptReportFormatter {
    /// A single transcript segment for display.
    public struct Segment: Sendable {
        public let speakerLabel: String
        public let startTime: Double
        public let endTime: Double
        public let text: String

        public init(
            speakerLabel: String,
            startTime: Double,
            endTime: Double,
            text: String
        ) {
            self.speakerLabel = speakerLabel
            self.startTime = startTime
            self.endTime = endTime
            self.text = text
        }
    }

    /// Formats a complete transcript report as a single multi-line string.
    ///
    /// The header shows engine name, method, language, and counts. All
    /// segments follow with their index, time range, speaker, and full text.
    public static func format(
        engine: String,
        method: String,
        language: String,
        segments: [Segment]
    ) -> String {
        var lines: [String] = []
        lines.append("\(engine) transcription complete")
        lines.append("Method: \(method)")
        lines.append("Language: \(language)")

        let speakers = Set(segments.map(\.speakerLabel))
        lines.append("Segments: \(segments.count), Speakers: \(speakers.count)")
        lines.append("")

        for (idx, seg) in segments.enumerated() {
            let start = formatTime(seg.startTime)
            let end = formatTime(seg.endTime)
            lines.append("[\(idx)] \(start)–\(end) \(seg.speakerLabel): \(seg.text)")
        }

        return lines.joined(separator: "\n")
    }

    /// Formats seconds as "M:SS" (or "H:MM:SS" when >= 1 hour).
    private static func formatTime(_ seconds: Double) -> String {
        let total = Int(seconds)
        let hours = total / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, mins, secs)
        }
        return String(format: "%d:%02d", mins, secs)
    }
}
