import Foundation
import Security
import Synchronization
@testable import AppLock

/// A manual monotonic clock (uptime) plus a wall clock that tests move independently.
final class ManualClock: Sendable {
    private let uptimeValue = Mutex<TimeInterval>(1_000)
    private let wallValue = Mutex<Date>(Date(timeIntervalSince1970: 1_800_000_000))

    var uptime: TimeInterval { uptimeValue.withLock { $0 } }
    var wall: Date { wallValue.withLock { $0 } }

    func advance(_ seconds: TimeInterval) {
        uptimeValue.withLock { $0 += seconds }
        wallValue.withLock { $0 = $0.addingTimeInterval(seconds) }
    }

    /// The user moves the system date; uptime is unaffected.
    func moveWallClock(_ seconds: TimeInterval) {
        wallValue.withLock { $0 = $0.addingTimeInterval(seconds) }
    }

    func reboot(uptimeAfterBoot: TimeInterval) {
        uptimeValue.withLock { $0 = uptimeAfterBoot }
    }

    var uptimeClosure: @Sendable () -> TimeInterval { { [self] in uptime } }
    var nowClosure: @Sendable () -> Date { { [self] in wall } }
}

@MainActor
final class FakeAuthenticator: BiometricAuthenticating {
    var biometry: BiometryKind? = .faceID
    var biometricResult = true
    var deviceOwnerAvailable = true
    var deviceOwnerResult = true
    private(set) var biometricCalls = 0
    private(set) var deviceOwnerCalls = 0
    private(set) var reasons: [String] = []

    func availableBiometry() -> BiometryKind? { biometry }

    func authenticateWithBiometrics(reason: String) async -> Bool {
        biometricCalls += 1
        reasons.append(reason)
        return biometricResult
    }

    func canAuthenticateDeviceOwner() -> Bool { deviceOwnerAvailable }

    func authenticateDeviceOwner(reason: String) async -> Bool {
        deviceOwnerCalls += 1
        reasons.append(reason)
        return deviceOwnerResult
    }
}

/// An in-memory store that can be told to fail like a Keychain that cannot answer.
final class FakeStore: AppLockStoring {
    struct State {
        var pin: Data?
        var throttle = PINThrottleState()
        var pinReadFails = false
        var pinWriteFails = false
        var throttleWriteFails = false
        var deleteCount = 0
    }

    let state = Mutex(State())

    init(pin: Data? = nil) { state.withLock { $0.pin = pin } }

    convenience init(pin: String) throws {
        self.init(pin: try PINHasher.makeRecord(pin: pin).data)
    }

    var pin: Data? { state.withLock { $0.pin } }
    var record: PINRecord? { pin.flatMap(PINRecord.init(data:)) }
    var storedThrottle: PINThrottleState { state.withLock { $0.throttle } }
    var deleteCount: Int { state.withLock { $0.deleteCount } }

    func set(_ change: (inout State) -> Void) { state.withLock { change(&$0) } }

    func loadPIN() throws -> Data? {
        try state.withLock {
            if $0.pinReadFails { throw AppLockError.keychainUnavailable(errSecInteractionNotAllowed) }
            return $0.pin
        }
    }

    func savePIN(_ record: Data) throws {
        try state.withLock {
            if $0.pinWriteFails { throw AppLockError.keychainWriteFailed(errSecIO) }
            $0.pin = record
        }
    }

    func deletePIN() {
        state.withLock {
            $0.pin = nil
            $0.throttle = PINThrottleState()
            $0.deleteCount += 1
        }
    }

    func loadThrottle() -> PINThrottleState { state.withLock { $0.throttle } }

    func saveThrottle(_ throttle: PINThrottleState) throws {
        try state.withLock {
            if $0.throttleWriteFails { throw AppLockError.keychainWriteFailed(errSecIO) }
            $0.throttle = throttle
        }
    }
}

/// A dictionary-backed `KeychainClient` that records every attribute written.
final class FakeKeychain: Sendable {
    struct Item {
        var data: Data
        var attributes: [String: String]
    }

    private let items = Mutex<[String: Item]>([:])
    private let failUpdates = Mutex(false)
    private let failAdds = Mutex(false)

    static func key(_ query: [String: Any]) -> String {
        "\(query[kSecAttrService as String] as? String ?? "?")/\(query[kSecAttrAccount as String] as? String ?? "?")"
    }

