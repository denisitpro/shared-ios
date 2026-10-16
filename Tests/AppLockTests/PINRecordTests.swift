import Foundation
import Security
import Testing
@testable import AppLock

@Suite struct PINRuleTests {
    @Test func validPINsAreExactlyFourASCIIDigits() {
        #expect(AppLockPIN.isValid("0000"))
        #expect(AppLockPIN.isValid("1234"))
        #expect(!AppLockPIN.isValid("123"))
        #expect(!AppLockPIN.isValid("12345"))
        #expect(!AppLockPIN.isValid("12a4"))
        #expect(!AppLockPIN.isValid("１２３４"))   // full-width digits
        #expect(!AppLockPIN.isValid("١٢٣٤"))       // Arabic-Indic digits
        #expect(!AppLockPIN.isValid(""))
    }

    @Test func setupFlowCompletesOnMatchingConfirmation() {
        var flow = PINSetupFlow()
        #expect(flow.step == .create)
        #expect(flow.submit("4321") == .confirmNeeded)
        #expect(flow.step == .confirm)
        #expect(flow.submit("4321") == .completed("4321"))
        #expect(flow.step == .create)
    }

    @Test func setupFlowRestartsOnMismatch() {
        var flow = PINSetupFlow()
        _ = flow.submit("4321")
        #expect(flow.submit("4322") == .mismatch)
        #expect(flow.step == .create)
        #expect(flow.submit("1111") == .confirmNeeded)
        #expect(flow.submit("1111") == .completed("1111"))
    }

    @Test func setupFlowIgnoresMalformedEntries() {
        var flow = PINSetupFlow()
        #expect(flow.submit("12") == .invalid)
        #expect(flow.step == .create)
    }
}

@Suite struct PINRecordTests {
    @Test func newRecordIsPBKDF2V1AndVerifies() throws {
        let record = try PINHasher.makeRecord(pin: "2468")
        let data = record.data
        #expect(data.count == 49)
        #expect(data.first == 1)
        #expect(!record.needsUpgrade)
        #expect(PINRecord(data: data) == record)
        #expect(record.matches("2468"))
        #expect(!record.matches("2469"))
        #expect(!record.matches("24680"))
    }

    @Test func storedRecordNeverContainsThePIN() throws {
        for pin in ["1234", "0000", "9876"] {
            let data = try PINHasher.makeRecord(pin: pin).data
            #expect(!data.contains(Data(pin.utf8)))
            #expect(!String(decoding: data, as: UTF8.self).contains(pin))
        }
    }

    @Test func saltsAreFreshPerRecord() throws {
        let a = try PINHasher.makeRecord(pin: "1234").data
        let b = try PINHasher.makeRecord(pin: "1234").data
        #expect(a != b)
    }

    @Test func malformedPINIsNeverHashed() {
        #expect(throws: AppLockError.invalidPIN) { try PINHasher.makeRecord(pin: "12") }
    }

    @Test func readsFinsumoRecordBytes() throws {
        let record = try #require(PINRecord(data: Fixture.finsumoRecord1234))
        #expect(!record.needsUpgrade)
        #expect(record.matches("1234"))
        #expect(!record.matches("1235"))
    }

    @Test func readsSigmaTrackerJSONRecord() throws {
        let record = try #require(PINRecord(data: Fixture.sigmaRecord1234))
        #expect(record.needsUpgrade)
        #expect(record.matches("1234"))
        #expect(!record.matches("4321"))
    }

    @Test func readsSigmaTrackerRecordAsJSONEncoderWritesIt() throws {
        // sigma-tracker wrote its record with `JSONEncoder` (escaped slashes possible).
        struct Legacy: Codable { var salt: Data; var hash: Data }
        let salt = Data((0..<16).map { UInt8(255 - $0) })
        let hash = Data(repeating: 0x2F, count: 32)   // "/" bytes force "\/" escapes in base64
        let data = try JSONEncoder().encode(Legacy(salt: salt, hash: hash))
        #expect(PINRecord(data: data) == .saltedSHA256(salt: salt, hash: hash))
    }

    @Test func rejectsGarbage() {
        #expect(PINRecord(data: Data()) == nil)
        #expect(PINRecord(data: Data(repeating: 1, count: 48)) == nil)
        #expect(PINRecord(data: Data([2] + [UInt8](repeating: 0, count: 48))) == nil)
        #expect(PINRecord(data: Data("{\"salt\":\"\",\"hash\":\"\"}".utf8)) == nil)
        #expect(PINRecord(data: Data("1234".utf8)) == nil)
    }
}

@Suite struct ThrottlePolicyTests {
    @Test func escalatingSchedule() {
        let policy = PINThrottlePolicy.escalating
        #expect((1...4).allSatisfy { policy.delay(afterFailures: $0) == nil })
        #expect(policy.delay(afterFailures: 5) == 30)
        #expect(policy.delay(afterFailures: 6) == 60)
        #expect(policy.delay(afterFailures: 7) == 300)
        #expect(policy.delay(afterFailures: 8) == 900)
        #expect(policy.delay(afterFailures: 9) == 3600)
        #expect(policy.delay(afterFailures: 50) == 3600)
        #expect(policy.attemptsBeforePause(afterFailures: 1) == 4)
        #expect(policy.attemptsBeforePause(afterFailures: 4) == 1)
        #expect(policy.attemptsBeforePause(afterFailures: 9) == 0)
    }

