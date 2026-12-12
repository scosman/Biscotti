import Foundation

/// Throttles and sanitizes download progress for XPC transport.
///
/// Three guarantees:
/// 1. **Clamped** to [0, 1].
/// 2. **Monotonic** — the emitted fraction never decreases.
/// 3. **Throttled** — only forwards when the fraction has increased by at
///    least `threshold` (default 1 %), or when it reaches 1.0 (completion).
///
/// Thread-safe: the internal state is guarded by an `NSLock`, so the
/// FluidAudio progress callback (which fires on an arbitrary queue) can
/// call `report(_:)` without further synchronization.
final class DownloadProgressThrottle: @unchecked Sendable {
    private let downstream: @Sendable (Double) -> Void
    private let threshold: Double
    private let lock = NSLock()
    private var lastEmitted: Double = -1 // so the first update always fires

    /// - Parameters:
    ///   - threshold: Minimum fraction increase before forwarding (default 0.01 = 1 %).
    ///   - downstream: Callback that receives the sanitized fraction in [0, 1].
    init(
        threshold: Double = 0.01,
        downstream: @escaping @Sendable (Double) -> Void
    ) {
        self.threshold = threshold
        self.downstream = downstream
    }

    /// Report a raw progress fraction from an upstream source.
    ///
    /// The value is clamped, checked for monotonicity, and only forwarded
    /// when the delta exceeds the threshold (or the fraction reaches 1.0).
    func report(_ rawFraction: Double) {
        let clamped = min(max(rawFraction, 0), 1)
        lock.lock()
        // Monotonic: never go backwards.
        guard clamped > lastEmitted else {
            lock.unlock()
            return
        }
        // Throttle: only emit when delta >= threshold, or at completion.
        guard clamped - lastEmitted >= threshold || clamped >= 1.0 else {
            lock.unlock()
            return
        }
        lastEmitted = clamped
        lock.unlock()
        downstream(clamped)
    }
}
