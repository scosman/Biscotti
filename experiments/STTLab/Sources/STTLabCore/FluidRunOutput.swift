import Foundation

/// Output saved per meeting for a Fluid engine run.
///
/// Segmenting and bridging are **not** applied here: the analysis applies
/// them from the saved words, so segment tuning never needs a re-decode.
public struct FluidRunOutput: Codable, Sendable {
    public var schemaVersion: Int
    public var meetingID: String
    public var status: RunStatus
    public var runTag: String
    public var methodID: String
    public var modelRevision: String
    public var fluidAudioVersion: String
    public var settings: [String: String]
    public var machine: MachineInfo
    public var loadSeconds: Double?
    public var decodeSeconds: Double?
    public var audioDurationSeconds: Double
    public var memory: MemoryReport?
    /// Raw transcript (tokens + words + language), unsegmented.
    /// Uses the SPI FluidTranscript from Transcription; not available
    /// in builds that don't import the SPI.
    public var transcript: FluidTranscriptSnapshot?
    public var error: ErrorInfo?

    public init(
        meetingID: String,
        status: RunStatus,
        runTag: String,
        methodID: String,
        modelRevision: String,
        fluidAudioVersion: String,
        settings: [String: String],
        machine: MachineInfo,
        loadSeconds: Double? = nil,
        decodeSeconds: Double? = nil,
        audioDurationSeconds: Double,
        memory: MemoryReport? = nil,
        transcript: FluidTranscriptSnapshot? = nil,
        error: ErrorInfo? = nil
    ) {
        self.schemaVersion = SchemaVersions.fluid
        self.meetingID = meetingID
        self.status = status
        self.runTag = runTag
        self.methodID = methodID
        self.modelRevision = modelRevision
        self.fluidAudioVersion = fluidAudioVersion
        self.settings = settings
        self.machine = machine
        self.loadSeconds = loadSeconds
        self.decodeSeconds = decodeSeconds
        self.audioDurationSeconds = audioDurationSeconds
        self.memory = memory
        self.transcript = transcript
        self.error = error
    }
}

/// A serialisable snapshot of a Fluid transcript, independent of the
/// `@_spi(STTLab)` FluidTranscript type so STTLabCore can decode it
/// without importing the SPI.
public struct FluidTranscriptSnapshot: Codable, Sendable {
    public var tokens: [FluidTokenSnapshot]
    public var words: [FluidWordSnapshot]
    public var language: String
    public var languageConfidence: Double?
    public var loadSeconds: Double
    public var decodeSeconds: Double
    /// Whether vocabulary boosting was applied (Phase 8+). Nil for older runs.
    public var vocabularyApplied: Bool?

    public init(
        tokens: [FluidTokenSnapshot],
        words: [FluidWordSnapshot],
        language: String,
        languageConfidence: Double?,
        loadSeconds: Double,
        decodeSeconds: Double,
        vocabularyApplied: Bool? = nil
    ) {
        self.tokens = tokens
        self.words = words
        self.language = language
        self.languageConfidence = languageConfidence
        self.loadSeconds = loadSeconds
        self.decodeSeconds = decodeSeconds
        self.vocabularyApplied = vocabularyApplied
    }
}

/// Serialisable token snapshot (mirrors FluidToken).
public struct FluidTokenSnapshot: Codable, Sendable {
    public var text: String
    public var start: Double
    public var end: Double
    public var confidence: Float?

    public init(text: String, start: Double, end: Double, confidence: Float? = nil) {
        self.text = text
        self.start = start
        self.end = end
        self.confidence = confidence
    }
}

/// Serialisable word snapshot (mirrors FluidWord).
public struct FluidWordSnapshot: Codable, Sendable {
    public var text: String
    public var start: Double
    public var end: Double
    public var probability: Float

    public init(text: String, start: Double, end: Double, probability: Float) {
        self.text = text
        self.start = start
        self.end = end
        self.probability = probability
    }
}

/// A single entry in `load_times.json` (FluidLoadProbe output).
public struct FluidLoadTimeEntry: Codable, Sendable {
    public var runTag: String
    public var loadSeconds: Double
    public var timestamp: String

    public init(runTag: String, loadSeconds: Double, timestamp: String) {
        self.runTag = runTag
        self.loadSeconds = loadSeconds
        self.timestamp = timestamp
    }
}
