import Foundation

/// One unified-log line from the audiocapture subsystem.
public struct LogLine: Sendable, Equatable {
    /// Seconds since the scenario's recording started (negative just before).
    public let time: TimeInterval
    public let category: String
    public let message: String

    public init(time: TimeInterval, category: String, message: String) {
        self.time = time
        self.category = category
        self.message = message
    }
}

/// A capture track, as the supervisor's log names it.
public enum CaptureTrack: String, Sendable, CaseIterable {
    case mic
    case system
}

/// A log line the scenario checks care about, parsed from the message
/// formats in `RouteSupervisor.swift`, `CoreAudioEventSource.swift`,
/// `MicCaptureSession.swift`, `SystemGapFillWriter.swift` and
/// `LiveMicCaptureEngine.swift` (`Packages/AudioCapture`).
public enum SupervisorLogEvent: Sendable, Equatable {
    /// `Reconnect <track> start: mode=<m> reason=<r> attempt=<n>`
    case reconnectStart(CaptureTrack, reason: String)
    /// `Reconnect <track> recovered after <s>s, <n> attempt(s)`
    case reconnectRecovered(CaptureTrack)
    /// `Poke: <reason> structural=[…] mode=…`
    case poke(reason: String)
    /// `Mic gap fill: <s>s (…)` / `System gap fill: <s>s (…)`
    case gapFill(CaptureTrack, seconds: Double)
    /// `Listener failed: <name>; retrying at each check`
    case listenerFailed(name: String)
    /// `Listener recovered: <name>`
    case listenerRecovered(name: String)
    /// `Mic output rate request: …`
    case micOutputRateRequest
    /// `First mic buffer delivered -- anchor=<s>s`: the mic track's t = 0
    /// (also logged again by each mic rebuild).
    case firstMicBuffer

    /// Parses one log message; nil for lines the checks ignore.
    public init?(message: String) {
        if let rest = message.dropPrefix("Reconnect ") {
            guard let event = Self.reconnect(rest) else { return nil }
            self = event
        } else if let rest = message.dropPrefix("Poke: ") {
            guard let range = rest.range(of: " structural=[") else { return nil }
            self = .poke(reason: String(rest[..<range.lowerBound]))
        } else if let rest = message.dropPrefix("Mic gap fill: "), let seconds = Self.seconds(rest) {
            self = .gapFill(.mic, seconds: seconds)
        } else if let rest = message.dropPrefix("System gap fill: "), let seconds = Self.seconds(rest) {
            self = .gapFill(.system, seconds: seconds)
        } else if let rest = message.dropPrefix("Listener failed: ") {
            let name = rest.components(separatedBy: ";").first ?? rest
            self = .listenerFailed(name: name)
        } else if let rest = message.dropPrefix("Listener recovered: ") {
            self = .listenerRecovered(name: rest)
        } else if message.hasPrefix("Mic output rate request:") {
            self = .micOutputRateRequest
        } else if message.hasPrefix("First mic buffer delivered") {
            self = .firstMicBuffer
        } else {
            return nil
        }
    }

    /// `<track> start: … reason=<r> attempt=<n>` or `<track> recovered …`.
    private static func reconnect(_ rest: String) -> SupervisorLogEvent? {
        let words = rest.split(separator: " ", maxSplits: 1)
        guard words.count == 2, let track = CaptureTrack(rawValue: String(words[0])) else { return nil }
        let tail = String(words[1])
        if tail.hasPrefix("start:") {
            guard let reasonStart = tail.range(of: " reason="),
                  let attempt = tail.range(of: " attempt=", options: .backwards),
                  reasonStart.upperBound <= attempt.lowerBound
            else { return nil }
            return .reconnectStart(track, reason: String(tail[reasonStart.upperBound ..< attempt.lowerBound]))
        }
        return tail.hasPrefix("recovered") ? .reconnectRecovered(track) : nil
    }

    /// The number before the first `s` in `0.512s (12288 frames)`.
    private static func seconds(_ text: String) -> Double? {
        guard let end = text.firstIndex(of: "s") else { return nil }
        return Double(text[..<end])
    }
}

private extension String {
    func dropPrefix(_ prefix: String) -> String? {
        hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil
    }
}

