import Foundation
import Observation

/// The app's lifecycle phase as the lock sees it: a Foundation mirror of SwiftUI's `ScenePhase`
/// (`AppLockScenePhase(_ scenePhase:)` converts), so the controller is testable without SwiftUI.
public enum AppLockScenePhase: Sendable {
    case active, inactive, background
}

/// Result of checking a PIN.
public enum PINCheck: Equatable, Sendable {
    case accepted
    /// Wrong; `attemptsBeforePause` more wrong PINs fit before a pause starts.
    case wrong(attemptsBeforePause: Int)
    /// PIN entry is paused (this entry was refused unchecked and uncounted, or this wrong PIN
    /// started the pause).
    case paused(remaining: TimeInterval)
    /// The Keychain could not answer; not counted against the user.
    case unavailable
    /// No usable PIN is stored (missing or unreadable record). On the lock screen this starts
    /// recovery; it never unlocks.
    case notSet
}

/// Proof that the owner just passed the PIN or biometrics, required by the Settings actions that
/// weaken or replace the lock (`changePIN`, `disableLock`). Only the controller that issued it
/// accepts it, for `AppLockController.proofLifetime` seconds.
public struct AppLockProof: Sendable {
    fileprivate let issuer: UUID
    fileprivate let issuedAtUptime: TimeInterval
}

public enum PINAuthorization: Sendable {
    case authorized(AppLockProof)
    case denied(PINCheck)
}

/// App lock: a 4-digit PIN, with Face ID / Touch ID as an optional shortcut and the device passcode
/// as the recovery path. One `@MainActor @Observable` model the app's lock screen renders.
///
/// Rules worth knowing before changing this (each is the stronger of finsumo's and sigma-tracker's
/// former behaviours; the README lists the differences):
/// - **Never locked out, never silently unlocked.** A lock that is on without a usable PIN (a
///   device restored from a backup, the Keychain item gone or unreadable) goes to `.recovery`: prove
///   the device owner (biometry or the device passcode), then choose a new PIN. A device with no
///   owner authentication at all goes straight to choosing one. A Keychain that merely cannot answer
///   right now is NOT "no PIN": the PIN pad stays, and entries are not counted.
/// - **Biometry never dead-ends.** Any failure, cancel, fallback tap or missing biometry lands on
///   the PIN pad. The automatic prompt runs only while the scene is `.active` (`shouldAutoPrompt`).
/// - **Re-lock after `.background` for at least `gracePeriod`**, measured on the monotonic uptime
///   clock, so setting the system date back cannot skip a re-lock. `.inactive` alone (Control
///   Center, a system alert, the Face ID sheet itself) never re-locks. A cold launch with the lock
///   on always starts locked. A return while already locked keeps the current step.
/// - **Privacy cover** while `.inactive`/`.background` (lock on only), so the app-switcher snapshot
///   shows nothing.
/// - **Wrong-PIN throttle** in the Keychain, on uptime (`PINThrottlePolicy`). Settings' current-PIN
///   checks count too. A Keychain that refuses the throttle write never resets the count for this
///   process.
/// - **Settings actions that weaken the lock need an `AppLockProof`** (PIN or biometrics, fresh).
@MainActor
@Observable
public final class AppLockController {
    /// What the lock screen shows.
    public enum Step: Equatable, Sendable {
        case unlocked
        /// The automatic biometric prompt is pending or running. Apps may show the PIN pad here
        /// already (sigma-tracker) or a plain lock state (finsumo); a PIN submitted now is accepted.
        case biometric
        case pin
        /// Proving the device owner before a new PIN can be chosen (lock on without a usable PIN).
        /// `recoveryFailed` turns on after a failed or cancelled attempt: show a retry button.
        case recovery
        /// Choose a new PIN (create -> confirm, `newPINStep`) before any content is shown.
        case newPIN
        /// The skippable launch offer (`AppLockConfiguration.LaunchOffer`).
        case setupOffer
    }

    /// The message line under the PIN pad after a rejected entry.
    public enum Feedback: Equatable, Sendable {
        case incorrect(attemptsBeforePause: Int)
        case mismatch
        case saveFailed
        case keychainUnavailable
    }

    /// How long an `AppLockProof` stays valid.
    public static let proofLifetime: TimeInterval = 120

