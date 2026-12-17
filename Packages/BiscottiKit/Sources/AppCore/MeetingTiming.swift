import Foundation

/// Shared timing constants for meeting-related features.
public enum MeetingTiming {
    /// The +/- window (in seconds) around an event's start time where
    /// "Join & Record" is offered and the hero row is shown.
    /// 15 minutes = 900 seconds.
    public static let joinWindowSeconds: TimeInterval = 15 * 60

    /// How long before an event's start the menu bar offers its
    /// "Join & Record" / "Record" item. 5 minutes = 300 seconds.
    public static let menuBarJoinLeadSeconds: TimeInterval = 5 * 60

    /// How long after an event's start the menu bar still offers its
    /// "Join & Record" / "Record" item. 10 minutes = 600 seconds.
    public static let menuBarJoinGraceSeconds: TimeInterval = 10 * 60
}
