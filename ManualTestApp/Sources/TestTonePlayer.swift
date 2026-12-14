import AppKit
import Foundation
import ManualTestKit
import Synchronization

/// Plays a quiet steady tone (`SupervisorChecks.toneFrequency`) through the
/// default output while a route-supervisor scenario records, so the system
/// track has known content to check.
///
/// The tone comes from a child process (`/usr/bin/afplay` on a generated WAV
/// file), not from an `AVAudioEngine` in this process. Biscotti plays
/// nothing itself while it records; meeting audio comes from other apps. An
/// output in this process changes what the scenarios measure: in
/// `ac_sup_airpods` an in-process tone engine slowed the voice-processing
/// rebuild on an AirPods connect (the switch to the AirPods' call profile
/// waited on it), and the mic gaps were 6.56 s and 4.03 s. With Apple Music
/// playing from its own process the gap was 1.39 s (2026-12-13).
///
/// `afplay` follows the default output like other apps. It cannot loop, so
/// a new `afplay` starts when one ends: when its file plays out, or when it
/// dies (for example in a coreaudiod restart). The file covers the longest
/// scenario, so a run normally has no restart gap. After a crash of this app
/// the helper plays on until its file ends; a normal quit stops it
/// (`willTerminate`).
actor TestTonePlayer {
    /// About −40 dBFS: quiet, and far above the codec's noise.
    static let amplitude: Float = 0.01

    /// Length of the tone file, longer than the longest scenario (the 3 min
    /// baseline). A whole number of cycles, so the tone stays continuous
    /// when the file plays again.
    static let fileSeconds = 240
    static let fileSampleRate = 24000

    /// A helper that ends sooner than this after its start is restarted only
    /// after `relaunchBackoff`, so a helper that fails at once does not spin.
    private static let shortRun: TimeInterval = 1
    private static let relaunchBackoff: Duration = .seconds(2)

    /// Helpers still running, so `willTerminate` can stop them.
    private static let running = Mutex<Set<Int32>>([])
    @MainActor private static var hookInstalled = false

    private var process: Process?
    private var launchCount = 0
    private var launchedAt = Date()
    private var stopped = false
    private var silenced = false

    func start() async throws {
        await MainActor.run { Self.installTerminationHook() }
        let file = try Self.toneFile()
        stopped = false
        // Silenced before the start: nothing plays until it is resumed.
        if !silenced { try launchHelper(file) }
    }

    func stop() {
        stopped = true
        endHelper()
    }

    /// Starts a new helper on the current default output.
    func restart() {
        guard !stopped, !silenced else { return }
        endHelper()
        try? launchHelper(Self.toneFile())
    }

    /// Silenced, no helper runs, so nothing plays (Mac audio goes digitally
    /// silent, which `silentSystemAudio` needs).
    func setSilenced(_ silenced: Bool) {
        self.silenced = silenced
        if silenced {
            endHelper()
        } else if !stopped, process == nil {
            try? launchHelper(Self.toneFile())
        }
    }

    // MARK: - Helper process

    private func launchHelper(_ file: URL) throws {
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
        helper.arguments = [file.path]
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        launchCount += 1
        let launch = launchCount
        helper.terminationHandler = { [weak self] ended in
            let pid = ended.processIdentifier
            _ = Self.running.withLock { $0.remove(pid) }
            Task { await self?.helperEnded(launch: launch) }
        }
        try helper.run()
        Self.running.withLock { _ = $0.insert(helper.processIdentifier) }
        process = helper
        launchedAt = Date()
    }

    /// Ends the current helper; its end does not start another.
    private func endHelper() {
        launchCount += 1
        process?.terminate()
        process = nil
    }

    /// A helper ended by itself (its file played out, or it died): start
    /// the next one unless the tone is stopped or silenced.
    private func helperEnded(launch: Int) async {
        guard launch == launchCount else { return }
        process = nil
        guard !stopped, !silenced else { return }
        if Date().timeIntervalSince(launchedAt) < Self.shortRun {
            try? await Task.sleep(for: Self.relaunchBackoff)
            guard launch == launchCount, !stopped, !silenced, process == nil else { return }
        }
        try? launchHelper(Self.toneFile())
    }

    @MainActor private static func installTerminationHook() {
        guard !hookInstalled else { return }
        hookInstalled = true
        _ = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: nil
        ) { _ in
            for pid in running.withLock({ $0 }) {
                kill(pid, SIGTERM)
            }
        }
    }

    // MARK: - Tone file

    /// The tone file once written in this app run.
    private static let writtenFile = Mutex<URL?>(nil)

    /// Writes the tone file once per app run (16-bit mono WAV) and returns it.
    private static func toneFile() throws -> URL {
        try writtenFile.withLock { written in
            if let written, FileManager.default.fileExists(atPath: written.path) { return written }
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("manualtest_tone_\(Int(SupervisorChecks.toneFrequency))hz.wav")
            try wavData().write(to: url, options: .atomic)
            written = url
            return url
        }
    }

    static func wavData() -> Data {
        let frames = fileSeconds * fileSampleRate
        let peak = Double(amplitude) * Double(Int16.max)
        let increment = SupervisorChecks.toneFrequency / Double(fileSampleRate)
        var samples = [Int16](repeating: 0, count: frames)
        for frame in 0 ..< frames {
            let phase = (Double(frame) * increment).truncatingRemainder(dividingBy: 1)
            samples[frame] = Int16((sin(phase * 2 * .pi) * peak).rounded())
        }
        let dataBytes = frames * 2
        var wav = Data()
        wav.append(contentsOf: Array("RIFF".utf8))
        wav.appendLittleEndian(UInt32(36 + dataBytes))
        wav.append(contentsOf: Array("WAVEfmt ".utf8))
        wav.appendLittleEndian(UInt32(16)) // fmt chunk size
        wav.appendLittleEndian(UInt16(1)) // PCM
        wav.appendLittleEndian(UInt16(1)) // mono
        wav.appendLittleEndian(UInt32(fileSampleRate))
        wav.appendLittleEndian(UInt32(fileSampleRate * 2)) // byte rate
        wav.appendLittleEndian(UInt16(2)) // block align
        wav.appendLittleEndian(UInt16(16)) // bits per sample
        wav.append(contentsOf: Array("data".utf8))
        wav.appendLittleEndian(UInt32(dataBytes))
        samples.map(\.littleEndian).withUnsafeBytes { wav.append(contentsOf: $0) }
        return wav
    }
}

private extension Data {
    mutating func appendLittleEndian(_ value: some FixedWidthInteger) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