    @Test func cappedScheduleNeverExceedsFiveMinutes() {
        let policy = PINThrottlePolicy.capped
        #expect(policy.delay(afterFailures: 4) == nil)
        #expect(policy.delay(afterFailures: 5) == 30)
        #expect(policy.delay(afterFailures: 6) == 60)
        #expect(policy.delay(afterFailures: 7) == 300)
        #expect(policy.delay(afterFailures: 100) == 300)
    }

    @Test func remainingRunsOnUptime() {
        let policy = PINThrottlePolicy.escalating
        let state = PINThrottleState(failedAttempts: 5, lockStartedAtUptime: 100)
        #expect(policy.remaining(state, uptime: 100) == 30)
        #expect(policy.remaining(state, uptime: 129) == 1)
        #expect(policy.remaining(state, uptime: 130) == nil)
    }

    @Test func rebootCountsOnlyThisBootsUptime() {
        let policy = PINThrottlePolicy.escalating
        // Paused at uptime 5,000 for 1 h; after a reboot uptime is 10 s.
        let state = PINThrottleState(failedAttempts: 9, lockStartedAtUptime: 5_000)
        #expect(policy.remaining(state, uptime: 10) == 3_590)
    }

    @Test func noStampMeansOpen() {
        #expect(PINThrottlePolicy.escalating.remaining(PINThrottleState(failedAttempts: 6), uptime: 1) == nil)
    }
}

@Suite struct KeychainStoreTests {
    let keychain = FakeKeychain()
    var store: KeychainAppLockStore {
        KeychainAppLockStore(service: "com.example.applock", client: keychain.client)
    }

    @Test func missingItemIsNoPIN() throws {
        #expect(try store.loadPIN() == nil)
    }

    @Test func savesWithThisDeviceOnlyAccessibilityAndNoSync() throws {
        try store.savePIN(PINHasher.makeRecord(pin: "1234").data)
        let item = try #require(keychain.item(service: "com.example.applock", account: "pin"))
        #expect(item.attributes[kSecAttrAccessible as String] == "\(kSecAttrAccessibleWhenUnlockedThisDeviceOnly)")
        #expect(item.attributes[kSecAttrSynchronizable as String] == "\(kCFBooleanFalse!)")
        #expect(item.attributes[kSecClass as String] == "\(kSecClassGenericPassword)")
        #expect(PINRecord(data: try #require(try store.loadPIN()))?.matches("1234") == true)
    }

    @Test func secondSaveUpdatesInPlaceAndMovesTheAccessibilityClass() throws {
        keychain.put(service: "com.example.applock", account: "pin", data: Fixture.finsumoRecord1234)
        try store.savePIN(PINHasher.makeRecord(pin: "5678").data)
        let item = try #require(keychain.item(service: "com.example.applock", account: "pin"))
        #expect(item.attributes[kSecAttrAccessible as String] == "\(kSecAttrAccessibleWhenUnlockedThisDeviceOnly)")
        #expect(PINRecord(data: item.data)?.matches("5678") == true)
    }

    @Test func failedWriteKeepsTheOldPIN() throws {
        keychain.put(service: "com.example.applock", account: "pin", data: Fixture.finsumoRecord1234)
        keychain.setFailWrites(true)
        #expect(throws: AppLockError.keychainWriteFailed(errSecIO)) {
            try store.savePIN(PINHasher.makeRecord(pin: "5678").data)
        }
        #expect(try store.loadPIN() == Fixture.finsumoRecord1234)
    }

    @Test func unreadableKeychainThrowsInsteadOfReportingNoPIN() throws {
        let failing = KeychainClient(
            copyMatching: { _ in (errSecInteractionNotAllowed, nil) },
            add: { _ in errSecSuccess }, update: { _, _ in errSecSuccess }, delete: { _ in errSecSuccess })
        let store = KeychainAppLockStore(service: "s", client: failing)
        #expect(throws: AppLockError.keychainUnavailable(errSecInteractionNotAllowed)) { try store.loadPIN() }
    }

    @Test func throttleRoundTripsAndDeleteRemovesBoth() throws {
        try store.savePIN(PINHasher.makeRecord(pin: "1234").data)
        try store.saveThrottle(PINThrottleState(failedAttempts: 3))
        #expect(store.loadThrottle().failedAttempts == 3)
        store.deletePIN()
        #expect(try store.loadPIN() == nil)
        #expect(store.loadThrottle() == PINThrottleState())
    }

    @Test func readsSigmaTrackerThrottleItem() throws {
        // sigma-tracker's JSONEncoder output: Date as seconds since 2001.
        let json = #"{"failedAttempts":6,"lockedUntil":800000000,"lockStartedAtUptime":1234.5}"#
        keychain.put(service: "com.example.applock", account: "throttle", data: Data(json.utf8))
        let state = store.loadThrottle()
        #expect(state.failedAttempts == 6)
        #expect(state.lockStartedAtUptime == 1234.5)
        #expect(state.lockedUntil == Date(timeIntervalSinceReferenceDate: 800_000_000))
    }

    @Test func nothingStoredContainsThePIN() throws {
        try store.savePIN(PINHasher.makeRecord(pin: "4096").data)
        try store.saveThrottle(PINThrottleState(failedAttempts: 2))
        for data in keychain.allData {
            #expect(!data.contains(Data("4096".utf8)))
        }
    }
}