    public private(set) var isEnabled = false
    public private(set) var isBiometryEnabled = true
    public private(set) var gracePeriod: TimeInterval
    public private(set) var step: Step = .unlocked
    public private(set) var isPrivacyCovered = false
    public private(set) var isAuthenticating = false
    public private(set) var isSceneActive = false
    public private(set) var recoveryFailed = false
    public private(set) var feedback: Feedback?
    private var newPINFlow = PINSetupFlow()

    /// Content must stay hidden (any step but `.unlocked`).
    public var isLocked: Bool { step != .unlocked }
    /// Anything must cover the app's content right now: the lock screen or the privacy cover.
    public var isCovering: Bool { isLocked || isPrivacyCovered }
    /// The host runs `runAutomaticPrompt()` when this turns true (only in `.active`, because
    /// `LAContext` refuses to prompt from an inactive app).
    public var shouldAutoPrompt: Bool {
        isSceneActive && !isAuthenticating && (step == .biometric || (step == .recovery && !recoveryFailed))
    }
    /// Biometry the lock screen may offer: nil when the device has none or the owner turned it off.
    public var biometry: BiometryKind? { isBiometryEnabled ? authenticator.availableBiometry() : nil }
    /// What the device has, regardless of the switch (for Settings labels).
    public var availableBiometry: BiometryKind? { authenticator.availableBiometry() }
    /// Whether "Forgot PIN?" can work on this device (it needs biometry or a device passcode).
    public var canRecoverWithDeviceOwner: Bool { authenticator.canAuthenticateDeviceOwner() }
    /// Create vs confirm, while `step == .newPIN`.
    public var newPINStep: PINSetupFlow.Step { newPINFlow.step }

    private let configuration: AppLockConfiguration
    private let store: AppLockStoring
    private let authenticator: BiometricAuthenticating
    private let defaults: UserDefaults
    private let uptime: @Sendable () -> TimeInterval
    private let now: @Sendable () -> Date
    private let instanceID = UUID()
    /// The throttle as this process last knew it; `currentThrottle()` takes whichever of this and
    /// the stored state counted more failures.
    private var throttle = PINThrottleState()
    private var backgroundedAtUptime: TimeInterval?

    private enum PINState {
        case set(PINRecord)
        /// No item, or an item no format can read (it can never verify anything).
        case notSet
        case unavailable
    }

    /// - Parameters:
    ///   - uptime: the monotonic clock for the throttle, the grace period and proofs.
    ///   - now: the wall clock, only for the informational `lockedUntil` and legacy imports.
    public init(
        configuration: AppLockConfiguration,
        store: AppLockStoring,
        authenticator: BiometricAuthenticating,
        defaults: UserDefaults = .standard,
        uptime: @escaping @Sendable () -> TimeInterval = MonotonicClock.uptime,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.configuration = configuration
        self.store = store
        self.authenticator = authenticator
        self.defaults = defaults
        self.uptime = uptime
        self.now = now
        let keys = configuration.keys
        isBiometryEnabled = defaults.object(forKey: keys.biometryEnabled) as? Bool ?? true
        gracePeriod = (defaults.object(forKey: keys.gracePeriod) as? Int).map { TimeInterval(max(0, $0)) }
            ?? configuration.defaultGracePeriod
        importLegacyThrottle()
        _ = currentThrottle()

        let flag = defaults.bool(forKey: keys.enabled)
        let state = pinState()
        if !flag, case .unavailable = state {
            // Cannot tell; leave the item alone.
        } else if !flag, (try? store.loadPIN()) != nil {
            // A PIN item that outlived the lock (Keychain items survive deleting the app), readable
            // or not: remove it, together with its throttle.
            store.deletePIN()
        }
        isEnabled = flag
        if isEnabled {
            step = lockStartStep(for: state)
        } else if let offer = configuration.launchOffer,
                  !defaults.bool(forKey: offer.answeredKey), offer.hasUserData() {
            step = .setupOffer
        }
    }

    // MARK: Lifecycle

    public func sceneChanged(_ phase: AppLockScenePhase) {
        switch phase {
        case .inactive:
            isSceneActive = false
            if isEnabled { isPrivacyCovered = true }
        case .background:
            isSceneActive = false
            if isEnabled { isPrivacyCovered = true }
            if backgroundedAtUptime == nil { backgroundedAtUptime = uptime() }
        case .active:
            if isEnabled, step == .unlocked, let since = backgroundedAtUptime {
                let elapsed = uptime() - since
                // A clock that went backwards cannot happen within one process; lock if it does.
                if elapsed < 0 || elapsed >= gracePeriod { lock() }
            }
            backgroundedAtUptime = nil
            isPrivacyCovered = false
            isSceneActive = true
        }
    }

