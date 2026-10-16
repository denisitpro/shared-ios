import Foundation
import Security
import SwiftUI
import Testing
@testable import AppLock

@MainActor
@Suite struct LockLifecycleTests {
    @Test func disabledLockNeverLocks() throws {
        let h = try Harness(pin: nil, enabled: false)
        let lock = h.make()
        #expect(!lock.isEnabled)
        #expect(!lock.isLocked)
        lock.sceneChanged(.active)
        lock.sceneChanged(.inactive)
        #expect(!lock.isCovering)
        lock.sceneChanged(.background)
        h.clock.advance(10 * 3600)
        lock.sceneChanged(.active)
        #expect(!lock.isLocked)
        #expect(!lock.isCovering)
    }

    @Test func coldLaunchStartsLockedOnBiometricsWhenAvailable() throws {
        let h = try Harness()
        let lock = h.make()
        #expect(lock.isLocked)
        #expect(lock.step == .biometric)
        #expect(lock.biometry == .faceID)
    }

    @Test func coldLaunchGoesToPINPadWithoutBiometry() throws {
        let h = try Harness()
        h.auth.biometry = nil
        #expect(h.make().step == .pin)
    }

    @Test func automaticPromptWaitsForActiveScene() async throws {
        let h = try Harness()
        let lock = h.make()
        #expect(!lock.shouldAutoPrompt)
        await lock.runAutomaticPrompt()
        #expect(h.auth.biometricCalls == 0)
        lock.sceneChanged(.active)
        #expect(lock.shouldAutoPrompt)
        await lock.runAutomaticPrompt()
        #expect(h.auth.biometricCalls == 1)
        #expect(h.auth.reasons == ["unlock"])
        #expect(!lock.isLocked)
    }

    @Test func biometricFailureFallsBackToPINPadOnce() async throws {
        let h = try Harness()
        h.auth.biometricResult = false
        let lock = h.make()
        lock.sceneChanged(.active)
        await lock.runAutomaticPrompt()
        #expect(lock.step == .pin)
        #expect(!lock.shouldAutoPrompt)   // no loop of system sheets
        #expect(lock.submitPIN("1234") == .accepted)
        #expect(!lock.isLocked)
    }

    @Test func biometryKeyRetriesFromThePINPad() async throws {
        let h = try Harness()
        h.auth.biometricResult = false
        let lock = h.make()
        lock.sceneChanged(.active)
        await lock.runAutomaticPrompt()
        h.auth.biometricResult = true
        await lock.attemptBiometrics()
        #expect(!lock.isLocked)
        #expect(h.auth.biometricCalls == 2)
    }

    @Test func biometrySwitchedOffMeansPINOnly() async throws {
        let h = try Harness()
        h.defaults.set(false, forKey: Fixture.keys.biometryEnabled)
        let lock = h.make()
        #expect(lock.step == .pin)
        #expect(lock.biometry == nil)
        #expect(lock.availableBiometry == .faceID)
        await lock.attemptBiometrics()
        #expect(h.auth.biometricCalls == 0)
        #expect(lock.isLocked)
    }

    @Test func privacyCoverWhileInactiveOrBackgroundOnly() throws {
        let h = try Harness()
        let lock = h.make()
        lock.sceneChanged(.active)
        #expect(lock.submitPIN("1234") == .accepted)
        #expect(!lock.isCovering)
        lock.sceneChanged(.inactive)
        #expect(lock.isCovering)
        #expect(!lock.isLocked)
        lock.sceneChanged(.active)
        #expect(!lock.isCovering)
        lock.sceneChanged(.background)
        #expect(lock.isCovering)
    }
}

@MainActor
@Suite struct GracePeriodTests {
    private func unlocked(_ h: Harness) -> AppLockController {
        let lock = h.make()
        lock.sceneChanged(.active)
        lock.submitPIN("1234")
        return lock
    }

    @Test func justUnderTheGracePeriodStaysUnlocked() throws {
        let h = try Harness()
        let lock = unlocked(h)
        lock.sceneChanged(.inactive)
        lock.sceneChanged(.background)
        h.clock.advance(299)
        lock.sceneChanged(.inactive)
        lock.sceneChanged(.active)
        #expect(!lock.isLocked)
    }

