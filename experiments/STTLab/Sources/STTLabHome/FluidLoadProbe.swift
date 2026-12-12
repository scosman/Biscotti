import Foundation
import STTLabCore
@_spi(STTLab) import Transcription

/// Loads and unloads a Fluid model once, measuring the load time.
/// Appends the result to `home/fluid/load_times.json`.
public enum FluidLoadProbe {
    /// Load a model, measure the time, and append the result.
    ///
    /// - Parameters:
    ///   - workspace: The workspace directory URL.
    ///   - methodID: The Fluid method id (e.g. "parakeet-ultra-v1").
    ///   - log: Logger for status output.
    public static func run(
        workspace: URL,
        methodID: String,
        log: RunLog
    ) async throws {
        guard let model = FluidModelCatalog.model(forMethodID: methodID) else {
            throw FluidRunnerError.unknownMethod(methodID)
        }

        log.log("FluidLoadProbe: warming up \(model.id)...")
        let start = CFAbsoluteTimeGetCurrent()
        try await FluidSTT.warmUp(model)
        let loadSeconds = CFAbsoluteTimeGetCurrent() - start
        log.log("FluidLoadProbe: \(model.id) loaded in \(String(format: "%.2f", loadSeconds))s")

        // Append to load_times.json.
        let loadTimesURL = workspace.appendingPathComponent("home/fluid/load_times.json")
        var entries: [FluidLoadTimeEntry] = (try? JSONFiles.read(from: loadTimesURL)) ?? []

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let timestamp = formatter.string(from: Date())

        entries.append(FluidLoadTimeEntry(
            runTag: model.id,
            loadSeconds: loadSeconds,
            timestamp: timestamp
        ))

        try JSONFiles.write(entries, to: loadTimesURL)
        log.log("FluidLoadProbe: appended to load_times.json (\(entries.count) entries)")
    }
}
