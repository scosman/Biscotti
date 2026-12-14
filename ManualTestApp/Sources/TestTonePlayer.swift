import AVFoundation
import ManualTestKit
import Synchronization

/// Plays a quiet steady tone (`SupervisorChecks.toneFrequency`) through the
/// default output while a route-supervisor scenario records, so the system
/// track has known content to check.
///
/// An output change (device switch, rate change, coreaudiod restart, wake)
/// stops an `AVAudioEngine`; a watchdog builds a fresh engine, which follows
/// the current default output, whenever the current one is not running.
actor TestTonePlayer {
    /// About −40 dBFS: quiet, and far above the codec's noise.
    static let amplitude: Float = 0.01

    private let gate = ToneGate()
    private var engine: AVAudioEngine?
    private var watchdog: Task<Void, Never>?
    private var stopped = false

    func start() throws {
        try startEngine()
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                await self?.keepRunning()
            }
        }
    }

    func stop() {
        stopped = true
        watchdog?.cancel()
        watchdog = nil
        engine?.stop()
        engine = nil
    }

    /// Builds a fresh engine on the current default output.
    func restart() {
        guard !stopped else { return }
        try? startEngine()
    }

    /// Silenced, the tone renders exact zeros (Mac audio goes digitally silent).
    nonisolated func setSilenced(_ silenced: Bool) {
        gate.silenced.store(silenced, ordering: .relaxed)
    }

    private func keepRunning() {
        guard !stopped, engine?.isRunning != true else { return }
        try? startEngine()
    }

    private func startEngine() throws {
        engine?.stop()
        engine = nil
        let fresh = AVAudioEngine()
        let rate = fresh.outputNode.outputFormat(forBus: 0).sampleRate
        guard rate > 0, let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else {
            throw ToneError()
        }
        let node = Self.makeSineNode(gate: gate, sampleRate: rate)
        fresh.attach(node)
        fresh.connect(node, to: fresh.mainMixerNode, format: format)
        try fresh.start()
        engine = fresh
    }

    private static func makeSineNode(gate: ToneGate, sampleRate: Double) -> AVAudioSourceNode {
        let increment = SupervisorChecks.toneFrequency / sampleRate
        let peak = amplitude
        var phase = 0.0
        return AVAudioSourceNode { _, _, frameCount, bufferList in
            let level = gate.silenced.load(ordering: .relaxed) ? 0 : peak
            let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
            for frame in 0 ..< Int(frameCount) {
                let sample = Float(sin(phase * 2 * .pi)) * level
                phase += increment
                if phase >= 1 { phase -= 1 }
                for buffer in buffers {
                    UnsafeMutableBufferPointer<Float>(buffer)[frame] = sample
                }
            }
            return noErr
        }
    }

    private struct ToneError: LocalizedError {
        var errorDescription: String? {
            "The test tone could not start: the output reports no sample rate"
        }
    }
}

/// Shared with the render block: whether the tone is silenced.
private final class ToneGate: Sendable {
    let silenced = Atomic<Bool>(false)
}
