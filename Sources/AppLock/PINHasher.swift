import CommonCrypto
import CryptoKit
import Foundation
import Security

/// A stored PIN record. Only a salted hash is ever stored, never the digits.
///
/// Two on-disk formats are read, one is written:
/// - **PBKDF2 v1** (written; finsumo's existing format): 49 opaque bytes
///   `[0x01][16-byte salt][32-byte PBKDF2-HMAC-SHA256, 100,000 iterations]`.
/// - **Salted SHA-256** (read only; sigma-tracker's existing format): JSON
///   `{"salt": <base64>, "hash": <base64 SHA-256(salt + pin)>}`. A successful unlock rewrites it as
///   PBKDF2 v1 (`needsUpgrade`).
///
/// The two cannot be confused: a v1 record starts with byte `0x01`, JSON with `{`.
///
/// A 4-digit PIN has 10,000 values, so no hash keeps an extracted record safe for long; the real
/// protection is the Keychain item being `WhenUnlockedThisDeviceOnly` plus the PIN pad's throttle.
/// The salt and the slow hash still stop a precomputed table and make each offline guess cost.
public enum PINRecord: Equatable, Sendable {
    case pbkdf2(salt: Data, hash: Data)
    case saltedSHA256(salt: Data, hash: Data)

    /// True for a legacy record that should be rewritten in the current format.
    public var needsUpgrade: Bool {
        if case .saltedSHA256 = self { return true }
        return false
    }

    /// Parses a stored item; nil for anything neither format could have produced.
    public init?(data: Data) {
        if data.count == PINHasher.recordLength, data.first == PINHasher.version {
            let bytes = [UInt8](data)
            self = .pbkdf2(
                salt: Data(bytes[1..<(1 + PINHasher.saltLength)]),
                hash: Data(bytes[(1 + PINHasher.saltLength)...])
            )
            return
        }
        guard data.first == UInt8(ascii: "{"),
              let legacy = try? JSONDecoder().decode(LegacySHA256Record.self, from: data),
              !legacy.salt.isEmpty, legacy.hash.count == PINHasher.hashLength else { return nil }
        self = .saltedSHA256(salt: legacy.salt, hash: legacy.hash)
    }

    /// The bytes to store. Only PBKDF2 records are ever written.
    public var data: Data {
        switch self {
        case .pbkdf2(let salt, let hash):
            var record = Data([PINHasher.version])
            record.append(salt)
            record.append(hash)
            return record
        case .saltedSHA256(let salt, let hash):
            // Kept encodable for tests and for a store that must hand the item back unchanged.
            return (try? JSONEncoder().encode(LegacySHA256Record(salt: salt, hash: hash))) ?? Data()
        }
    }

    /// Constant-time check of `pin` against this record. False for a malformed PIN.
    public func matches(_ pin: String) -> Bool {
        guard AppLockPIN.isValid(pin) else { return false }
        switch self {
        case .pbkdf2(let salt, let hash):
            guard let candidate = PINHasher.derive(pin: pin, salt: salt) else { return false }
            return PINHasher.constantTimeEquals(candidate, hash)
        case .saltedSHA256(let salt, let hash):
            let candidate = Data(SHA256.hash(data: salt + Data(pin.utf8)))
            return PINHasher.constantTimeEquals(candidate, hash)
        }
    }
}

/// sigma-tracker's `PINRecord` JSON (`Codable` with `Data` fields, i.e. base64 strings).
private struct LegacySHA256Record: Codable {
    var salt: Data
    var hash: Data
}

public enum PINHasher {
    public static let version: UInt8 = 1
    public static let saltLength = 16
    public static let hashLength = 32
    public static let iterations: UInt32 = 100_000
    public static var recordLength: Int { 1 + saltLength + hashLength }

    /// A fresh random salt plus the derived hash. Throws when the PIN is malformed or the system
    /// random generator fails (never falls back to a weaker source).
    public static func makeRecord(pin: String) throws -> PINRecord {
        guard AppLockPIN.isValid(pin) else { throw AppLockError.invalidPIN }
        var salt = Data(count: saltLength)
        let status = salt.withUnsafeMutableBytes { buffer in
            SecRandomCopyBytes(kSecRandomDefault, saltLength, buffer.baseAddress!)
        }
        guard status == errSecSuccess, let hash = derive(pin: pin, salt: salt) else {
            throw AppLockError.randomFailed
        }
        return .pbkdf2(salt: salt, hash: hash)
    }

    /// Compares every byte regardless of where the first difference is.
    static func constantTimeEquals(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for (x, y) in zip(a, b) { diff |= x ^ y }
        return diff == 0
    }

    static func derive(pin: String, salt: Data) -> Data? {
        let password = Array(pin.utf8)
        var derived = [UInt8](repeating: 0, count: hashLength)
        let status = salt.withUnsafeBytes { saltBuffer -> Int32 in
            password.withUnsafeBufferPointer { passwordBuffer in
                passwordBuffer.baseAddress!.withMemoryRebound(to: Int8.self, capacity: password.count) { passwordPtr in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passwordPtr, password.count,
                        saltBuffer.bindMemory(to: UInt8.self).baseAddress!, salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        iterations,
                        &derived, hashLength
                    )
                }
            }
        }
        return status == kCCSuccess ? Data(derived) : nil
    }
}