/// The audiocapture log of one scenario recording, with the queries the
/// scenario checks use.
public struct SupervisorLog: Sendable, Equatable {
    public struct TimedEvent: Sendable, Equatable {
        public let time: TimeInterval
        public let event: SupervisorLogEvent
    }

    /// Reconnect reasons that follow a default-device change — the ones the
    /// flap rule counts against the pokes (`hardware_debugging_workflow.md` §8).
    public static let deviceChangeReasons: Set = [
        "structural poke",
        "structural poke while waiting for audio",
        "default device switched"
    ]

    public let lines: [LogLine]
    public let events: [TimedEvent]

    public init(lines: [LogLine]) {
        self.lines = lines
        events = lines.compactMap { line in
            SupervisorLogEvent(message: line.message).map { TimedEvent(time: line.time, event: $0) }
        }
    }

    /// The reasons of `track`'s reconnect attempts at or after `after`, in order.
    public func reconnectReasons(_ track: CaptureTrack, after: TimeInterval = -.infinity) -> [String] {
        events.compactMap { timed in
            guard timed.time >= after, case let .reconnectStart(eventTrack, reason) = timed.event,
                  eventTrack == track
            else { return nil }
            return reason
        }
    }

    /// When each poke with `reason` arrived, in order.
    public func pokeTimes(_ reason: String) -> [TimeInterval] {
        events.compactMap { timed in
            guard case let .poke(pokeReason) = timed.event, pokeReason == reason else { return nil }
            return timed.time
        }
    }

    /// Tracks whose latest reconnect at or after `after` has no later
    /// `recovered` line: still recovering when the recording stopped.
    public func unrecoveredTracks(after: TimeInterval = -.infinity) -> [CaptureTrack] {
        CaptureTrack.allCases.filter { track in
            var recovering = false
            for timed in events where timed.time >= after {
                switch timed.event {
                case let .reconnectStart(eventTrack, _) where eventTrack == track: recovering = true
                case let .reconnectRecovered(eventTrack) where eventTrack == track: recovering = false
                default: break
                }
            }
            return recovering
        }
    }

    /// Whether `track` logged a `recovered` line at or after `after`.
    public func recovered(_ track: CaptureTrack, after: TimeInterval) -> Bool {
        events.contains { $0.time >= after && $0.event == .reconnectRecovered(track) }
    }

    /// The gap-fill lengths (seconds) of `track`, in order.
    public func gapFills(_ track: CaptureTrack) -> [Double] {
        events.compactMap { timed in
            guard case let .gapFill(eventTrack, seconds) = timed.event, eventTrack == track else { return nil }
            return seconds
        }
    }

    /// Listeners whose latest `Listener failed` has no later `Listener recovered`.
    public var unresolvedListenerFailures: [String] {
        var failed: [String] = []
        for timed in events {
            switch timed.event {
            case let .listenerFailed(name) where !failed.contains(name): failed.append(name)
            case let .listenerRecovered(name): failed.removeAll { $0 == name }
            default: break
            }
        }
        return failed
    }

    /// When the tracks' t = 0 was, in recording time: the last
    /// `First mic buffer delivered` line at or before recording start (the
    /// recording's start is taken once `start()` returns, a little after the
    /// first mic buffer). 0 when the line is missing.
    ///
    /// Track time = recording time − `trackStart`.
    public var trackStart: TimeInterval {
        events.last { $0.time <= 0 && $0.event == .firstMicBuffer }?.time ?? 0
    }

    /// How many `Mic output rate request` lines there are.
    public var micOutputRateRequests: Int {
        events.count(where: { $0.event == .micOutputRateRequest })
    }

    /// The lines worth reading: the Supervisor category plus every parsed
    /// event (gap fills, the mic's output-rate request), each prefixed with
    /// its time since recording start. The latest `limit` lines are kept.
    public func excerpt(limit: Int = 80) -> String {
        let relevant = lines.filter { line in
            line.category == "Supervisor" || SupervisorLogEvent(message: line.message) != nil
        }
        let kept = relevant.suffix(limit)
        var text = kept.map { line in
            String(format: "%+8.2fs ", line.time) + "[\(line.category)] \(line.message)"
        }
        if relevant.count > kept.count {
            text.insert("(\(relevant.count - kept.count) earlier lines omitted)", at: 0)
        }
        return text.joined(separator: "\n")
    }
}
