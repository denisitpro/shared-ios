import Foundation

/// Everything app-specific about the lock: preference keys (so each app keeps its existing stored
/// values), the system prompt reasons, the re-lock default, the throttle schedule, the optional
/// launch-time offer and a one-time import of an older throttle.
public struct AppLockConfiguration {
    /// `UserDefaults` keys. Point them at the app's existing keys to keep its stored values.
    public struct Keys: Sendable {
        /// Bool: the lock is on. finsumo `appLockEnabled`, sigma-tracker
        /// `app.sigma9.SigmaTracker.appLockEnabled`.
        public var enabled: String
        /// Bool, absent = on: Face ID / Touch ID may unlock (the PIN always can).
        public var biometryEnabled: String
        /// Int seconds in the background before a re-lock; absent = `defaultGracePeriod`.
        public var gracePeriod: String

        public init(enabled: String, biometryEnabled: String, gracePeriod: String) {
            self.enabled = enabled
            self.biometryEnabled = biometryEnabled
            self.gracePeriod = gracePeriod
        }
    }

    /// The `localizedReason` strings of the system prompts (read when the prompt is raised, so a
    /// runtime language switch applies).
    public struct Reasons {
        public var unlock: @MainActor () -> String
        public var enableBiometry: @MainActor () -> String
        public var recovery: @MainActor () -> String

        public init(unlock: @escaping @MainActor () -> String,
                    enableBiometry: @escaping @MainActor () -> String,
                    recovery: @escaping @MainActor () -> String) {
            self.unlock = unlock
            self.enableBiometry = enableBiometry
            self.recovery = recovery
        }
    }

    /// A skippable "protect your data" offer raised on a COLD LAUNCH only, while the lock is off,
    /// the offer has not been answered, and `hasUserData()` says there is something to protect
    /// (sigma-tracker's #634; the data probe itself stays in the app).
    public struct LaunchOffer {
        /// Bool: the offer was answered (set up or "Not now").
        public var answeredKey: String
        public var hasUserData: @MainActor () -> Bool

        public init(answeredKey: String, hasUserData: @escaping @MainActor () -> Bool) {
            self.answeredKey = answeredKey
            self.hasUserData = hasUserData
        }
    }

    /// A throttle an older app version kept in `UserDefaults` (finsumo:
    /// `appLockFailedPINAttempts` Int, `appLockPINPausedUntil` Double seconds since 1970). Imported
    /// once into the store when it holds no failures yet, then removed from `UserDefaults`, so
    /// updating the app does not hand out fresh guesses or end a running pause.
    public struct LegacyDefaultsThrottle: Sendable {
        public var failedAttemptsKey: String
        public var pausedUntilKey: String

        public init(failedAttemptsKey: String, pausedUntilKey: String) {
            self.failedAttemptsKey = failedAttemptsKey
            self.pausedUntilKey = pausedUntilKey
        }
    }

    public var keys: Keys
    public var reasons: Reasons
    /// Seconds in the background before coming back locked, used until the user picks one.
    /// Inclusive: exactly this long re-locks. 0 = every return from the background.
    public var defaultGracePeriod: TimeInterval
    public var throttle: PINThrottlePolicy
    public var launchOffer: LaunchOffer?
    public var legacyThrottle: LegacyDefaultsThrottle?

    public init(
        keys: Keys,
        reasons: Reasons,
        defaultGracePeriod: TimeInterval,
        throttle: PINThrottlePolicy = .escalating,
        launchOffer: LaunchOffer? = nil,
        legacyThrottle: LegacyDefaultsThrottle? = nil
    ) {
        self.keys = keys
        self.reasons = reasons
        self.defaultGracePeriod = max(0, defaultGracePeriod)
        self.throttle = throttle
        self.launchOffer = launchOffer
        self.legacyThrottle = legacyThrottle
    }
}

/// Re-lock choices for a Settings picker (sigma-tracker's list). The raw value is seconds, the
/// same Int the controller persists, so any value may also be set directly.
public enum AppLockGracePeriod: Int, CaseIterable, Identifiable, Sendable {
    case immediately = 0
    case oneMinute = 60
    case fiveMinutes = 300
    case tenMinutes = 600
    case fifteenMinutes = 900
    case oneHour = 3600

    public var id: Int { rawValue }
    public var seconds: TimeInterval { TimeInterval(rawValue) }
}