    @Test func exactlyTheGracePeriodReLocks() throws {
        let h = try Harness()
        let lock = unlocked(h)
        lock.sceneChanged(.background)
        h.clock.advance(300)
        lock.sceneChanged(.active)
        #expect(lock.isLocked)
        #expect(lock.step == .biometric)
    }

    @Test func inactiveAloneNeverReLocks() throws {
        let h = try Harness()
        let lock = unlocked(h)
        lock.sceneChanged(.inactive)
        h.clock.advance(3600)
        lock.sceneChanged(.active)
        #expect(!lock.isLocked)
    }

    @Test func immediatelyReLocksOnEveryBackgroundReturn() throws {
        var h = try Harness()
        h.configuration = Fixture.configuration(grace: 0)
        let lock = unlocked(h)
        lock.sceneChanged(.background)
        lock.sceneChanged(.active)
        #expect(lock.isLocked)
    }

    @Test func pickedGracePeriodPersistsAndApplies() throws {
        let h = try Harness()
        let lock = unlocked(h)
        lock.setGracePeriod(AppLockGracePeriod.oneHour.seconds)
        #expect(h.defaults.integer(forKey: Fixture.keys.gracePeriod) == 3600)
        lock.sceneChanged(.background)
        h.clock.advance(3599)
        lock.sceneChanged(.active)
        #expect(!lock.isLocked)
        #expect(h.make().gracePeriod == 3600)
    }

    @Test func movingTheWallClockBackCannotSkipAReLock() throws {
        let h = try Harness()
        let lock = unlocked(h)
        lock.sceneChanged(.background)
        h.clock.advance(3600)
        h.clock.moveWallClock(-3600)
        lock.sceneChanged(.active)
        #expect(lock.isLocked)
    }

    @Test func returnWhileLockedKeepsTheCurrentStep() async throws {
        let h = try Harness()
        h.auth.biometricResult = false
        let lock = h.make()
        lock.sceneChanged(.active)
        await lock.runAutomaticPrompt()
        lock.submitPIN("0000")
        #expect(lock.step == .pin)
        #expect(lock.feedback == .incorrect(attemptsBeforePause: 4))
        lock.sceneChanged(.background)
        h.clock.advance(3600)
        lock.sceneChanged(.active)
        #expect(lock.step == .pin)
        #expect(lock.feedback == .incorrect(attemptsBeforePause: 4))
    }

    @Test func firstBackgroundStampWins() throws {
        let h = try Harness()
        let lock = unlocked(h)
        lock.sceneChanged(.background)
        h.clock.advance(200)
        lock.sceneChanged(.background)
        h.clock.advance(100)
        lock.sceneChanged(.active)
        #expect(lock.isLocked)
    }
}

@MainActor
@Suite struct ThrottleTests {
    @Test func fifthWrongPINPausesAndPauseRefusesUncounted() throws {
        let h = try Harness()
        h.auth.biometry = nil
        let lock = h.make()
        for left in [4, 3, 2, 1] {
            #expect(lock.submitPIN("0000") == .wrong(attemptsBeforePause: left))
        }
        #expect(lock.submitPIN("0000") == .paused(remaining: 30))
        #expect(lock.pinPauseRemaining() == 30)
        h.clock.advance(10)
        // Even the right PIN is refused, unchecked and uncounted, during the pause.
        #expect(lock.submitPIN("1234") == .paused(remaining: 20))
        #expect(h.store.storedThrottle.failedAttempts == 5)
        h.clock.advance(20)
        #expect(lock.pinPauseRemaining() == nil)
        #expect(lock.submitPIN("0000") == .paused(remaining: 60))
        h.clock.advance(60)
        #expect(lock.submitPIN("1234") == .accepted)
        #expect(h.store.storedThrottle == PINThrottleState())
    }

    @Test func pauseSurvivesARelaunch() throws {
        let h = try Harness()
        h.auth.biometry = nil
        let first = h.make()
        for _ in 1...5 { first.submitPIN("0000") }
        h.clock.advance(5)
        let relaunched = h.make()
        #expect(relaunched.pinPauseRemaining() == 25)
        #expect(relaunched.submitPIN("1234") == .paused(remaining: 25))
    }

