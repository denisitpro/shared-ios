import Foundation

/// The app lock's PIN rule: exactly four ASCII digits. Both apps used four digits; the stored record
/// does not encode a length, so the length is fixed rather than configurable (a different length
/// would make every existing PIN fail validation).
public enum AppLockPIN {
    public static let length = 4

    /// Exactly `length` ASCII digits. Checked on every write AND every verify, so a malformed string
    /// is never hashed into a record and never reaches the comparison.
    public static func isValid(_ pin: String) -> Bool {
        pin.utf8.count == length && pin.utf8.allSatisfy { $0 >= 0x30 && $0 <= 0x39 }
    }
}

/// The create -> confirm pair every PIN setup goes through (turning the lock on, changing the PIN,
/// choosing a new one after recovery). A value type with no I/O, so the mismatch rule is tested
/// directly; a mismatch restarts at `.create`.
public struct PINSetupFlow: Equatable, Sendable {
    public enum Step: Equatable, Sendable { case create, confirm }

    public enum Outcome: Equatable, Sendable {
        /// First entry accepted; ask for it again.
        case confirmNeeded
        /// The second entry differed; the flow restarted at `.create`.
        case mismatch
        /// Both entries matched.
        case completed(String)
        /// Not a well-formed PIN; nothing changed.
        case invalid
    }

    public private(set) var step: Step = .create
    private var firstEntry: String?

    public init() {}

    public mutating func submit(_ pin: String) -> Outcome {
        guard AppLockPIN.isValid(pin) else { return .invalid }
        switch step {
        case .create:
            firstEntry = pin
            step = .confirm
            return .confirmNeeded
        case .confirm:
            let first = firstEntry
            firstEntry = nil
            step = .create
            // Not a secret comparison: both values are what the user just typed on this screen.
            return first == pin ? .completed(pin) : .mismatch
        }
    }
}
