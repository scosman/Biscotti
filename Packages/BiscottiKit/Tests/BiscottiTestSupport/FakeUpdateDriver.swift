import AppCore

/// Records what `AppUpdates` asks the updater to do.
@MainActor
public final class FakeUpdateDriver: AppUpdateDriver {
    public private(set) var startCount = 0
    public private(set) var checkCount = 0
    public var automaticallyChecksForUpdates: Bool

    public init(automaticallyChecksForUpdates: Bool = true) {
        self.automaticallyChecksForUpdates = automaticallyChecksForUpdates
    }

    public func start() {
        startCount += 1
    }

    public func checkForUpdates() {
        checkCount += 1
    }
}