    // MARK: Unlocking

    /// The automatic prompt for the current step: biometrics on `.biometric`, the device-owner
    /// check on `.recovery`. The host calls it when `shouldAutoPrompt` turns true.
    public func runAutomaticPrompt() async {
        guard shouldAutoPrompt else { return }
        switch step {
        case .biometric: await attemptBiometrics()
        case .recovery: await attemptRecovery()
        default: break
        }
    }

    /// One biometric attempt (automatic, or the PIN pad's biometry key). Success unlocks and resets
    /// the throttle; anything else shows the PIN pad.
    public func attemptBiometrics() async {
        guard step == .biometric || step == .pin, !isAuthenticating else { return }
        guard biometry != nil else {
            step = .pin
            return
        }
        isAuthenticating = true
        let succeeded = await authenticator.authenticateWithBiometrics(reason: configuration.reasons.unlock())
        isAuthenticating = false
        guard step == .biometric || step == .pin else { return }
        if succeeded {
            persistThrottle(PINThrottleState())
            unlock()
        } else {
            step = .pin
        }
    }

    /// A full PIN from the lock screen's pad; nil when no PIN is being asked for.
    @discardableResult
    public func submitPIN(_ pin: String) -> PINCheck? {
        guard step == .biometric || step == .pin else { return nil }
        let result = check(pin)
        switch result {
        case .accepted:
            unlock()
        case .wrong(let left):
            step = .pin
            feedback = .incorrect(attemptsBeforePause: left)
        case .paused:
            step = .pin
            feedback = nil
        case .unavailable:
            feedback = .keychainUnavailable
        case .notSet:
            startRecovery()
        }
        return result
    }

    /// Seconds left before PIN entry reopens, or nil when it is open. Cheap (no Keychain read):
    /// the lock screen re-reads it once a second for its countdown.
    public func pinPauseRemaining() -> TimeInterval? {
        configuration.throttle.remaining(throttle, uptime: uptime())
    }

    /// "Forgot PIN?": the device passcode (or biometry) stands in for the PIN; on success the owner
    /// must choose a new PIN before any content is shown. False when the device has no owner
    /// authentication (then there is nothing stronger than the PIN to prove ownership with) or the
    /// check failed.
    @discardableResult
    public func forgotPIN() async -> Bool {
        guard step == .biometric || step == .pin, !isAuthenticating,
              authenticator.canAuthenticateDeviceOwner() else { return false }
        isAuthenticating = true
        let succeeded = await authenticator.authenticateDeviceOwner(reason: configuration.reasons.recovery())
        isAuthenticating = false
        guard succeeded, step == .biometric || step == .pin else { return false }
        persistThrottle(PINThrottleState())
        startNewPIN()
        return true
    }

    /// The retry button after a failed recovery attempt.
    public func retryRecovery() async {
        guard step == .recovery else { return }
        recoveryFailed = false
        await attemptRecovery()
    }

    /// One entry of the new-PIN create -> confirm pair on `.newPIN`. The PIN is saved, and the app
    /// unlocked, only once both entries match and the write succeeded.
    @discardableResult
    public func submitNewPIN(_ pin: String) -> PINSetupFlow.Outcome? {
        guard step == .newPIN else { return nil }
        let outcome = newPINFlow.submit(pin)
        switch outcome {
        case .confirmNeeded:
            feedback = nil
        case .mismatch:
            feedback = .mismatch
        case .invalid:
            break
        case .completed(let confirmed):
            do {
                try store.savePIN(PINHasher.makeRecord(pin: confirmed).data)
                persistThrottle(PINThrottleState())
                unlock()
            } catch {
                newPINFlow = PINSetupFlow()
                feedback = .saveFailed
            }
        }
        return outcome
    }

    // MARK: Launch offer

    /// The offer's (or Settings' "Set up PIN") confirmed PIN together with the biometry switch it
    /// was confirmed under. Turns the lock on; with `useBiometry`, one successful biometric check
    /// (which also raises the system permission prompt) keeps the shortcut on, a failed one turns it
    /// off. The PIN is set either way.
    public func completeSetup(pin: String, useBiometry: Bool) async throws {
        try enableLock(pin: pin)
        if let offer = configuration.launchOffer { defaults.set(true, forKey: offer.answeredKey) }
        if useBiometry, authenticator.availableBiometry() != nil {
            if await !enableBiometry() { disableBiometry() }
        } else {
            disableBiometry()
        }
        if step == .setupOffer { step = .unlocked }
    }

