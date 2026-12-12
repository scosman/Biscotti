@_spi(STTLab) import Transcription

import Foundation
import STTLabAnalysis
import STTLabCore
import WhisperKit

/// Identifies which kind of transcript fills the analysis challenger slot.
public enum ChallengerSource: Sendable {
    /// Apple SpeechTranscriber results from a runner directory.
    case apple(resultsDir: URL)
    /// Fluid engine results from an STTLab Fluid run tag.
    case fluid(runTag: String, parameters: FluidSegmenter.Parameters)

    /// A display name for the challenger in reports.
    public var displayName: String {
        switch self {
        case .apple: "Apple Speech"
        case let .fluid(tag, _): Self.fluidDisplayName(runTag: tag)
        }
    }

    /// Map a Fluid run tag to a human-readable display name.
    static func fluidDisplayName(runTag tag: String) -> String {
        let base = tag.components(separatedBy: "+").first ?? tag
        switch base {
        case "parakeet-ultra-v2": return "Parakeet Ultra"
        case "parakeet-ultra-v1": return "Parakeet Ultra (v1)" // legacy run data
        case "parakeet-v3-v1": return "Parakeet v3" // legacy run data
        case "cohere-nano-v1": return "Cohere Nano"
        case "nemotron-probe": return "Nemotron (probe)"
        default: return base
        }
    }

    /// Parse a `--challenger` CLI argument. Format:
    ///   - `apple` (default)
    ///   - `fluid:<runTag>` (e.g. `fluid:parakeet-ultra-v1`)
    public static func parse(
        _ arg: String,
        resultsDir: URL?,
        parameters: FluidSegmenter.Parameters
    ) throws -> ChallengerSource {
        if arg == "apple" {
            guard let dir = resultsDir else {
                throw ChallengerParseError.missingResultsDir
            }
            return .apple(resultsDir: dir)
        }
        if arg.hasPrefix("fluid:") {
            let tag = String(arg.dropFirst("fluid:".count))
            guard !tag.isEmpty else { throw ChallengerParseError.emptyRunTag }
            return .fluid(runTag: tag, parameters: parameters)
        }
        throw ChallengerParseError.unknownFormat(arg)
    }
}

/// Errors from parsing the `--challenger` argument.
public enum ChallengerParseError: Error, CustomStringConvertible {
    case missingResultsDir
    case emptyRunTag
    case unknownFormat(String)

    public var description: String {
        switch self {
        case .missingResultsDir:
            return "--results is required when --challenger is apple"
        case .emptyRunTag:
            return "--challenger fluid: requires a run tag (e.g. fluid:parakeet-ultra-v2)"
        case let .unknownFormat(s):
            return "Unknown --challenger format: \(s) (expected 'apple' or 'fluid:<runTag>')"
        }
    }
}

/// Parse `--segment-params gap=3,sentence=8,max=30` into segmenter parameters.
public enum SegmentParamsParser {
    public static func parse(_ arg: String) throws -> FluidSegmenter.Parameters {
        var gap: Double?
        var sentence: Double?
        var maxSeg: Double?

        for pair in arg.split(separator: ",") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            guard parts.count == 2,
                  let value = Double(parts[1])
            else {
                throw SegmentParamsError.invalidPair(String(pair))
            }
            switch parts[0] {
            case "gap": gap = value
            case "sentence": sentence = value
            case "max": maxSeg = value
            default:
                throw SegmentParamsError.unknownKey(String(parts[0]))
            }
        }

        guard let g = gap, let s = sentence, let m = maxSeg else {
            throw SegmentParamsError.missingKeys
        }

        return FluidSegmenter.Parameters(
            pauseSplitSeconds: g,
            sentenceSplitMinSeconds: s,
            maxSegmentSeconds: m
        )
    }
}

/// Errors from parsing segment parameters.
public enum SegmentParamsError: Error, CustomStringConvertible {
    case invalidPair(String)
    case unknownKey(String)
    case missingKeys

    public var description: String {
        switch self {
        case let .invalidPair(s):
            return "Invalid segment param pair: \(s) (expected key=value)"
        case let .unknownKey(k):
            return "Unknown segment param key: \(k) (expected gap, sentence, max)"
        case .missingKeys:
            return "All three segment params required: gap=N,sentence=N,max=N"
        }
    }
}

// MARK: - Loading Fluid output into EngineTranscript

extension ChallengerSource {

    /// Load Fluid run outputs for a meeting and bridge to `EngineTranscript`.
    ///
    /// Reads `FluidRunOutput` from `home/fluid/<runTag>/<mid>.json`,
    /// calls `FluidResultBridge` through the saved words, and builds an
    /// `EngineTranscript` with `.challenger` engine id.
    public static func loadFluidTranscript(
        workspace: URL,
        meetingID: String,
        runTag: String,
        parameters: FluidSegmenter.Parameters
    ) throws -> (transcript: EngineTranscript, output: FluidRunOutput)? {
        let outputURL = workspace
            .appendingPathComponent("home/fluid")
            .appendingPathComponent(runTag)
            .appendingPathComponent("\(meetingID).json")

        guard FileManager.default.fileExists(atPath: outputURL.path) else {
            return nil
        }

        let output: FluidRunOutput = try JSONFiles.read(from: outputURL)
        guard output.status == .completed,
              let snapshot = output.transcript
        else { return nil }

        // Reconstruct FluidWord values from the snapshot.
        let words = snapshot.words.map { w in
            FluidWord(text: w.text, start: w.start, end: w.end, probability: w.probability)
        }

        // Build a minimal FluidTranscript for the bridge.
        let tokens = snapshot.tokens.map { t in
            FluidToken(text: t.text, start: t.start, end: t.end, confidence: t.confidence)
        }
        let fluidTranscript = FluidTranscript(
            tokens: tokens,
            words: words,
            language: snapshot.language,
            languageConfidence: snapshot.languageConfidence,
            loadSeconds: snapshot.loadSeconds,
            decodeSeconds: snapshot.decodeSeconds
        )

        // Bridge through the production code path.
        let results = FluidResultBridge.results(from: fluidTranscript, parameters: parameters)

        // Build EngineWords from the bridged WhisperKit results (same path as Whisper).
        let (engineWords, displayText) = AnalyzeInputs.buildWhisperTranscript(results)

        let transcript = EngineTranscript(
            engine: .challenger,
            words: engineWords,
            displayText: displayText
        )

        return (transcript, output)
    }
}
