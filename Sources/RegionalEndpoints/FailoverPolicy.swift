import Foundation

/// What one attempt says about the PATH it used (a host, a proxy server, ...), not about the request.
public enum PathVerdict: Sendable, Equatable {
    /// The path works: make it active, lift its quarantine, return the result.
    case alive
    /// The path is down: quarantine it for the policy's `quarantine` and try the next one.
    case dead
    /// Says nothing about the path (offline, cancelled, a business answer): return to the caller, no state change.
    case inconclusive
}

/// An attempt's answer, reduced to what path selection needs.
public protocol HostResponse: Sendable {
    var statusCode: Int { get }
    /// A response header (case-insensitive); `nil` when absent. Types that cannot expose headers keep the default.
    func value(forHTTPHeaderField field: String) -> String?
    /// The response body, for policies that must tell the app's own backend from whatever else answered
    /// (``FailoverPolicy/standard(recognizer:attemptTimeout:lastAttemptTimeout:quarantine:)``). Default `nil`.
    var body: Data? { get }
    /// True when this answer is the app's health check (e.g. `GET /health`), which the standard policy judges
    /// stricter than an API call. Default `false`.
    var isHealthProbe: Bool { get }
}

extension HostResponse {
    public func value(forHTTPHeaderField field: String) -> String? { nil }
    public var body: Data? { nil }
    public var isHealthProbe: Bool { false }
}

extension HTTPURLResponse: HostResponse {}

/// The app's own definition of "this path is dead": the selector hard-codes none of it.
///
/// Apps that talk to their own backend use ``standard(recognizer:attemptTimeout:lastAttemptTimeout:quarantine:)``
/// and supply only a ``BackendRecognizer``; ``l7Proxy`` and `rateHub` are the other presets.
public struct FailoverPolicy: Sendable {
    public static let defaultAttemptTimeout: TimeInterval = 3
    public static let defaultLastAttemptTimeout: TimeInterval = 10
    public static let defaultQuarantine: TimeInterval = 5 * 60

    /// Verdict on a response that came back. Default: everything is `.alive`.
    public var response: @Sendable (any HostResponse) -> PathVerdict
    /// Verdict on a thrown error. Default: ``unreachable(_:)``.
    public var error: @Sendable (any Error) -> PathVerdict
    /// Timeout handed to an attempt that still has a fallback after it.
    public var attemptTimeout: TimeInterval
    /// Timeout handed to the last candidate (nothing left to fall back to).
    public var lastAttemptTimeout: TimeInterval
    /// How long a dead path is skipped.
    public var quarantine: TimeInterval

    public init(
        response: @escaping @Sendable (any HostResponse) -> PathVerdict = { _ in .alive },
        error: @escaping @Sendable (any Error) -> PathVerdict = { FailoverPolicy.unreachable($0) },
        attemptTimeout: TimeInterval = FailoverPolicy.defaultAttemptTimeout,
        lastAttemptTimeout: TimeInterval = FailoverPolicy.defaultLastAttemptTimeout,
        quarantine: TimeInterval = FailoverPolicy.defaultQuarantine
    ) {
        self.response = response
        self.error = error
        self.attemptTimeout = attemptTimeout
        self.lastAttemptTimeout = lastAttemptTimeout
        self.quarantine = quarantine
    }

    /// Every transport error is the path being dead (#33): TLS and certificate trust (a host with a broken or
    /// missing certificate), DNS, refused, timeout, dropped connection, garbage or unparsable response, redirect
    /// loops. Only errors about the phone itself say nothing about the path and are `.inconclusive`, so an
    /// offline phone quarantines nothing: cancelled, offline, cellular data or roaming off, a call holding the
    /// radio. Non-URL errors (cancellation, the app's own) are `.inconclusive` too.
    public static func unreachable(_ error: any Error) -> PathVerdict {
        guard let code = (error as? URLError)?.code else { return .inconclusive }
        return phoneSideCodes.contains(code) ? .inconclusive : .dead
    }

    /// URL errors caused by the device or the user, not by the path.
    public static let phoneSideCodes: Set<URLError.Code> = [
        .cancelled, .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff, .callIsActive,
    ]
}