    @Test func wallClockChangesNeitherSkipNorStretchAPause() throws {
        let h = try Harness()
        h.auth.biometry = nil
        let lock = h.make()
        for _ in 1...5 { lock.submitPIN("0000") }
        h.clock.moveWallClock(24 * 3600)
        #expect(lock.pinPauseRemaining() == 30)
        h.clock.moveWallClock(-48 * 3600)
        #expect(lock.pinPauseRemaining() == 30)
    }

    @Test func refusedThrottleWriteKeepsCountingInMemory() throws {
        let h = try Harness()
        h.auth.biometry = nil
        h.store.set { $0.throttleWriteFails = true }
        let lock = h.make()
        for _ in 1...4 { lock.submitPIN("0000") }
        #expect(lock.submitPIN("0000") == .paused(remaining: 30))
        #expect(h.store.storedThrottle.failedAttempts == 0)
    }

    @Test func unreadableKeychainIsNotCounted() throws {
        let h = try Harness()
        h.auth.biometry = nil
        let lock = h.make()
        h.store.set { $0.pinReadFails = true }
        #expect(lock.submitPIN("0000") == .unavailable)
        #expect(lock.feedback == .keychainUnavailable)
        #expect(lock.isLocked)
        #expect(h.store.storedThrottle.failedAttempts == 0)
        h.store.set { $0.pinReadFails = false }
        #expect(lock.submitPIN("1234") == .accepted)
    }

    @Test func biometricSuccessResetsTheCount() async throws {
        let h = try Harness()
        h.auth.biometricResult = false
        let lock = h.make()
        lock.sceneChanged(.active)
        await lock.runAutomaticPrompt()
        for _ in 1...3 { lock.submitPIN("0000") }
        h.auth.biometricResult = true
        await lock.attemptBiometrics()
        #expect(!lock.isLocked)
        #expect(h.store.storedThrottle.failedAttempts == 0)
    }

    @Test func settingsChecksCountTowardTheThrottle() throws {
        let h = try Harness()
        let lock = h.make()
        lock.submitPIN("1234")
        for _ in 1...4 {
            guard case .denied(.wrong) = lock.authorize(pin: "9999") else {
                Issue.record("expected a wrong-PIN denial")
                return
            }
        }
        guard case .denied(.paused(30)) = lock.authorize(pin: "9999") else {
            Issue.record("expected the fifth wrong PIN to pause")
            return
        }
        #expect(lock.pinPauseRemaining() == 30)
    }

    @Test func cappedPolicyStopsAtFiveMinutes() throws {
        var h = try Harness()
        h.auth.biometry = nil
        h.configuration = Fixture.configuration(throttle: .capped)
        let lock = h.make()
        for _ in 1...4 { lock.submitPIN("0000") }
        var pauses: [TimeInterval] = []
        for _ in 1...5 {
            if case .paused(let seconds) = lock.submitPIN("0000") { pauses.append(seconds) }
            h.clock.advance(3600)
        }
        #expect(pauses == [30, 60, 300, 300, 300])
    }

    @Test func importsFinsumoDefaultsThrottleOnce() throws {
        var h = try Harness()
        h.auth.biometry = nil
        let legacy = AppLockConfiguration.LegacyDefaultsThrottle(
            failedAttemptsKey: "legacy.failed", pausedUntilKey: "legacy.until")
        h.configuration = Fixture.configuration(throttle: .capped, legacyThrottle: legacy)
        h.defaults.set(6, forKey: "legacy.failed")
        h.defaults.set(h.clock.wall.addingTimeInterval(40).timeIntervalSince1970, forKey: "legacy.until")
        let lock = h.make()
        #expect(h.store.storedThrottle.failedAttempts == 6)
        #expect(lock.pinPauseRemaining() == 40)
        #expect(h.defaults.object(forKey: "legacy.failed") == nil)
        #expect(h.defaults.object(forKey: "legacy.until") == nil)
    }

    @Test func legacyPauseIsCappedAtThePolicyDelay() throws {
        var h = try Harness()
        let legacy = AppLockConfiguration.LegacyDefaultsThrottle(
            failedAttemptsKey: "legacy.failed", pausedUntilKey: "legacy.until")
        h.configuration = Fixture.configuration(throttle: .capped, legacyThrottle: legacy)
        h.defaults.set(5, forKey: "legacy.failed")
        // A clock set forward before the update made the stored pause end in a year.
        h.defaults.set(h.clock.wall.addingTimeInterval(365 * 86_400).timeIntervalSince1970, forKey: "legacy.until")
        #expect(h.make().pinPauseRemaining() == 30)
    }