    /// "Not now" on the launch offer: remembered, so it is never raised on its own again.
    public func skipSetupOffer() {
        guard step == .setupOffer else { return }
        if let offer = configuration.launchOffer { defaults.set(true, forKey: offer.answeredKey) }
        step = .unlocked
    }

    // MARK: Settings

    /// Stores a freshly chosen (already confirmed) PIN and turns the lock on. Throws without turning
    /// anything on when the PIN is malformed or the Keychain write fails.
    public func enableLock(pin: String) throws {
        guard !isEnabled else { throw AppLockError.wrongLockState }
        try store.savePIN(PINHasher.makeRecord(pin: pin).data)
        persistThrottle(PINThrottleState())
        defaults.set(true, forKey: configuration.keys.enabled)
        isEnabled = true
    }

    /// The current-PIN check in front of Settings actions. Counts toward the throttle like the
    /// lock screen does.
    public func authorize(pin: String) -> PINAuthorization {
        guard isEnabled else { return .denied(.notSet) }
        let result = check(pin)
        return result == .accepted ? .authorized(makeProof()) : .denied(result)
    }

    /// The biometric alternative to typing the current PIN; nil when biometry is off, missing or
    /// the check failed.
    public func authorizeWithBiometrics() async -> AppLockProof? {
        guard isEnabled, biometry != nil, !isAuthenticating else { return nil }
        isAuthenticating = true
        let succeeded = await authenticator.authenticateWithBiometrics(reason: configuration.reasons.unlock())
        isAuthenticating = false
        guard succeeded else { return nil }
        persistThrottle(PINThrottleState())
        return makeProof()
    }

    public func changePIN(to pin: String, proof: AppLockProof) throws {
        guard isEnabled else { throw AppLockError.wrongLockState }
        guard isValid(proof) else { throw AppLockError.proofRequired }
        try store.savePIN(PINHasher.makeRecord(pin: pin).data)
        persistThrottle(PINThrottleState())
    }

    /// Turns the lock off and deletes the PIN and the throttle; nothing of it stays behind.
    public func disableLock(proof: AppLockProof) throws {
        guard isEnabled else { throw AppLockError.wrongLockState }
        guard isValid(proof) else { throw AppLockError.proofRequired }
        store.deletePIN()
        throttle = PINThrottleState()
        defaults.set(false, forKey: configuration.keys.enabled)
        isEnabled = false
        isPrivacyCovered = false
        step = .unlocked
    }

    /// Turns the Face ID / Touch ID shortcut on once a biometric check succeeds. False when the
    /// device has none or the check failed; the switch then stays as it was.
    @discardableResult
    public func enableBiometry() async -> Bool {
        guard authenticator.availableBiometry() != nil, !isAuthenticating else { return false }
        isAuthenticating = true
        let succeeded = await authenticator.authenticateWithBiometrics(reason: configuration.reasons.enableBiometry())
        isAuthenticating = false
        if succeeded {
            defaults.set(true, forKey: configuration.keys.biometryEnabled)
            isBiometryEnabled = true
        }
        return succeeded
    }

    /// Biometry off, PIN only (a person can be made to look at a phone, not to disclose a PIN).
    public func disableBiometry() {
        defaults.set(false, forKey: configuration.keys.biometryEnabled)
        isBiometryEnabled = false
    }

    public func setGracePeriod(_ seconds: TimeInterval) {
        let value = max(0, Int(seconds.rounded()))
        defaults.set(value, forKey: configuration.keys.gracePeriod)
        gracePeriod = TimeInterval(value)
    }

    // MARK: Private

