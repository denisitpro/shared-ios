import Foundation

/// Wrong-PIN throttle schedule: the first `freeFailures` wrong PINs in a row cost nothing, the next
/// one pauses PIN entry for `delays[0]`, each further one for the next delay, and the last delay
/// repeats from then on. Never a data wipe. A correct PIN, a successful biometric check or a
/// device-passcode recovery resets the count.
public struct PINThrottlePolicy: Equatable, Sendable {
    public var freeFailures: Int
    public var delays: [TimeInterval]

    public init(freeFailures: Int = 4, delays: [TimeInterval]) {
        precondition(!delays.isEmpty, "PINThrottlePolicy needs at least one delay")
        self.freeFailures = max(0, freeFailures)
        self.delays = delays
    }

    /// 30 s, 1 min, 5 min, 15 min, then 1 h for every further wrong PIN (sigma-tracker's schedule).
    public static let escalating = PINThrottlePolicy(delays: [30, 60, 5 * 60, 15 * 60, 60 * 60])
    /// 30 s, 1 min, then 5 min for every further wrong PIN, never longer (finsumo's schedule).
    public static let capped = PINThrottlePolicy(delays: [30, 60, 5 * 60])

    /// The pause after `failures` consecutive wrong PINs, or nil while still free.
    public func delay(afterFailures failures: Int) -> TimeInterval? {
        guard failures > freeFailures else { return nil }
        return delays[min(failures - freeFailures - 1, delays.count - 1)]
    }

    /// How many more wrong PINs fit before a pause starts (the last of them starts it).
    public func attemptsBeforePause(afterFailures failures: Int) -> Int {
        max(freeFailures + 1 - failures, 0)
    }

    /// The part of the current pause still to serve at `uptime`, or nil when PIN entry is open.
    ///
    /// The time served is measured on the monotonic uptime clock, never the wall clock, so moving
    /// the system date neither skips nor stretches a pause. Uptime restarts at a reboot; a stamp from
    /// a previous boot then counts only this boot's uptime as served, a lower bound of the real time,
    /// so reboot plus clock change cannot skip a pause either (at worst the owner waits one full
    /// pause again).
    public func remaining(_ state: PINThrottleState, uptime: TimeInterval) -> TimeInterval? {
        guard let delay = delay(afterFailures: state.failedAttempts),
              let started = state.lockStartedAtUptime else { return nil }
        let served = uptime >= started ? uptime - started : uptime
        let left = delay - served
        return left > 0 ? left : nil
    }
}

/// Wrong-PIN bookkeeping, stored next to the PIN in the Keychain (not `UserDefaults`), so neither a
/// relaunch nor deleting the app's preferences hands out a fresh set of free guesses.
///
/// Field names match sigma-tracker's existing Keychain item, so its stored state keeps counting.
public struct PINThrottleState: Codable, Equatable, Sendable {
    public var failedAttempts: Int
    /// Wall-clock end of the current pause. Informational only: the pause itself is judged by
    /// `lockStartedAtUptime`. A record carrying only this (sigma-tracker before its #1132) is
    /// re-stamped on read.
    public var lockedUntil: Date?
    /// `MonotonicClock.uptime()` when the current pause started.
    public var lockStartedAtUptime: TimeInterval?

    public init(failedAttempts: Int = 0, lockedUntil: Date? = nil, lockStartedAtUptime: TimeInterval? = nil) {
        self.failedAttempts = failedAttempts
        self.lockedUntil = lockedUntil
        self.lockStartedAtUptime = lockStartedAtUptime
    }
}

public enum MonotonicClock {
    /// Seconds on a clock that keeps running while the device sleeps and ignores wall-clock changes
    /// (`CLOCK_MONOTONIC_RAW`); restarts at boot.
    @Sendable public static func uptime() -> TimeInterval {
        TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000
    }
}
