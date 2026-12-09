/// Splits a flat ``FluidWord`` list into segments for paragraph breaks.
///
/// Pure, no FluidAudio dependency. The algorithm is specified in
/// `fluid_engine.md` §6 and implemented in phase 2.
public enum FluidSegmenter {
    /// Tunable segmenting parameters.
    public struct Parameters: Sendable, Codable, Equatable {
        /// Split at any gap at least this long.
        public var pauseSplitSeconds: Double
        /// Split after sentence-final punctuation once the segment reaches this duration.
        public var sentenceSplitMinSeconds: Double
        /// Hard cap on segment duration.
        public var maxSegmentSeconds: Double

        public init(pauseSplitSeconds: Double, sentenceSplitMinSeconds: Double, maxSegmentSeconds: Double) {
            self.pauseSplitSeconds = pauseSplitSeconds
            self.sentenceSplitMinSeconds = sentenceSplitMinSeconds
            self.maxSegmentSeconds = maxSegmentSeconds
        }

        /// Placeholder values, tuned in the test phase (stage 2, A7).
        public static let tuned = Parameters(
            pauseSplitSeconds: 3.0,
            sentenceSplitMinSeconds: 8.0,
            maxSegmentSeconds: 30.0
        )
    }

    /// Segment a flat word list into groups.
    ///
    /// Full algorithm (pause split, sentence split, max cap with best-boundary)
    /// is implemented in phase 2.
    public static func segments(_ words: [FluidWord], _: Parameters) -> [[FluidWord]] {
        // Phase 2: full implementation.
        if words.isEmpty { return [] }
        return [words]
    }
}
