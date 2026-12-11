import AppCore
import Foundation

// MARK: - Ignored Apps actions

public extension SettingsViewModel {
    /// How often the Ignored Apps sheet re-reads the apps using audio.
    nonisolated static let addableAudioAppsPollInterval: Duration = .seconds(1)

    /// "None", "1 app", or "N apps" for the ignored-apps list.
    var ignoredAppsCountLabel: String {
        switch ignoredMeetingApps.count {
        case 0: "None"
        case 1: "1 app"
        case let count: "\(count) apps"
        }
    }

    /// Subtitle of the Settings "Ignored Apps" row.
    var ignoredAppsSubtitle: String {
        "These apps won\u{2019}t trigger meeting notifications: \(ignoredAppsCountLabel)"
    }

    /// Adds an app to the ignore list. No-op if it is already ignored.
    func addIgnoredApp(_ bundleID: String) async {
        guard !ignoredMeetingApps.contains(bundleID) else { return }
        addableAudioApps.removeAll { $0 == bundleID }
        await saveIgnoredApps(ignoredMeetingApps + [bundleID])
    }

    /// Removes an app from the ignore list. No-op if it is not ignored.
    /// Re-reads the apps using audio so a removed app that is still playing
    /// reappears under "Add App to Ignore List" right away.
    func removeIgnoredApp(_ bundleID: String) async {
        guard ignoredMeetingApps.contains(bundleID) else { return }
        await saveIgnoredApps(ignoredMeetingApps.filter { $0 != bundleID })
        await refreshAddableAudioApps()
    }

    /// Re-reads the apps using audio right now, minus those already ignored.
    func refreshAddableAudioApps() async {
        let playing = await appCore.currentAudioAppBundleIDs()
        let addable = playing.filter { !ignoredMeetingApps.contains($0) }
        // Assign only on change: the sheet polls every second, and an
        // unchanged list should not re-render its rows.
        if addable != addableAudioApps {
            addableAudioApps = addable
        }
    }

    /// Refreshes `addableAudioApps` every `interval` until the calling task
    /// is cancelled. The sheet runs this from `.task`, so polling stops
    /// when the sheet is dismissed.
    func pollAddableAudioApps(
        every interval: Duration = addableAudioAppsPollInterval
    ) async {
        while !Task.isCancelled {
            await refreshAddableAudioApps()
            try? await Task.sleep(for: interval)
        }
    }

    /// Persists the list with an optimistic update (reverted on failure) and
    /// posts `.ignoredMeetingAppsDidChange` so AppCore applies it live.
    private func saveIgnoredApps(_ updated: [String]) async {
        let previous = ignoredMeetingApps
        ignoredMeetingApps = updated
        do {
            try await appCore.store.updateSettings { settings in
                settings.ignoredMeetingApps = updated
            }
            NotificationCenter.default.post(
                name: .ignoredMeetingAppsDidChange,
                object: nil
            )
        } catch {
            ignoredMeetingApps = previous
        }
    }
}