    @Test func legacyPauseWithoutUptimeStampIsRestamped() throws {
        let h = try Harness()
        h.auth.biometry = nil
        h.store.set { $0.throttle = PINThrottleState(failedAttempts: 5, lockedUntil: h.clock.wall.addingTimeInterval(20)) }
        let lock = h.make()
        #expect(lock.pinPauseRemaining() == 30)
        #expect(h.store.storedThrottle.lockStartedAtUptime == h.clock.uptime)
    }
}

@MainActor
@Suite struct RecoveryTests {
    @Test func lockOnWithoutPINProvesTheOwnerThenCreatesOne() async throws {
        let h = try Harness(pin: nil)
        let lock = h.make()
        #expect(lock.step == .recovery)
        lock.sceneChanged(.active)
        #expect(lock.shouldAutoPrompt)
        await lock.runAutomaticPrompt()
        #expect(h.auth.deviceOwnerCalls == 1)
        #expect(h.auth.reasons == ["recover"])
        #expect(lock.step == .newPIN)
        #expect(lock.newPINStep == .create)
        #expect(lock.submitNewPIN("2580") == .confirmNeeded)
        #expect(lock.newPINStep == .confirm)
        #expect(lock.submitNewPIN("2580") == .completed("2580"))
        #expect(!lock.isLocked)
        #expect(lock.isEnabled)
        #expect(h.store.record?.matches("2580") == true)
    }

    @Test func failedRecoveryWaitsForRetry() async throws {
        let h = try Harness(pin: nil)
        h.auth.deviceOwnerResult = false
        let lock = h.make()
        lock.sceneChanged(.active)
        await lock.runAutomaticPrompt()
        #expect(lock.step == .recovery)
        #expect(lock.recoveryFailed)
        #expect(!lock.shouldAutoPrompt)
        h.auth.deviceOwnerResult = true
        await lock.retryRecovery()
        #expect(lock.step == .newPIN)
    }

    @Test func deviceWithoutOwnerAuthGoesStraightToNewPIN() async throws {
        let h = try Harness(pin: nil)
        h.auth.deviceOwnerAvailable = false
        let lock = h.make()
        lock.sceneChanged(.active)
        await lock.runAutomaticPrompt()
        #expect(lock.step == .newPIN)
        #expect(h.auth.deviceOwnerCalls == 0)
    }

    @Test func unreadableRecordIsRecoveredNeverAccepted() throws {
        let h = try Harness(pin: nil)
        h.store.set { $0.pin = Data("garbage".utf8) }
        let lock = h.make()
        #expect(lock.step == .recovery)
        #expect(lock.submitPIN("1234") == nil)
    }

    @Test func pinVanishingWhileLockedStartsRecovery() throws {
        let h = try Harness()
        h.auth.biometry = nil
        let lock = h.make()
        h.store.set { $0.pin = nil }
        #expect(lock.submitPIN("1234") == .notSet)
        #expect(lock.step == .recovery)
    }

    @Test func keychainUnavailableAtLaunchKeepsTheLock() throws {
        let h = try Harness()
        h.store.set { $0.pinReadFails = true }
        let lock = h.make()
        #expect(lock.isEnabled)
        #expect(lock.step == .biometric)
        #expect(h.store.deleteCount == 0)
    }

    @Test func forgotPINUsesTheDevicePasscodeThenANewPIN() async throws {
        let h = try Harness()
        h.auth.biometry = nil
        let lock = h.make()
        for _ in 1...5 { lock.submitPIN("0000") }
        #expect(await lock.forgotPIN())
        #expect(lock.step == .newPIN)
        #expect(h.store.storedThrottle == PINThrottleState())
        lock.submitNewPIN("1357")
        lock.submitNewPIN("1357")
        #expect(!lock.isLocked)
        #expect(h.store.record?.matches("1357") == true)
    }

    @Test func forgotPINRefusedWithoutDeviceOwnerAuth() async throws {
        let h = try Harness()
        h.auth.deviceOwnerAvailable = false
        let lock = h.make()
        #expect(!lock.canRecoverWithDeviceOwner)
        #expect(await !lock.forgotPIN())
        #expect(lock.isLocked)
    }