    func item(service: String, account: String) -> Item? { items.withLock { $0["\(service)/\(account)"] } }
    func put(service: String, account: String, data: Data) {
        items.withLock { $0["\(service)/\(account)"] = Item(data: data, attributes: [:]) }
    }
    func setFailWrites(_ fail: Bool) {
        failUpdates.withLock { $0 = fail }
        failAdds.withLock { $0 = fail }
    }
    var allData: [Data] { items.withLock { $0.values.map(\.data) } }

    var client: KeychainClient {
        KeychainClient(
            copyMatching: { [self] query in
                guard let item = items.withLock({ $0[Self.key(query)] }) else { return (errSecItemNotFound, nil) }
                return (errSecSuccess, item.data)
            },
            add: { [self] attributes in
                if failAdds.withLock({ $0 }) { return errSecIO }
                let key = Self.key(attributes)
                return items.withLock {
                    if $0[key] != nil { return errSecDuplicateItem }
                    $0[key] = Item(data: attributes[kSecValueData as String] as? Data ?? Data(),
                                   attributes: Self.describe(attributes))
                    return errSecSuccess
                }
            },
            update: { [self] query, attributes in
                if failUpdates.withLock({ $0 }) { return errSecIO }
                let key = Self.key(query)
                return items.withLock {
                    guard var item = $0[key] else { return errSecItemNotFound }
                    item.data = attributes[kSecValueData as String] as? Data ?? item.data
                    item.attributes.merge(Self.describe(query.merging(attributes) { _, new in new })) { _, new in new }
                    $0[key] = item
                    return errSecSuccess
                }
            },
            delete: { [self] query in
                items.withLock { $0.removeValue(forKey: Self.key(query)) == nil ? errSecItemNotFound : errSecSuccess }
            }
        )
    }

    /// Attribute values as strings (CF constants compare as their string values).
    private static func describe(_ attributes: [String: Any]) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in attributes where key != kSecValueData as String {
            result[key] = "\(value)"
        }
        return result
    }
}

enum Fixture {
    /// finsumo's v1 record for PIN 1234 with salt 00..0f, computed independently with Python
    /// `hashlib.pbkdf2_hmac('sha256', b'1234', bytes(range(16)), 100000, 32)`.
    static let finsumoRecord1234 = Data(hex:
        "01000102030405060708090a0b0c0d0e0f869e6c8350c5beb0acc399fbaac3b60d220433896b26a647734d0d8f1586e1fa")
    /// sigma-tracker's JSON record for PIN 1234 with salt 10..1f: SHA-256(salt + "1234"), computed
    /// independently with Python.
    static let sigmaRecord1234 = Data(
        #"{"salt":"EBESExQVFhcYGRobHB0eHw==","hash":"JwfcySeMjB871+LvT1e35VZ1LCe3VHZB+8040h4pAsY="}"#.utf8)

    static let keys = AppLockConfiguration.Keys(
        enabled: "test.enabled", biometryEnabled: "test.biometry", gracePeriod: "test.grace")

    static func configuration(
        grace: TimeInterval = 300,
        throttle: PINThrottlePolicy = .escalating,
        launchOffer: AppLockConfiguration.LaunchOffer? = nil,
        legacyThrottle: AppLockConfiguration.LegacyDefaultsThrottle? = nil
    ) -> AppLockConfiguration {
        AppLockConfiguration(
            keys: keys,
            reasons: .init(unlock: { "unlock" }, enableBiometry: { "enable" }, recovery: { "recover" }),
            defaultGracePeriod: grace,
            throttle: throttle,
            launchOffer: launchOffer,
            legacyThrottle: legacyThrottle
        )
    }

    static func defaults(enabled: Bool) -> UserDefaults {
        let suite = "AppLockTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        if enabled { defaults.set(true, forKey: keys.enabled) }
        return defaults
    }
}

extension Data {
    init(hex: String) {
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            bytes.append(UInt8(hex[index..<next], radix: 16)!)
            index = next
        }
        self.init(bytes)
    }

    func contains(_ needle: Data) -> Bool { range(of: needle) != nil }
}

/// One controller with its fakes.
@MainActor
struct Harness {
    let store: FakeStore
    let auth = FakeAuthenticator()
    let clock = ManualClock()
    let defaults: UserDefaults
    var configuration: AppLockConfiguration

    init(pin: String? = "1234", enabled: Bool = true, configuration: AppLockConfiguration = Fixture.configuration()) throws {
        store = try pin.map { try FakeStore(pin: $0) } ?? FakeStore()
        defaults = Fixture.defaults(enabled: enabled)
        self.configuration = configuration
    }

    func make() -> AppLockController {
        AppLockController(configuration: configuration, store: store, authenticator: auth, defaults: defaults,
                          uptime: clock.uptimeClosure, now: clock.nowClosure)
    }
}
