import Foundation

/// A decoded track (first channel), for checking what is in a time window:
/// whether there is any audio, and the pitch of a test tone.
public struct DecodedTrack: Sendable, Equatable {
    public let sampleRate: Double
    public let samples: [Float]

    public init(sampleRate: Double, samples: [Float]) {
        self.sampleRate = sampleRate
        self.samples = samples
    }

    public var duration: TimeInterval {
        sampleRate > 0 ? Double(samples.count) / sampleRate : 0
    }

    /// The samples in `window` (seconds from the track's start), clamped to
    /// the track.
    public func samples(in window: ClosedRange<TimeInterval>) -> ArraySlice<Float> {
        guard sampleRate > 0, !samples.isEmpty else { return [] }
        let start = min(max(0, Int(window.lowerBound * sampleRate)), samples.count)
        let end = min(max(start, Int(window.upperBound * sampleRate)), samples.count)
        return samples[start ..< end]
    }

    /// The largest absolute sample in `window`; 0 for an empty window.
    public func peak(in window: ClosedRange<TimeInterval>) -> Float {
        samples(in: window).reduce(Float(0)) { max($0, abs($1)) }
    }

    /// The last `seconds` of the track (or the whole track if shorter).
    public func tail(_ seconds: TimeInterval) -> ClosedRange<TimeInterval> {
        max(0, duration - seconds) ... duration
    }

    /// The frequency of a steady tone in `window`, from the median spacing
    /// of its rising zero crossings; nil when the window holds fewer than
    /// three crossings (silence or too short).
    ///
    /// The median ignores the long spacings across a gap (a reconnect's
    /// silence, a restarted tone), which would pull an average low. Each
    /// crossing is placed between its two samples by linear interpolation,
    /// so the spacing is not rounded to whole samples. A crossing counts
    /// only after the signal has been below −10 % of the window's peak, so
    /// codec noise around zero does not add crossings.
    public func toneFrequency(in window: ClosedRange<TimeInterval>) -> Double? {
        let slice = samples(in: window)
        let peak = slice.reduce(Float(0)) { max($0, abs($1)) }
        guard peak > 0 else { return nil }
        let threshold = peak * 0.1
        var armed = false
        var previous: Float = 0
        var crossings: [Double] = []
        for (index, sample) in zip(slice.indices, slice) {
            if sample < -threshold {
                armed = true
            } else if armed, sample >= 0 {
                armed = false
                // `previous` is negative here: the signal was below zero.
                let fraction = Double(-previous / (sample - previous))
                crossings.append(Double(index - 1) + fraction)
            }
            previous = sample
        }
        guard crossings.count >= 3 else { return nil }
        let spacings = zip(crossings.dropFirst(), crossings).map { $0 - $1 }.sorted()
        let median = spacings[spacings.count / 2]
        return median > 0 ? sampleRate / median : nil
    }
}
