import Foundation
import STTLabCore
@_spi(STTLab) import Transcription
import WhisperKit

/// Runs Fluid transcription on each meeting's merged WAV, saving results to
/// `home/fluid/<runTag>/<mid>.json`. Each meeting is a standalone load-decode-unload cycle.
public enum FluidRunner {
    /// Run a Fluid model on each meeting in the bundle.
    ///
    /// - Parameters:
    ///   - workspace: The workspace directory URL.
    ///   - methodID: The Fluid method id (e.g. "parakeet-ultra-v1").
    ///   - melChunkContext: Override for the model's `melChunkContext` flag (nil = default).
    ///   - vocabulary: Per-meeting vocabulary terms keyed by meeting ID. Empty = no boosting.
    ///   - meetingFilter: If non-empty, only process these meeting IDs.
    ///   - force: Re-run meetings that already have a completed output.
    ///   - log: Logger for status output.
    /// - Returns: Count of (completed, failed, skipped) meetings.
    @discardableResult
    public static func run(
        workspace: URL,
        methodID: String,
        melChunkContext: Bool? = nil,
        cohereTranscriptMode: String? = nil,
        vocabulary: [String: [String]] = [:],
        meetingFilter: [String] = [],
        force: Bool = false,
        tagSuffix: String? = nil,
        log: RunLog
    ) async throws -> (completed: Int, failed: Int, skipped: Int) {
        _ = try ConsentGate.require(workspace: workspace)
        let bundleDir = workspace.appendingPathComponent("bundle")
        let bundle = try BundleLoader.load(from: bundleDir)

        // Resolve model from catalog.
        guard var model = FluidModelCatalog.model(forMethodID: methodID) else {
            throw FluidRunnerError.unknownMethod(methodID)
        }

        // Apply melChunkContext override.
        if let mcc = melChunkContext {
            model = model.with(melChunkContext: mcc)
        }

        // Apply Cohere transcript mode override.
        if let txMode = cohereTranscriptMode {
            model = model.with(cohereTranscriptMode: txMode)
        }

        let runTag = Self.runTag(
            methodID: methodID, melChunkContext: melChunkContext,
            cohereTranscriptMode: cohereTranscriptMode, suffix: tagSuffix
        )
        let outputDir = workspace.appendingPathComponent("home/fluid/\(runTag)")

        let machine = MachineInfo.current()
        let settings: [String: String] = [
            "method": model.id,
            "fluidAudioVersion": "0.18.6",
            "melChunkContext": melChunkContext.map { String($0) } ?? "default",
            "transcriptMode": cohereTranscriptMode ?? "default"
        ]

        var completed = 0
        var failed = 0
        var skipped = 0

        let meetingsToProcess = filterMeetings(
            bundle.manifest.meetings, filter: meetingFilter
        )

        log.log("Fluid run: method=\(model.id), runTag=\(runTag), "
            + "\(meetingsToProcess.count) meeting(s)")

        for mid in meetingsToProcess {
            let outputURL = outputDir.appendingPathComponent("\(mid).json")

            // Skip if already completed (unless force).
            if !force, FileManager.default.fileExists(atPath: outputURL.path) {
                let existing: FluidRunOutput? = try? JSONFiles.read(from: outputURL)
                if existing?.status == .completed {
                    log.log("\(mid): fluid already completed (skip)")
                    skipped += 1
                    continue
                }
            }

            log.log("\(mid): running fluid (\(model.id))...")

            do {
                let meta = bundle.metas.first { $0.meetingID == mid }!
                let wavURL = bundleDir
                    .appendingPathComponent("meetings/\(mid)/\(meta.audioFile)")
                let samples = try AudioProcessor.loadAudioAsFloatArray(fromPath: wavURL.path)
                let audioDuration = Double(samples.count) / meta.sampleRate

                let sampler = MemorySampler(interval: 0.5, watchSystemProcesses: false)
                await sampler.start()

                let meetingVocab = vocabulary[mid] ?? []
                let transcript = try await FluidSTT.transcribe(
                    samples: samples,
                    model: model,
                    vocabulary: meetingVocab,
                    status: { msg in log.log("  \(mid): \(msg)") }
                )

                let memory = await sampler.stop()

                let snapshot = FluidTranscriptSnapshot(
                    tokens: transcript.tokens.map {
                        FluidTokenSnapshot(
                            text: $0.text, start: $0.start,
                            end: $0.end, confidence: $0.confidence
                        )
                    },
                    words: transcript.words.map {
                        FluidWordSnapshot(
                            text: $0.text, start: $0.start,
                            end: $0.end, probability: $0.probability
                        )
                    },
                    language: transcript.language,
                    languageConfidence: transcript.languageConfidence,
                    loadSeconds: transcript.loadSeconds,
                    decodeSeconds: transcript.decodeSeconds,
                    vocabularyApplied: transcript.vocabularyApplied
                )

                // Write boost diagnostics when boosting ran.
                if transcript.vocabularyApplied == true {
                    let diag = Self.buildDiagnostics(
                        from: transcript.boostDecisions,
                        rawVocabulary: meetingVocab,
                        windows: transcript.boostWindows,
                        rescoreSeconds: transcript.boostRescoreSeconds
                    )
                    let diagURL = outputDir.appendingPathComponent("\(mid).boost.json")
                    try JSONFiles.write(diag, to: diagURL)
                }

                let output = FluidRunOutput(
                    meetingID: mid,
                    status: .completed,
                    runTag: runTag,
                    methodID: model.id,
                    modelRevision: model.revision,
                    fluidAudioVersion: "0.18.6",
                    settings: settings,
                    machine: machine,
                    loadSeconds: transcript.loadSeconds,
                    decodeSeconds: transcript.decodeSeconds,
                    audioDurationSeconds: audioDuration,
                    memory: memory,
                    transcript: snapshot
                )
                try JSONFiles.write(output, to: outputURL)

                let rtf = transcript.decodeSeconds > 0
                    ? audioDuration / transcript.decodeSeconds : 0
                log.log("\(mid): done (\(String(format: "%.1f", transcript.decodeSeconds))s, "
                    + "RTF \(String(format: "%.2f", rtf)))")
                completed += 1

            } catch {
                let output = FluidRunOutput(
                    meetingID: mid,
                    status: .failed,
                    runTag: runTag,
                    methodID: model.id,
                    modelRevision: model.revision,
                    fluidAudioVersion: "0.18.6",
                    settings: settings,
                    machine: machine,
                    audioDurationSeconds: 0,
                    error: ErrorInfo(error)
                )
                try? JSONFiles.write(output, to: outputURL)
                log.log("\(mid): FAILED — \(error)")
                failed += 1
            }
        }

        log.log("Fluid: \(completed) completed, \(failed) failed, \(skipped) skipped")
        return (completed, failed, skipped)
    }

