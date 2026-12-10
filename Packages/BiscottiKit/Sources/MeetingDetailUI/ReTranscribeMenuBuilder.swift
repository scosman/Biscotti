import Transcription
import TranscriptionService

/// A single item in the Re-transcribe engine submenu.
public struct ReTranscribeMenuItem: Equatable, Identifiable, Sendable {
    /// The engine this item represents.
    public let engine: SpeechEngine

    /// Display title including parenthetical reason or current marker.
    public let title: String

    /// Whether the item can be selected (engine is ready, no job in flight).
    public let isEnabled: Bool

    public var id: SpeechEngine {
        engine
    }
}

/// Builds the Re-transcribe submenu items from engine state.
///
/// Pure and testable: no dependencies on managers or views. Produces
/// four items in sheet order (Cohere, Parakeet, Apple, Whisper).
public enum ReTranscribeMenuBuilder {
    /// Builds the submenu items in `SpeechEnginePolicy.sheetOrder`.
    ///
    /// - Parameters:
    ///   - engineStates: Per-engine download state.
    ///   - appleAvailability: Current Apple Speech availability.
    ///   - currentEngine: The engine that produced the meeting's newest
    ///     transcript version, or nil when no versions exist.
    /// - Returns: Four items in sheet order.
    public static func items(
        engineStates: [SpeechEngine: EngineDownloadState],
        appleAvailability: AppleSpeechAvailability,
        currentEngine: SpeechEngine?
    ) -> [ReTranscribeMenuItem] {
        SpeechEnginePolicy.sheetOrder.map { engine in
            buildItem(
                engine: engine,
                state: engineStates[engine] ?? .notDownloaded,
                appleAvailability: appleAvailability,
                isCurrent: currentEngine == engine
            )
        }
    }

    // MARK: - Private

    private static func buildItem(
        engine: SpeechEngine,
        state: EngineDownloadState,
        appleAvailability: AppleSpeechAvailability,
        isCurrent: Bool
    ) -> ReTranscribeMenuItem {
        let baseName = SpeechEngineDisplay.name(engine)

        // Apple-specific unavailability reasons take priority
        if engine == .apple {
            switch appleAvailability {
            case .requiresOSUpdate:
                return ReTranscribeMenuItem(
                    engine: engine,
                    title: "\(baseName) (requires macOS 26)",
                    isEnabled: false
                )
            case .unavailable:
                return ReTranscribeMenuItem(
                    engine: engine,
                    title: "\(baseName) (not available on this Mac)",
                    isEnabled: false
                )
            case .available:
                break
            }
        }

        // Download state reasons
        if let reason = downloadReason(state) {
            return ReTranscribeMenuItem(
                engine: engine,
                title: "\(baseName) (\(reason))",
                isEnabled: false
            )
        }

        // Ready
        let suffix = isCurrent ? " (current transcription)" : ""
        return ReTranscribeMenuItem(
            engine: engine,
            title: "\(baseName)\(suffix)",
            isEnabled: true
        )
    }

    /// Maps a non-ready download state to a parenthetical reason string.
    /// Returns nil when the engine is downloaded (ready).
    private static func downloadReason(
        _ state: EngineDownloadState
    ) -> String? {
        switch state {
        case .notDownloaded:
            "not downloaded"
        case .downloading, .preparing:
            "downloading\u{2026}"
        case .failed:
            "download failed"
        case .downloaded:
            nil
        }
    }
}
