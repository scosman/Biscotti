/// Detects repeated-word loops in a transcript.
///
/// Pure, no FluidAudio dependency. Cohere Nano occasionally repeats a run of
/// words in a loop (observed on AMI EN2002d); this detector is shared by the
/// engine (post-transcription check) and STTLab analysis (the `repeatedRun` flag).
///
/// A loop is a run of `minRunLength` or more consecutive words whose text
/// repeats `minRepetitions` or more times back to back.
public enum CohereLoopGuard {
    /// Minimum consecutive words to form one "run" of a loop.
    public static let defaultMinRunLength = 8

    /// Minimum number of consecutive repetitions to flag a loop.
    public static let defaultMinRepetitions = 3

    /// A detected loop in a word list.
    public struct Loop: Sendable, Equatable {
        /// Index of the first word of the first repetition.
        public var startIndex: Int
        /// Number of words in one copy of the repeated run.
        public var runLength: Int
        /// How many times the run repeats consecutively.
        public var repetitions: Int
    }

    /// Find all loops in `words` where a run of at least `minRunLength` words
    /// repeats at least `minRepetitions` times consecutively.
    ///
    /// Returns the loops in order of their start index. Overlapping loops are
    /// not merged; the caller decides what to do with them. Word comparison
    /// is case-insensitive and ignores leading/trailing whitespace.
    public static func detectLoops(
        in words: [String],
        minRunLength: Int = defaultMinRunLength,
        minRepetitions: Int = defaultMinRepetitions
    ) -> [Loop] {
        guard words.count >= minRunLength * minRepetitions else { return [] }

        let normalized = words.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        var loops: [Loop] = []
        // Track which indices are already inside a detected loop to avoid
        // reporting sub-patterns of the same loop.
        var covered = Set<Int>()

        // Scan every candidate run length from the minimum up to half the word count.
        for runLen in minRunLength ... (normalized.count / minRepetitions) {
            var pos = 0
            while pos + runLen * minRepetitions <= normalized.count {
                if covered.contains(pos) {
                    pos += 1
                    continue
                }
                let run = normalized[pos ..< (pos + runLen)]
                var reps = 1
                var cursor = pos + runLen
                while cursor + runLen <= normalized.count {
                    let candidate = normalized[cursor ..< (cursor + runLen)]
                    if candidate.elementsEqual(run) {
                        reps += 1
                        cursor += runLen
                    } else {
                        break
                    }
                }
                if reps >= minRepetitions {
                    loops.append(Loop(startIndex: pos, runLength: runLen, repetitions: reps))
                    for idx in pos ..< (pos + runLen * reps) {
                        covered.insert(idx)
                    }
                    pos += runLen * reps
                } else {
                    pos += 1
                }
            }
        }

        return loops.sorted { $0.startIndex < $1.startIndex }
    }

    /// Convenience: check whether any loop exists.
    public static func hasLoop(
        in words: [String],
        minRunLength: Int = defaultMinRunLength,
        minRepetitions: Int = defaultMinRepetitions
    ) -> Bool {
        !detectLoops(in: words, minRunLength: minRunLength, minRepetitions: minRepetitions).isEmpty
    }
}