    @Test func failedForgotPINStaysOnThePad() async throws {
        let h = try Harness()
        h.auth.biometry = nil
        h.auth.deviceOwnerResult = false
        let lock = h.make()
        #expect(await !lock.forgotPIN())
        #expect(lock.step == .pin)
    }

    @Test func newPINMismatchAndSaveFailure() async throws {
        let h = try Harness(pin: nil)
        h.auth.deviceOwnerAvailable = false
        let lock = h.make()
        lock.sceneChanged(.active)
        await lock.runAutomaticPrompt()
        lock.submitNewPIN("1111")
        #expect(lock.submitNewPIN("2222") == .mismatch)
        #expect(lock.feedback == .mismatch)
        h.store.set { $0.pinWriteFails = true }
        lock.submitNewPIN("3333")
        lock.submitNewPIN("3333")
        #expect(lock.feedback == .saveFailed)
        #expect(lock.step == .newPIN)
        #expect(lock.newPINStep == .create)
    }
}

@MainActor
@Suite struct SettingsTests {
    @Test func enableStoresAHashAndTurnsTheLockOn() throws {
        let h = try Harness(pin: nil, enabled: false)
        let lock = h.make()
        try lock.enableLock(pin: "8642")
        #expect(lock.isEnabled)
        #expect(!lock.isLocked)
        #expect(h.defaults.bool(forKey: Fixture.keys.enabled))
        let stored = try #require(h.store.pin)
        #expect(!stored.contains(Data("8642".utf8)))
        #expect(PINRecord(data: stored)?.matches("8642") == true)
    }

    @Test func failedWriteNeverTurnsTheLockOn() throws {
        let h = try Harness(pin: nil, enabled: false)
        h.store.set { $0.pinWriteFails = true }
        let lock = h.make()
        #expect(throws: AppLockError.keychainWriteFailed(errSecIO)) { try lock.enableLock(pin: "8642") }
        #expect(!lock.isEnabled)
        #expect(!h.defaults.bool(forKey: Fixture.keys.enabled))
    }

    @Test func malformedPINIsRefused() throws {
        let h = try Harness(pin: nil, enabled: false)
        let lock = h.make()
        #expect(throws: AppLockError.invalidPIN) { try lock.enableLock(pin: "12") }
        #expect(!lock.isEnabled)
    }

    @Test func changePINNeedsAProof() throws {
        let h = try Harness()
        let lock = h.make()
        lock.submitPIN("1234")
        guard case .authorized(let proof) = lock.authorize(pin: "1234") else {
            Issue.record("expected authorization")
            return
        }
        try lock.changePIN(to: "4321", proof: proof)
        #expect(h.store.record?.matches("4321") == true)
        guard case .denied(.wrong) = lock.authorize(pin: "1234") else {
            Issue.record("old PIN must no longer authorize")
            return
        }
    }

    @Test func expiredOrForeignProofIsRefused() throws {
        let h = try Harness()
        let lock = h.make()
        guard case .authorized(let proof) = lock.authorize(pin: "1234") else {
            Issue.record("expected authorization")
            return
        }
        let other = h.make()
        #expect(throws: AppLockError.proofRequired) { try other.changePIN(to: "4321", proof: proof) }
        h.clock.advance(AppLockController.proofLifetime + 1)
        #expect(throws: AppLockError.proofRequired) { try lock.disableLock(proof: proof) }
        #expect(lock.isEnabled)
    }

    @Test func biometricProofOnlyWhileBiometryIsOn() async throws {
        let h = try Harness()
        let lock = h.make()
        #expect(await lock.authorizeWithBiometrics() != nil)
        lock.disableBiometry()
        #expect(await lock.authorizeWithBiometrics() == nil)
        h.auth.biometricResult = false
        #expect(await lock.enableBiometry() == false)
        #expect(!lock.isBiometryEnabled)
    }

    @Test func disableDeletesPINAndThrottleAndNeverLocksAgain() async throws {
        let h = try Harness()
        let lock = h.make()
        lock.sceneChanged(.active)
        await lock.runAutomaticPrompt()
        guard let proof = await lock.authorizeWithBiometrics() else {
            Issue.record("expected a biometric proof")
            return
        }
        try lock.disableLock(proof: proof)
        #expect(!lock.isEnabled)
        #expect(h.store.pin == nil)
        #expect(!h.defaults.bool(forKey: Fixture.keys.enabled))
        lock.sceneChanged(.background)
        h.clock.advance(3600)
        lock.sceneChanged(.active)
        #expect(!lock.isLocked)
        #expect(!h.make().isLocked)
    }

