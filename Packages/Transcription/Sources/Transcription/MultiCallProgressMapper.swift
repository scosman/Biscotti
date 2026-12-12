import Foundation

/// Maps Parakeet's multi-call download progress into one monotonic 0→1
/// fraction, weighted to match the real download shape.
///
/// **Why weighted?** `AsrModels.download` calls `ModelHub.loadModels`
/// once per model component (4 for non-fused Ultra, 3 for fused). The
/// first call's `download()` fetches ALL missing files (because
/// `effectiveModels` is the full required set); subsequent calls hit the
/// cache and only compile. The network transfer — the slow part on any
/// real link — lives entirely in call 1's download phase (raw 0→0.5).
///
/// **Mapping:**
/// - Call 1 download (raw 0→0.5):  → overall 0 → `networkPhaseWeight`
/// - Call 1 compile  (raw 0.5→1.0):→ overall `networkPhaseWeight` → `firstCallWeight`
/// - Calls 2–N (cached + compile): → overall `firstCallWeight` → 1.0 (equally spaced)
///
/// When all files are already cached, call 1 starts at raw 0.5
/// (`cachedModelsAvailable()`), landing at `networkPhaseWeight` in overall
/// terms — the bar jumps there instantly, which is fine because the
/// operation completes in seconds.
///
/// Thread-safe (NSLock): FluidAudio's callbacks fire on arbitrary queues.
final class ParakeetProgressMapper: @unchecked Sendable {
    /// Fraction of the overall bar for the network download (call 1's
    /// raw 0→0.5). This is the dominant cost on a slow link.
    static let networkPhaseWeight = 0.85

    /// Fraction of the bar at which call 1 ends (download + compile).
    static let firstCallWeight = 0.90

    /// FluidAudio's download-phase boundary within a single call.
    /// Raw fractions 0→0.5 are download, 0.5→1.0 are compile.
    /// Update if FluidAudio changes this constant (pinned rev 21da845,
    /// ModelHub.swift's ProgressReporter(downloadPhaseWeight: 0.5)).
    private static let downloadPhaseWeight = 0.5

    private let totalCalls: Int
    private let downstream: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var completedCalls = 0

    /// - Parameters:
    ///   - totalCalls: Number of sequential `loadModels` calls (4 for
    ///     non-fused, 3 for fused-encoder versions).
    ///   - downstream: Receives the mapped overall fraction in [0, 1].
    init(totalCalls: Int, downstream: @escaping @Sendable (Double) -> Void) {
        precondition(totalCalls > 0, "totalCalls must be positive")
        self.totalCalls = totalCalls
        self.downstream = downstream
    }

    /// Report a raw fraction from one of the N sequential `loadModels`
    /// calls. Values are clamped to [0, 1]. When a call completes (1.0)
    /// the mapper advances; reports after all calls are dropped.
    func report(_ callFraction: Double) {
        let clamped = min(max(callFraction, 0), 1)
        lock.lock()
        guard completedCalls < totalCalls else {
            lock.unlock()
            return
        }

        let overall: Double
        if completedCalls == 0 {
            // First call: network download gets most of the bar.
            if clamped <= Self.downloadPhaseWeight {
                let progress = clamped / Self.downloadPhaseWeight
                overall = progress * Self.networkPhaseWeight
            } else {
                let progress = (clamped - Self.downloadPhaseWeight)
                    / (1.0 - Self.downloadPhaseWeight)
                overall = Self.networkPhaseWeight
                    + progress * (Self.firstCallWeight - Self.networkPhaseWeight)
            }
        } else {
            // Subsequent calls: cached + compile, spread over the tail.
            let remainingCalls = max(totalCalls - 1, 1)
            let callIndex = completedCalls - 1
            let perCall = (1.0 - Self.firstCallWeight) / Double(remainingCalls)
            overall = Self.firstCallWeight
                + (Double(callIndex) + clamped) * perCall
        }

        if clamped >= 1.0 { completedCalls += 1 }
        lock.unlock()
        downstream(overall)
    }
}
