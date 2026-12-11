import FluidAudio
import Foundation
import STTLabCore
@_spi(STTLab) import Transcription
import WhisperKit

/// Offline vocabulary-boost experiment: re-uses the tokens saved by an earlier
/// `fluid run`, rebuilds words, runs the experimental boost pipeline, and saves
/// a new run under `home/fluid/<fromTag><suffix>/`. Writes count-only
/// diagnostics to `<mid>.boost.json`. No decode, so runs are fast.
public enum FluidBoostRunner {
    // swiftlint:disable:next function_parameter_count
    @_spi(STTLab) public static func run(
        workspace: URL,
        fromTag: String,
        suffix: String,
        vocabulary: [String: [String]],
        options: FluidVocabularyBooster.ExperimentOptions,
        meetingFilter: [String],
        log: RunLog
    ) async throws {
        let bundleDir = workspace.appendingPathComponent("bundle")
        let bundle = try BundleLoader.load(from: bundleDir)
        let inDir = workspace.appendingPathComponent("home/fluid/\(fromTag)")
        let outDir = workspace.appendingPathComponent("home/fluid/\(fromTag)\(suffix)")
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        var meetings = bundle.manifest.meetings
        if !meetingFilter.isEmpty { meetings = meetings.filter { meetingFilter.contains($0) } }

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
            let (boosted, diag) = try await FluidVocabularyBooster.boostExperiment(
                words: words, tokens: tokens, samples: samples,
                vocabulary: vocabulary[mid] ?? [], options: options
            )

            output.runTag = "\(fromTag)\(suffix)"
            output.transcript?.words = boosted.map {
                FluidWordSnapshot(text: $0.text, start: $0.start, end: $0.end, probability: $0.probability)
            }
            output.transcript?.vocabularyApplied = true
            try JSONFiles.write(output, to: outDir.appendingPathComponent("\(mid).json"))
            try JSONFiles.write(diag, to: outDir.appendingPathComponent("\(mid).boost.json"))
            log.log("\(mid): windows=\(diag.windows) replacements=\(diag.replacements) "
                + "spanMismatches=\(diag.spanMismatches) multiWord=\(diag.multiWordSpans) "
                + "rescore=\(String(format: "%.1f", diag.rescoreSeconds))s")
        }
    }
}
