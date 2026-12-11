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
        await editIgnoredApps { apps in
            if !apps.contains(bundleID) {
                apps.append(bundleID)
            }
        }
    }

    /// Removes an app from the ignore list. No-op if it is not ignored.
    /// Re-reads the apps using audio so a removed app that is still playing
    /// reappears under "Add App to Ignore List" right away.
    func removeIgnoredApp(_ bundleID: String) async {
        guard ignoredMeetingApps.contains(bundleID) else { return }
        await editIgnoredApps { apps in
            apps.removeAll { $0 == bundleID }
        }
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
        every interval: Duration = SettingsViewModel.addableAudioAppsPollInterval
    ) async {
        while !Task.isCancelled {
            await refreshAddableAudioApps()
            try? await Task.sleep(for: interval)
        }
    }

    /// Queues `edit` behind any edit still in flight and waits for it.
    /// The sheet starts a task per button press, so without the queue a
    /// failed edit's rollback could overwrite a later edit's result.
    private func editIgnoredApps(
        _ edit: @escaping @Sendable (inout [String]) -> Void
    ) async {
        let previousEdit = ignoredAppsEdit
        let thisEdit = Task {
            await previousEdit?.value
            await applyIgnoredAppsEdit(edit)
        }
        ignoredAppsEdit = thisEdit
        await thisEdit.value
    }

    /// Applies `edit` optimistically, then to the stored list, adopting the
    /// stored result (so a list that failed to load is never overwritten)
    /// and posting `.ignoredMeetingAppsDidChange` so AppCore applies it
    /// live. Reverts the optimistic update if the save fails.
    private func applyIgnoredAppsEdit(
        _ edit: @Sendable (inout [String]) -> Void
    ) async {
        let previous = ignoredMeetingApps
        edit(&ignoredMeetingApps)
        do {
            let saved = try await appCore.store.updateSettings { settings in
                edit(&settings.ignoredMeetingApps)
            }
            ignoredMeetingApps = saved.ignoredMeetingApps
            NotificationCenter.default.post(
                name: .ignoredMeetingAppsDidChange,
                object: nil
            )
        } catch {
            ignoredMeetingApps = previous
        }
    }
}