    private func check(_ pin: String) -> PINCheck {
        var state = currentThrottle()
        let policy = configuration.throttle
        if let left = policy.remaining(state, uptime: uptime()) { return .paused(remaining: left) }
        let record: PINRecord
        switch pinState() {
        case .unavailable: return .unavailable
        case .notSet: return .notSet
        case .set(let stored): record = stored
        }
        if record.matches(pin) {
            persistThrottle(PINThrottleState())
            if record.needsUpgrade, let upgraded = try? PINHasher.makeRecord(pin: pin) {
                try? store.savePIN(upgraded.data)
            }
            return .accepted
        }
        state.failedAttempts += 1
        if let delay = policy.delay(afterFailures: state.failedAttempts) {
            state.lockStartedAtUptime = uptime()
            state.lockedUntil = now().addingTimeInterval(delay)
            persistThrottle(state)
            return .paused(remaining: delay)
        }
        state.lockStartedAtUptime = nil
        state.lockedUntil = nil
        persistThrottle(state)
        return .wrong(attemptsBeforePause: policy.attemptsBeforePause(afterFailures: state.failedAttempts))
    }

    private func pinState() -> PINState {
        do {
            guard let data = try store.loadPIN() else { return .notSet }
            return PINRecord(data: data).map(PINState.set) ?? .notSet
        } catch {
            return .unavailable
        }
    }

    private func lockStartStep(for state: PINState) -> Step {
        if case .notSet = state { return .recovery }
        return biometry != nil ? .biometric : .pin
    }

    private func lock() {
        resetTransient()
        step = lockStartStep(for: pinState())
    }

    private func unlock() {
        resetTransient()
        step = .unlocked
    }

    private func startRecovery() {
        resetTransient()
        step = .recovery
    }

    private func startNewPIN() {
        resetTransient()
        step = .newPIN
    }

    private func resetTransient() {
        feedback = nil
        recoveryFailed = false
        newPINFlow = PINSetupFlow()
    }

    private func attemptRecovery() async {
        guard step == .recovery, !isAuthenticating else { return }
        guard authenticator.canAuthenticateDeviceOwner() else {
            // Nothing stronger than a PIN exists on this device, and there is no PIN to protect:
            // refusing would lock the owner out of their own data.
            startNewPIN()
            return
        }
        isAuthenticating = true
        let succeeded = await authenticator.authenticateDeviceOwner(reason: configuration.reasons.recovery())
        isAuthenticating = false
        guard step == .recovery else { return }
        if succeeded {
            persistThrottle(PINThrottleState())
            startNewPIN()
        } else {
            recoveryFailed = true
        }
    }

    private func makeProof() -> AppLockProof {
        AppLockProof(issuer: instanceID, issuedAtUptime: uptime())
    }

    private func isValid(_ proof: AppLockProof) -> Bool {
        let age = uptime() - proof.issuedAtUptime
        return proof.issuer == instanceID && age >= 0 && age <= Self.proofLifetime
    }

    /// The throttle to judge the next attempt by: the stored state, or the in-memory one when the
    /// last write did not reach the Keychain (it counted more failures). A pause stored without an
    /// uptime stamp that has not run out on the wall clock is stamped to start now.
    private func currentThrottle() -> PINThrottleState {
        let stored = store.loadThrottle()
        var state = stored.failedAttempts >= throttle.failedAttempts ? stored : throttle
        if state.lockStartedAtUptime == nil, let until = state.lockedUntil, until > now(),
           configuration.throttle.delay(afterFailures: state.failedAttempts) != nil {
            state.lockStartedAtUptime = uptime()
            persistThrottle(state)
        }
        throttle = state
        return state
    }

    /// Writes the throttle, keeping it in memory whatever the store answers.
    private func persistThrottle(_ state: PINThrottleState) {
        throttle = state
        try? store.saveThrottle(state)
    }

    /// One-time import of a `UserDefaults` throttle (finsumo before this package). A running pause
    /// keeps its remaining wall-clock time, capped at the policy's delay for that count.
    private func importLegacyThrottle() {
        guard let legacy = configuration.legacyThrottle else { return }
        defer {
            defaults.removeObject(forKey: legacy.failedAttemptsKey)
            defaults.removeObject(forKey: legacy.pausedUntilKey)
        }
        let failures = max(0, defaults.integer(forKey: legacy.failedAttemptsKey))
        guard failures > 0, store.loadThrottle().failedAttempts == 0 else { return }
        var state = PINThrottleState(failedAttempts: failures)
        if let delay = configuration.throttle.delay(afterFailures: failures),
           let seconds = defaults.object(forKey: legacy.pausedUntilKey) as? Double {
            let left = min(Date(timeIntervalSince1970: seconds).timeIntervalSince(now()), delay)
            if left > 0 {
                state.lockStartedAtUptime = uptime() - (delay - left)
                state.lockedUntil = now().addingTimeInterval(left)
            }
        }
        persistThrottle(state)
    }
}
