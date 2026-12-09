/// Assembles raw ``FluidToken``s into ``FluidWord``s.
///
/// Pure, no FluidAudio dependency. The algorithm is specified in
/// `fluid_engine.md` §5 and implemented in phase 2.
public enum FluidWordBuilder {
    /// Build words from a flat token stream.
    ///
    /// The full algorithm (boundary markers, punctuation-end rule, leading space,
    /// probability aggregation, monotonic times) is implemented in phase 2.
    public static func words(from _: [FluidToken]) -> [FluidWord] {
        // Phase 2: full implementation.
        []
    }
}
