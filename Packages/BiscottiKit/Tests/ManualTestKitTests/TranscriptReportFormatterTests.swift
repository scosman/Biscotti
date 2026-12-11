import ManualTestKit
import Testing

@Suite("TranscriptReportFormatter")
struct TranscriptReportFormatterTests {
    // MARK: - No truncation

    @Test("All segments appear in the output — no truncation")
    func allSegmentsPresent() {
        let segments = (0 ..< 25).map { idx in
            TranscriptReportFormatter.Segment(
                speakerLabel: "Speaker \(idx % 3)",
                startTime: Double(idx) * 10,
                endTime: Double(idx) * 10 + 9,
                text: "Segment text number \(idx)"
            )
        }
        let report = TranscriptReportFormatter.format(
            engine: "Test Engine",
            method: "test-v1",
            language: "en",
            segments: segments
        )
        for idx in 0 ..< 25 {
            #expect(report.contains("[\(idx)]"), "Segment \(idx) index should appear")
            #expect(
                report.contains("Segment text number \(idx)"),
                "Segment \(idx) full text should appear"
            )
        }
        #expect(!report.contains("more segments"), "No truncation marker expected")
    }

    @Test("Full segment text is preserved — no character truncation")
    func fullTextPreserved() {
        let longText = String(repeating: "word ", count: 50) // 250 chars
        let segments = [
            TranscriptReportFormatter.Segment(
                speakerLabel: "Speaker 0",
                startTime: 0,
                endTime: 5,
                text: longText
            )
        ]
        let report = TranscriptReportFormatter.format(
            engine: "E",
            method: "m",
            language: "en",
            segments: segments
        )
        #expect(report.contains(longText), "The full 250-char text should appear untruncated")
    }

    // MARK: - Header metadata

    @Test("Header includes engine, method, language, and counts")
    func headerMetadata() {
        let segments = [
            TranscriptReportFormatter.Segment(
                speakerLabel: "Speaker 0",
                startTime: 0, endTime: 5, text: "Hello"
            ),
            TranscriptReportFormatter.Segment(
                speakerLabel: "Speaker 1",
                startTime: 5, endTime: 10, text: "World"
            )
        ]
        let report = TranscriptReportFormatter.format(
            engine: "Cohere Nano",
            method: "cohere-nano-v1",
            language: "en",
            segments: segments
        )
        #expect(report.contains("Cohere Nano transcription complete"))
        #expect(report.contains("Method: cohere-nano-v1"))
        #expect(report.contains("Language: en"))
        #expect(report.contains("Segments: 2"))
        #expect(report.contains("Speakers: 2"))
    }

    // MARK: - Time formatting

    @Test("Segment lines include formatted time ranges")
    func timeFormatting() {
        let segments = [
            TranscriptReportFormatter.Segment(
                speakerLabel: "Speaker 0",
                startTime: 65, endTime: 130, text: "One minute in"
            )
        ]
        let report = TranscriptReportFormatter.format(
            engine: "E", method: "m", language: "en", segments: segments
        )
        // 65s = 1:05, 130s = 2:10
        #expect(report.contains("1:05"))
        #expect(report.contains("2:10"))
    }

    @Test("Times over one hour use H:MM:SS format")
    func hourTimeFormat() {
        let segments = [
            TranscriptReportFormatter.Segment(
                speakerLabel: "Speaker 0",
                startTime: 3661, endTime: 3722, text: "Late"
            )
        ]
        let report = TranscriptReportFormatter.format(
            engine: "E", method: "m", language: "en", segments: segments
        )
        // 3661s = 1:01:01, 3722s = 1:02:02
        #expect(report.contains("1:01:01"))
        #expect(report.contains("1:02:02"))
    }

    // MARK: - Edge cases

    @Test("Empty segments produces header only")
    func emptySegments() {
        let report = TranscriptReportFormatter.format(
            engine: "E", method: "m", language: "en", segments: []
        )
        #expect(report.contains("Segments: 0"))
        #expect(report.contains("Speakers: 0"))
        #expect(!report.contains("[0]"))
    }

    @Test("Speaker count reflects unique labels")
    func uniqueSpeakerCount() {
        let segments = (0 ..< 6).map { idx in
            TranscriptReportFormatter.Segment(
                speakerLabel: "Speaker \(idx % 2)",
                startTime: 0, endTime: 1, text: "t"
            )
        }
        let report = TranscriptReportFormatter.format(
            engine: "E", method: "m", language: "en", segments: segments
        )
        #expect(report.contains("Segments: 6"))
        #expect(report.contains("Speakers: 2"))
    }
}
