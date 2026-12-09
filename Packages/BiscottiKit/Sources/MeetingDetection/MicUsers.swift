import AudioCapture
import CoreAudio
import Foundation
import MeetingCatalog

/// One process holding the microphone in an activity snapshot.
public struct MicUser: Sendable, Hashable {
    public let bundleID: String?
    public let pid: pid_t
    /// Core Audio process object ID — the ID AudioCapture's
    /// `ProcessActivity` log lines use, so the two logs can be correlated.
    public let objectID: AudioObjectID

    public init(bundleID: String?, pid: pid_t, objectID: AudioObjectID) {
        self.bundleID = bundleID
        self.pid = pid
        self.objectID = objectID
    }

    init(_ process: AudioProcess) {
        self.init(bundleID: process.bundleID, pid: process.pid, objectID: process.id)
    }

    /// `com.google.Chrome pid=123 obj=45`; a missing bundle ID reads `<no bundle ID>`.
    public var logDescription: String {
        "\(bundleID ?? "<no bundle ID>") pid=\(pid) obj=\(objectID)"
    }
}

/// A snapshot's mic users, split into the non-self set that drives
/// `.allMicUsersStopped` / `.micUsersResumed` and the processes ignored
/// for that count. Each list is sorted by pid, then object ID.
public struct MicUserClassification: Sendable, Equatable {
    /// Counted mic users: everything that is neither Biscotti itself nor
    /// an ignored Apple system service. A nil bundle ID counts here.
    public var nonSelf: [MicUser]
    /// Biscotti's own processes (bundle ID starts with the self prefix).
    public var ignoredSelf: [MicUser]
    /// `com.apple.*` processes the catalog does not know as meeting apps.
    public var ignoredSystemServices: [MicUser]

    public init(
        nonSelf: [MicUser] = [],
        ignoredSelf: [MicUser] = [],
        ignoredSystemServices: [MicUser] = []
    ) {
        self.nonSelf = nonSelf
        self.ignoredSelf = ignoredSelf
        self.ignoredSystemServices = ignoredSystemServices
    }

    // Design decision: we use a catalog-driven denylist for Apple system
    // services on the mic-stop path. Any process whose bundleID starts with
    // "com.apple." is IGNORED for mic-user counting UNLESS the catalog
    // recognises it as a meeting app (e.g. FaceTime, avconferenced, Safari,
    // WebKit.GPU).
    //
    // Root cause: com.apple.CoreSpeech (and similar system daemons) holds
    // the mic for voice isolation / Siri / dictation and drops it during
    // Bluetooth device transitions (e.g. AirPods switch). That drop causes
    // a false >=1->0 transition that fires allMicUsersStopped while a real
    // meeting is still active.
    //
    // Alternative considered (Option 1 — symmetric start/stop using catalog
    // only): count only catalog-recognised apps on BOTH the start and stop
    // paths. Rejected because allMicUsersStopped is a secondary safety-net
    // signal for non-catalogued meeting apps — narrowing its scope to
    // catalog-only apps would defeat its purpose. The denylist approach
    // preserves broad non-Apple coverage (any third-party app still counts)
    // while filtering the known-noisy Apple system services.

    /// Classifies every input-running process in `snapshot`.
    public init(
        snapshot: [AudioProcess],
        selfBundlePrefix: String,
        catalog: any MeetingCatalog
    ) {
        self.init()
        let micProcesses = snapshot
            .filter(\.isRunningInput)
            .sorted { ($0.pid, $0.id) < ($1.pid, $1.id) }

        for process in micProcesses {
            let user = MicUser(process)
            guard let bundleID = process.bundleID else {
                // nil bundleID -- conservatively counted as non-self.
                nonSelf.append(user)
                continue
            }
            if bundleID.hasPrefix(selfBundlePrefix) {
                ignoredSelf.append(user)
            } else if bundleID.hasPrefix("com.apple."), !catalog.isMeetingApp(bundleID: bundleID) {
                ignoredSystemServices.append(user)
            } else {
                nonSelf.append(user)
            }
        }
    }
}

/// A change in the set of non-self mic users between two snapshots.
public struct MicUsersChange: Sendable, Equatable {
    public enum Kind: String, Sendable {
        /// ≥1 → 0: the last non-self mic user went away.
        case dropped
        /// 0 → ≥1: non-self mic users appeared.
        case appeared
        /// ≥1 → ≥1 with different members (e.g. one process replaced another).
        case changed
    }

    /// The non-self mic users before this change.
    public let previous: [MicUser]
    /// The full classification of the snapshot that caused the change.
    public let current: MicUserClassification

    public init(previous: [MicUser], current: MicUserClassification) {
        self.previous = previous
        self.current = current
    }

    public var kind: Kind {
        if current.nonSelf.isEmpty { return .dropped }
        if previous.isEmpty { return .appeared }
        return .changed
    }
}
