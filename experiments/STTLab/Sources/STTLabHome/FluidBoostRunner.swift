import Foundation
import STTLabCore
@_spi(STTLab) import Transcription
import WhisperKit

/// Offline vocabulary boost: re-uses saved tokens from an earlier `fluid run`,
/// rebuilds words, runs the production `FluidVocabularyBooster.boost`, and saves
/// a new run under `home/fluid/<fromTag><suffix>/`. Writes count-only diagnostics
/// to `<mid>.boost.json`. No decode, so runs are fast.
@_spi(STTLab)
public enum FluidBoostRunner {
    /// Run offline vocabulary boosting on saved tokens.
    ///
    /// - Parameters:
    ///   - workspace: The workspace directory URL.
    ///   - fromTag: Saved run tag to read tokens from (e.g. "parakeet-ultra-v2").
    ///   - suffix: Suffix for the output run tag.
    ///   - vocabulary: Per-meeting vocabulary terms keyed by meeting ID.
    ///   - gate: Gate to apply (`.production` or `.off`).
    ///   - meetingFilter: If non-empty, only process these meeting IDs.
    ///   - log: Logger for status output.
    // swiftlint:disable:next function_parameter_count
    public static func run(
        workspace: URL,
        fromTag: String,
        suffix: String,
        vocabulary: [String: [String]],
        gate: FluidVocabularyBooster.Gate,
        meetingFilter: [String],
        log: RunLog
    ) async throws {
        let bundleDir = workspace.appendingPathComponent("bundle")
        let bundle = try BundleLoader.load(from: bundleDir)
        let inDir = workspace.appendingPathComponent("home/fluid/\(fromTag)")
        let outTag = "\(fromTag)\(suffix)"
        let outDir = workspace.appendingPathComponent("home/fluid/\(outTag)")
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        var meetings = bundle.manifest.meetings
        if !meetingFilter.isEmpty {
            meetings = meetings.filter { meetingFilter.contains($0) }
        }

        // Resolve the Ultra model for CTC loading.
        let model = FluidModelCatalog.parakeetUltra

        log.log("Fluid boost: from=\(fromTag) suffix=\(suffix) gate=\(gate == .production ? "production" : "off") \(meetings.count) meeting(s)")

        for mid in meetings {
            let inURL = inDir.appendingPathComponent("\(mid).json")
            guard var output: FluidRunOutput = try? JSONFiles.read(from: inURL),
                  let snap = output.transcript
            else {
                log.log("\(mid): no input run (skip)")
                continue
            }

            let meta = bundle.metas.first { $0.meetingID == mid }!
            let wavURL = bundleDir.appendingPathComponent("meetings/\(mid)/\(meta.audioFile)")
            let samples = try AudioProcessor.loadAudioAsFloatArray(fromPath: wavURL.path)

            let tokens = snap.tokens.map {
                FluidToken(text: $0.text, start: $0.start, end: $0.end, confidence: $0.confidence)
            }
            let words = FluidWordBuilder.words(from: tokens)
            let meetingVocab = vocabulary[mid] ?? []
            let filteredTerms = FluidVocabularyBooster.filterTerms(meetingVocab)

            guard !filteredTerms.isEmpty else {
                log.log("\(mid): no vocabulary terms after filter (skip)")
                continue
            }

            // Load CTC models.
            guard let ctcModels = await FluidModelStore.loadBoostingModels(
                model, status: { _ in }
            ) else {
                log.log("\(mid): CTC boosting model unavailable (skip)")
                continue
            }

            let boostOutput = await FluidVocabularyBooster.boost(
                words: words, samples: samples, terms: filteredTerms,
                ctcModels: ctcModels, gate: gate
            )

            // Build diagnostics.
            let diag = FluidRunner.buildDiagnostics(
                from: boostOutput.decisions,
                rawVocabulary: meetingVocab,
                windows: boostOutput.windows,
                rescoreSeconds: boostOutput.rescoreSeconds
            )

            // Update the output with boosted words.
            output.runTag = outTag
            output.transcript?.words = boostOutput.words.map {
                FluidWordSnapshot(
                    text: $0.text, start: $0.start,
                    end: $0.end, probability: $0.probability
                )
            }
            output.transcript?.vocabularyApplied = boostOutput.applied

            try JSONFiles.write(output, to: outDir.appendingPathComponent("\(mid).json"))
            try JSONFiles.write(diag, to: outDir.appendingPathComponent("\(mid).boost.json"))
            log.log(
                "\(mid): decisions=\(diag.decisions) "
                    + "(\(diag.highCount)H/\(diag.lowCount)L) "
                    + "windows=\(diag.windows) "
                    + "rescore=\(String(format: "%.1f", diag.rescoreSeconds))s"
            )
        }
    }
}