    @Test func stalePINWithLockOffIsDeletedAtLaunch() throws {
        let h = try Harness(pin: "1234", enabled: false)
        let lock = h.make()
        #expect(!lock.isEnabled)
        #expect(h.store.pin == nil)
    }

    @Test func legacySigmaRecordIsUpgradedAfterUnlock() throws {
        let h = try Harness(pin: nil)
        h.store.set { $0.pin = Fixture.sigmaRecord1234 }
        h.auth.biometry = nil
        let lock = h.make()
        #expect(lock.submitPIN("1234") == .accepted)
        let upgraded = try #require(h.store.record)
        #expect(!upgraded.needsUpgrade)
        #expect(upgraded.matches("1234"))
    }

    @Test func finsumoRecordUnlocksUnchanged() throws {
        let h = try Harness(pin: nil)
        h.store.set { $0.pin = Fixture.finsumoRecord1234 }
        h.auth.biometry = nil
        let lock = h.make()
        #expect(lock.submitPIN("1234") == .accepted)
        #expect(h.store.pin == Fixture.finsumoRecord1234)
    }
}

@MainActor
@Suite struct LaunchOfferTests {
    private func harness(hasData: Bool) throws -> Harness {
        var h = try Harness(pin: nil, enabled: false)
        h.configuration = Fixture.configuration(
            launchOffer: .init(answeredKey: "test.offer", hasUserData: { hasData }))
        return h
    }

    @Test func offerOnlyWithDataAndUnanswered() throws {
        #expect(try harness(hasData: false).make().step == .unlocked)
        let h = try harness(hasData: true)
        #expect(h.make().step == .setupOffer)
        h.defaults.set(true, forKey: "test.offer")
        #expect(h.make().step == .unlocked)
    }

    @Test func notNowIsRemembered() throws {
        let h = try harness(hasData: true)
        let lock = h.make()
        lock.skipSetupOffer()
        #expect(!lock.isLocked)
        #expect(h.make().step == .unlocked)
    }

    @Test func setupWithBiometryKeepsItOnAfterASuccessfulCheck() async throws {
        let h = try harness(hasData: true)
        let lock = h.make()
        try await lock.completeSetup(pin: "1470", useBiometry: true)
        #expect(lock.isEnabled)
        #expect(lock.isBiometryEnabled)
        #expect(h.auth.reasons == ["enable"])
        #expect(!lock.isLocked)
        #expect(h.defaults.bool(forKey: "test.offer"))
    }

    @Test func setupWithFailedBiometricCheckKeepsPINOnly() async throws {
        let h = try harness(hasData: true)
        h.auth.biometricResult = false
        let lock = h.make()
        try await lock.completeSetup(pin: "1470", useBiometry: true)
        #expect(lock.isEnabled)
        #expect(!lock.isBiometryEnabled)
    }

    @Test func setupWithoutBiometry() async throws {
        let h = try harness(hasData: true)
        let lock = h.make()
        try await lock.completeSetup(pin: "1470", useBiometry: false)
        #expect(!lock.isBiometryEnabled)
        #expect(h.auth.biometricCalls == 0)
        // Next cold launch: PIN pad, no biometric prompt.
        #expect(h.make().step == .pin)
    }
}

@Suite struct CountdownTests {
    @Test func minutesSecondsRoundsUp() {
        #expect(AppLockCountdown.minutesSeconds(29.2) == "0:30")
        #expect(AppLockCountdown.minutesSeconds(60) == "1:00")
        #expect(AppLockCountdown.minutesSeconds(299.5) == "5:00")
        #expect(AppLockCountdown.minutesSeconds(0.1) == "0:01")
        #expect(AppLockCountdown.minutesSeconds(-3) == "0:00")
    }

    @Test func scenePhaseMirror() {
        #expect(AppLockScenePhase(.active) == .active)
        #expect(AppLockScenePhase(.inactive) == .inactive)
        #expect(AppLockScenePhase(.background) == .background)
    }
}
