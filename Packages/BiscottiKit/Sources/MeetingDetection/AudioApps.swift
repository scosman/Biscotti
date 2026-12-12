import AudioCapture
import MeetingCatalog

/// The apps in an activity snapshot that are using audio right now, keyed
/// by the bundle ID meeting detection reports for them.
public enum AudioApps {
    /// Bundle IDs of the apps running audio input or output in `snapshot`.
    ///
    /// Helper processes resolve to their parent app (the same resolution
    /// `MeetingDetector` applies before emitting `.started`), so an ID from
    /// this list matches the `DetectedApp.bundleID` detection reports.
    /// Processes without a bundle ID and Biscotti's own processes are
    /// skipped. De-duplicated and sorted by bundle ID, so the list is stable
    /// across repeated reads.
    public static func bundleIDs(
        in snapshot: [AudioProcess],
        selfBundlePrefix: String,
        catalog: any MeetingCatalog
    ) -> [String] {
        let bundleIDs = snapshot
            .filter { $0.isRunningInput || $0.isRunningOutput }
            .compactMap(\.bundleID)
            .filter { !$0.hasPrefix(selfBundlePrefix) }
            .map { catalog.parentBundleID(forHelperBundleID: $0) ?? $0 }
        return Set(bundleIDs).sorted { ($0.lowercased(), $0) < ($1.lowercased(), $1) }
    }
}
