import Foundation
import STTLabCore

/// Per-meeting metrics collected during analysis.
public struct MeetingMetrics: Codable, Sendable {
    public var meetingID: String
    public var durationSeconds: Double
    public var speakerCount: Int
    public var locale: String

    // Engine availability.
    public var challengerStatus: String   // "completed", "failed", "not run", "unsupported locale"
    public var whisperStatus: String
    public var referenceStatus: String

    // WER.
    public var werChallengerVsRef: WERResult?
    public var werWhisperVsRef: WERResult?
    public var werChallengerVsWhisper: WERResult?

    // Tie-break.
    public var tieBreakCounts: TieBreakCounts?
    public var tieBreakRegions: [DisagreementRegion]?

    // Flags.
    public var flags: [String]

    // LLM judgement per meeting.
    public var llmCounts: MeetingLLMCounts?

    // Text quality.
    public var textQualityChallenger: TextQualityResult?
    public var textQualityWhisper: TextQualityResult?
    public var textQualityReference: TextQualityResult?

    // Timing.
    public var timingChallengerVsWhisper: TimingResult?
    public var timingChallengerVsRef: TimingResult?
    public var timingWhisperVsRef: TimingResult?

    // Challenger run stats.
    public var challengerRunStats: RunStats?

    // Speaker metrics.
    public var speakerAgreementCW: SpeakerAgreement?
    public var speakerAgreementCR: SpeakerAgreement?
    public var speakerAgreementWR: SpeakerAgreement?
    public var segmentStatsChallenger: SegmentStats?
    public var segmentStatsWhisper: SegmentStats?
    public var segmentStatsReference: SegmentStats?
    public var speakerDisagreementSample: [SpeakerDisagreementRun]?

    // Speed.
    public var challengerWallSeconds: Double?
    public var whisperWallSeconds: Double?
    public var referenceWallSeconds: Double?
    public var challengerRTF: Double?
    public var whisperRTF: Double?

    // Memory.
    public var challengerMemory: MemoryReport?
    public var whisperMemory: MemoryReport?
    public var diarizationMemory: MemoryReport?

    // Dropped untimed words per engine during speaker alignment.
    public var droppedUntimedChallenger: Int?
    public var droppedUntimedWhisper: Int?
    public var droppedUntimedReference: Int?

    public init(meetingID: String, durationSeconds: Double = 0, speakerCount: Int = 0,
                locale: String = "en_US", challengerStatus: String = "not run",
                whisperStatus: String = "not run", referenceStatus: String = "not run",
                flags: [String] = []) {
        self.meetingID = meetingID
        self.durationSeconds = durationSeconds
        self.speakerCount = speakerCount
        self.locale = locale
        self.challengerStatus = challengerStatus
        self.whisperStatus = whisperStatus
        self.referenceStatus = referenceStatus
        self.flags = flags
    }
}

/// Machine info for report display.
public struct ReportMachine: Codable, Sendable {
    public var name: String       // "home" or "runner"
    public var chip: String
    public var memoryGB: Int
    public var osVersion: String

    public init(name: String, chip: String, memoryGB: Int, osVersion: String) {
        self.name = name
        self.chip = chip
        self.memoryGB = memoryGB
        self.osVersion = osVersion
    }
}

/// Top-level report model: aggregate of per-meeting and overall metrics.
public struct ReportModel: Codable, Sendable {
    // Run info.
    public var bundleID: String
    public var challengerDisplayName: String
    /// True when the challenger runs on the same Mac as Whisper (e.g. Fluid).
    public var challengerSameMachine: Bool
    public var homeMachine: ReportMachine?
    public var runnerMachine: ReportMachine?
    public var referenceModel: String?
    public var referenceZDR: Bool?
    public var referenceTotalCost: Double?

    // Per-meeting.
    public var meetings: [MeetingMetrics]

    // Pooled WER.
    public var pooledWerChallengerVsRef: WERResult?
    public var pooledWerWhisperVsRef: WERResult?
    public var pooledWerChallengerVsWhisper: WERResult?

    // Aggregated tie-break.
    public var overallTieBreakCounts: TieBreakCounts?
    public var tieBreakSample: [DisagreementRegion]?

    // Speed summaries.
    public var medianChallengerRTF: Double?
    public var medianWhisperRTF: Double?

    // Timing summaries.
    public var overallTimingCW: TimingResult?
    public var overallTimingCR: TimingResult?
    public var overallTimingWR: TimingResult?

    // Speaker summaries.
    public var overallSpeakerAgreementCW: SpeakerAgreement?
    public var overallSpeakerAgreementCR: SpeakerAgreement?
    public var overallSpeakerAgreementWR: SpeakerAgreement?

    // Text quality summaries (pooled is not meaningful; per-meeting in the table).

    // LLM judgement (overall).
    public var llmJudgement: LLMJudgement?
    /// Per-meeting LLM counts (keyed by meeting ID).
    public var llmPerMeeting: [String: MeetingLLMCounts]?

    // Caveats.
    public var caveats: [String]

    // Errors.
    public var errors: [String]

    public init(bundleID: String = "", challengerDisplayName: String = "Challenger",
                challengerSameMachine: Bool = false,
                meetings: [MeetingMetrics] = [],
                caveats: [String] = [], errors: [String] = []) {
        self.bundleID = bundleID
        self.challengerDisplayName = challengerDisplayName
        self.challengerSameMachine = challengerSameMachine
        self.meetings = meetings
        self.caveats = caveats
        self.errors = errors
    }
}
