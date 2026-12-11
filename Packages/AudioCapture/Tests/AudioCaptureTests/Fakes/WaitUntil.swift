struct WaitTimeout: Error {}

/// Polls `condition` every 10 ms until it holds; throws `WaitTimeout`
/// after `timeout`.
func waitUntil(timeout: Duration = .seconds(2), _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        guard ContinuousClock.now < deadline else { throw WaitTimeout() }
        try await Task.sleep(for: .milliseconds(10))
    }
}
