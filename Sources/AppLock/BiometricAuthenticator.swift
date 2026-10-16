import Foundation
import LocalAuthentication

/// Which biometric sensor the device offers, for button icons and labels.
public enum BiometryKind: Equatable, Sendable {
    case faceID, touchID, opticID

    /// SF Symbol for the PIN pad's biometry key.
    public var systemImage: String {
        switch self {
        case .faceID: "faceid"
        case .touchID: "touchid"
        case .opticID: "opticid"
        }
    }
}

/// The `LocalAuthentication` calls the app lock makes, behind a protocol so tests never touch a
/// real `LAContext` (the Simulator and the Mac test host have no usable biometry, and an `LAContext`
/// cannot be told to succeed).
@MainActor
public protocol BiometricAuthenticating {
    /// `nil` when biometry is missing, not enrolled or locked out.
    func availableBiometry() -> BiometryKind?
    /// `.deviceOwnerAuthenticationWithBiometrics`. False on any failure, cancel or fallback tap:
    /// every one of them leads to the PIN pad, never to the device passcode.
    func authenticateWithBiometrics(reason: String) async -> Bool
    /// True when the device has any owner authentication (biometry or a passcode).
    func canAuthenticateDeviceOwner() -> Bool
    /// `.deviceOwnerAuthentication` (biometry or the device passcode). Used only for recovery:
    /// "Forgot PIN?" and a lock that is on without a stored PIN.
    func authenticateDeviceOwner(reason: String) async -> Bool
}

/// The real `LocalAuthentication` implementation. A NEW `LAContext` per call, never held across
/// calls: a context remembers a recent success for a few seconds, so reusing one across a
/// foreground cycle could silently skip a check.
public struct LocalAuthenticator: BiometricAuthenticating {
    /// Title of the system biometric sheet's fallback button ("Enter PIN"); tapping it ends the
    /// evaluation with `.userFallback`, which lands on the app's PIN pad.
    private let fallbackTitle: @MainActor () -> String

    public init(fallbackTitle: @escaping @MainActor () -> String) {
        self.fallbackTitle = fallbackTitle
    }

    public func availableBiometry() -> BiometryKind? {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else { return nil }
        switch context.biometryType {
        case .faceID: return .faceID
        case .touchID: return .touchID
        case .opticID: return .opticID
        case .none: return nil
        @unknown default: return .faceID
        }
    }

    public func authenticateWithBiometrics(reason: String) async -> Bool {
        let context = LAContext()
        context.localizedFallbackTitle = fallbackTitle()
        return await Self.evaluate(context, policy: .deviceOwnerAuthenticationWithBiometrics, reason: reason)
    }

    public func canAuthenticateDeviceOwner() -> Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }

    public func authenticateDeviceOwner(reason: String) async -> Bool {
        await Self.evaluate(LAContext(), policy: .deviceOwnerAuthentication, reason: reason)
    }

    private static func evaluate(_ context: LAContext, policy: LAPolicy, reason: String) async -> Bool {
        guard context.canEvaluatePolicy(policy, error: nil) else { return false }
        return (try? await context.evaluatePolicy(policy, localizedReason: reason)) ?? false
    }
}
