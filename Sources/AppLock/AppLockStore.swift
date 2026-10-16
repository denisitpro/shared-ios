import Foundation
import Security
import Synchronization

public enum AppLockError: Error, Equatable, Sendable {
    /// Not exactly `AppLockPIN.length` ASCII digits.
    case invalidPIN
    /// The system random generator or the key derivation failed; nothing was written.
    case randomFailed
    /// A Keychain write failed; the previous item (if any) is untouched.
    case keychainWriteFailed(OSStatus)
    /// The Keychain could not answer right now (e.g. `errSecInteractionNotAllowed` before the first
    /// unlock after boot). Never to be read as "no PIN".
    case keychainUnavailable(OSStatus)
    /// A settings action needs a fresh `AppLockProof` from this controller.
    case proofRequired
    /// The action needs the lock to be on (or off, for enabling).
    case wrongLockState
}

/// Where the app lock keeps its secrets: the PIN record and the wrong-PIN throttle.
/// Production: `KeychainAppLockStore`. Tests and UI-test launches: `InMemoryAppLockStore`.
public protocol AppLockStoring: Sendable {
    /// The stored PIN item, `nil` only when there is definitely none. Throws
    /// `AppLockError.keychainUnavailable` when the Keychain cannot answer.
    func loadPIN() throws -> Data?
    /// Replaces the PIN item; a failed write keeps the previous one.
    func savePIN(_ record: Data) throws
    /// Deletes the PIN and the throttle.
    func deletePIN()
    /// A fresh state when nothing (or nothing readable) is stored.
    func loadThrottle() -> PINThrottleState
    /// Throws when the write was refused; the controller then keeps counting in memory.
    func saveThrottle(_ state: PINThrottleState) throws
}

/// The four `SecItem*` calls, injectable so the Keychain store is tested without the real Keychain.
public struct KeychainClient: Sendable {
    public var copyMatching: @Sendable (_ query: [String: Any]) -> (status: OSStatus, data: Data?)
    public var add: @Sendable (_ attributes: [String: Any]) -> OSStatus
    public var update: @Sendable (_ query: [String: Any], _ attributes: [String: Any]) -> OSStatus
    public var delete: @Sendable (_ query: [String: Any]) -> OSStatus

    public init(
        copyMatching: @escaping @Sendable ([String: Any]) -> (status: OSStatus, data: Data?),
        add: @escaping @Sendable ([String: Any]) -> OSStatus,
        update: @escaping @Sendable ([String: Any], [String: Any]) -> OSStatus,
        delete: @escaping @Sendable ([String: Any]) -> OSStatus
    ) {
        self.copyMatching = copyMatching
        self.add = add
        self.update = update
        self.delete = delete
    }

    public static let live = KeychainClient(
        copyMatching: { query in
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            return (status, result as? Data)
        },
        add: { SecItemAdd($0 as CFDictionary, nil) },
        update: { SecItemUpdate($0 as CFDictionary, $1 as CFDictionary) },
        delete: { SecItemDelete($0 as CFDictionary) }
    )
}

/// Two generic-password items under one service: the PIN record and the throttle state.
///
/// - Accessibility `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, never synchronizable: the PIN is
///   neither copied to iCloud Keychain nor restored onto another device from a backup. A restored
///   device therefore arrives with the lock flag on and no PIN, which the controller handles as a
///   recovery (prove the device owner, then choose a new PIN).
/// - Writes update in place and add only when absent, so a failed write keeps the old PIN (never
///   delete-then-add, which could leave the lock with no PIN). Every write re-applies the
///   accessibility class, moving an older item to it.
/// - `service` / `pinAccount` are the app's existing names, so a PIN stored before adopting this
///   package keeps working: finsumo `com.sumoapps.finsumo.applock` / `pin`, sigma-tracker
///   `app.sigma9.SigmaTracker.applock` / `pin` (+ `throttle`).
public struct KeychainAppLockStore: AppLockStoring {
    public var service: String
    public var pinAccount: String
    public var throttleAccount: String
    private let client: KeychainClient

    public init(service: String, pinAccount: String = "pin", throttleAccount: String = "throttle",
                client: KeychainClient = .live) {
        self.service = service
        self.pinAccount = pinAccount
        self.throttleAccount = throttleAccount
        self.client = client
    }

    public func loadPIN() throws -> Data? {
        let (status, data) = read(pinAccount)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data else { throw AppLockError.keychainUnavailable(status) }
        return data
    }

    public func savePIN(_ record: Data) throws {
        let status = write(record, account: pinAccount)
        guard status == errSecSuccess else { throw AppLockError.keychainWriteFailed(status) }
    }

    public func deletePIN() {
        _ = client.delete(baseQuery(pinAccount))
        _ = client.delete(baseQuery(throttleAccount))
    }

    public func loadThrottle() -> PINThrottleState {
        let (status, data) = read(throttleAccount)
        guard status == errSecSuccess, let data,
              let state = try? JSONDecoder().decode(PINThrottleState.self, from: data) else {
            return PINThrottleState()
        }
        return state
    }

    public func saveThrottle(_ state: PINThrottleState) throws {
        let data = try JSONEncoder().encode(state)
        let status = write(data, account: throttleAccount)
        guard status == errSecSuccess else { throw AppLockError.keychainWriteFailed(status) }
    }

    func baseQuery(_ account: String) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse!,
        ]
        #if os(macOS)
        query[kSecUseDataProtectionKeychain as String] = true
        #endif
        return query
    }

    private func read(_ account: String) -> (status: OSStatus, data: Data?) {
        var query = baseQuery(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        return client.copyMatching(query)
    }

    private func write(_ data: Data, account: String) -> OSStatus {
        let query = baseQuery(account)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let updateStatus = client.update(query, attributes)
        guard updateStatus == errSecItemNotFound else { return updateStatus }
        return client.add(query.merging(attributes) { _, new in new })
    }
}

/// In-memory store for unit tests, previews and UI-test launches: never touches the Keychain.
public final class InMemoryAppLockStore: AppLockStoring {
    private struct State {
        var pin: Data?
        var throttle = PINThrottleState()
    }

    private let state = Mutex(State())

    public init(pin: Data? = nil) {
        state.withLock { $0.pin = pin }
    }

    /// Convenience for tests and UI-test launches: a store already holding `pin`.
    public convenience init(pin: String) throws {
        self.init(pin: try PINHasher.makeRecord(pin: pin).data)
    }

    public func loadPIN() throws -> Data? { state.withLock { $0.pin } }
    public func savePIN(_ record: Data) throws { state.withLock { $0.pin = record } }
    public func deletePIN() { state.withLock { $0 = State() } }
    public func loadThrottle() -> PINThrottleState { state.withLock { $0.throttle } }
    public func saveThrottle(_ throttle: PINThrottleState) throws { state.withLock { $0.throttle = throttle } }
}
