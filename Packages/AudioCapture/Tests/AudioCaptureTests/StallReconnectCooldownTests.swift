import Testing
@testable import AudioCapture

/// The spacing of stall-triggered system reconnects: a base cooldown that
/// doubles while reconnects bring no system audio back.
@Suite("StallReconnectCooldownTests")
struct StallReconnectCooldownTests {
    private static let second: UInt64 = 1_000_000_000
    private static let base = 30 * second
    private static let maximum = 600 * second

    private func makeCooldown() -> StallReconnectCooldown {
        StallReconnectCooldown(base: Self.base, maximum: Self.maximum)
    }

    @Test("No cooldown before the first stall reconnect")
    func inactiveBeforeFirstReconnect() {
        #expect(makeCooldown().isActive(nowNanos: 5 * Self.second, systemLastNonZeroNanos: 0) == false)
    }

    @Test("The base cooldown follows the first stall reconnect")
    func baseCooldownAfterFirstReconnect() {
        var cooldown = makeCooldown()
        let start = 100 * Self.second
        cooldown.recordReconnect(nowNanos: start, systemLastNonZeroNanos: 0)

        #expect(cooldown.isActive(nowNanos: start + 29 * Self.second, systemLastNonZeroNanos: 0))
        #expect(cooldown.isActive(nowNanos: start + Self.base, systemLastNonZeroNanos: 0) == false)
    }

    @Test("Each reconnect that brings no system audio back doubles the cooldown, up to the maximum")
    func unrecoveredReconnectsBackOff() {
        var cooldown = makeCooldown()
        var now = 100 * Self.second
        var cooldowns: [UInt64] = []
        for _ in 0 ..< 8 {
            cooldown.recordReconnect(nowNanos: now, systemLastNonZeroNanos: 0)
            let next = cooldown.cooldownNanos(systemLastNonZeroNanos: 0)
            cooldowns.append(next / Self.second)
            now += next
        }
        #expect(cooldowns == [30, 60, 120, 240, 480, 600, 600, 600])
    }

    @Test("System audio after a stall reconnect resets the backoff")
    func recoveryResetsBackoff() {
        var cooldown = makeCooldown()
        let first = 100 * Self.second
        cooldown.recordReconnect(nowNanos: first, systemLastNonZeroNanos: 0)
        let second = first + Self.base
        cooldown.recordReconnect(nowNanos: second, systemLastNonZeroNanos: 0)
        #expect(cooldown.cooldownNanos(systemLastNonZeroNanos: 0) == 2 * Self.base)

        // Audio came back after the second reconnect: the base applies again,
        // and the next stall reconnect starts a new streak.
        let audible = second + 5 * Self.second
        #expect(cooldown.cooldownNanos(systemLastNonZeroNanos: audible) == Self.base)
        #expect(cooldown.isActive(nowNanos: second + Self.base, systemLastNonZeroNanos: audible) == false)

        cooldown.recordReconnect(nowNanos: second + Self.base, systemLastNonZeroNanos: audible)
        #expect(cooldown.unrecoveredReconnects == 1)
        #expect(cooldown.cooldownNanos(systemLastNonZeroNanos: audible) == Self.base)
    }

    @Test("A maximum below the base is raised to the base")
    func maximumIsAtLeastBase() {
        var cooldown = StallReconnectCooldown(base: Self.base, maximum: Self.second)
        cooldown.recordReconnect(nowNanos: Self.second, systemLastNonZeroNanos: 0)
        cooldown.recordReconnect(nowNanos: 2 * Self.second, systemLastNonZeroNanos: 0)
        #expect(cooldown.cooldownNanos(systemLastNonZeroNanos: 0) == Self.base)
    }
}