    // MARK: - Diagnostics

    /// Build count-only boost diagnostics from production decisions.
    ///
    /// - Parameter rawVocabulary: The original per-meeting vocabulary (pre-filter).
    ///   `termIndex` is resolved against this list so `extract.py` can look up
    ///   the term by the same index used in `--vocab-json`.
    static func buildDiagnostics(
        from decisions: [FluidVocabularyBooster.Decision],
        rawVocabulary: [String],
        windows: Int = 0,
        rescoreSeconds: Double = 0
    ) -> BoostDiagnostics {
        let events = decisions.map { decision in
            let termIndex = rawVocabulary.firstIndex {
                $0.caseInsensitiveCompare(decision.candidate.term) == .orderedSame
            }
            return BoostEvent(
                wordStart: decision.candidate.wordRange.lowerBound,
                wordEnd: decision.candidate.wordRange.upperBound,
                tier: decision.tier.rawValue,
                replacementScore: decision.candidate.fit,
                originalScore: decision.candidate.originalScore,
                minProbability: decision.minProbability,
                originalFrequency: decision.originalFrequency,
                termIndex: termIndex
            )
        }
        return BoostDiagnostics(
            windows: windows,
            decisions: decisions.count,
            highCount: decisions.count(where: { $0.tier == .high }),
            lowCount: decisions.count(where: { $0.tier == .low }),
            rescoreSeconds: rescoreSeconds,
            events: events
        )
    }

    // MARK: - Run tag

    /// Build the run tag from method id and optional overrides.
    static func runTag(
        methodID: String, melChunkContext: Bool?,
        cohereTranscriptMode: String? = nil, suffix: String? = nil
    ) -> String {
        var tag: String
        switch melChunkContext {
        case .some(true): tag = "\(methodID)+mcc-on"
        case .some(false): tag = "\(methodID)+mcc-off"
        case .none: tag = methodID
        }
        if let txMode = cohereTranscriptMode {
            tag += "+\(txMode)"
        }
        if let suffix { tag += suffix }
        return tag
    }
}

/// Errors specific to FluidRunner.
public enum FluidRunnerError: Error, CustomStringConvertible {
    case unknownMethod(String)

    public var description: String {
        switch self {
        case .unknownMethod(let id):
            return "Unknown Fluid method: \(id). Available: "
                + FluidModelCatalog.all.map(\.id).joined(separator: ", ")
        }
    }
}
