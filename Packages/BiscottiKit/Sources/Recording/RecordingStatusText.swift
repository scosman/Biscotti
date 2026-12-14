import AudioCapture

/// User-facing text for the capture status while recording.
public enum RecordingStatusText {
    /// The short serious-issue string shown beside the sidebar's "Recording"
    /// subtitle and the menu bar icon, or `nil` when there is nothing serious.
    ///
    /// When several issues apply, the highest priority wins: a long reconnect
    /// (reconnecting with a `no…Audio` warning, which the recorder raises after
    /// 5 s), then no mic audio, a silent mic, and no Mac audio. A short
    /// reconnect and `silentSystemAudio` (nothing playing) are not serious.
    public static func seriousNote(
        pipelineState: PipelineState,
        warnings: CaptureWarnings
    ) -> String? {
        let noAudio = !warnings.isDisjoint(with: [.noMicAudio, .noSystemAudio])
        if pipelineState == .reconnecting, noAudio {
            return "Reconnecting audio\u{2026}"
        }
        if warnings.contains(.noMicAudio) {
            return "No mic audio"
        }
        if warnings.contains(.silentMicAudio) {
            return "Mic is silent"
        }
        if warnings.contains(.noSystemAudio) {
            return "No Mac audio"
        }
        return nil
    }
}
