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
}

extension HostResponse {
    public func value(forHTTPHeaderField field: String) -> String? { nil }
}

extension HTTPURLResponse: HostResponse {}

/// The app's own definition of "this path is dead": the selector hard-codes none of it.
///
/// The package ships no status lists. Every app writes its own `response` / `error` closures; the only preset is
/// ``l7Proxy`` because proxy semantics belong to the shared `L7Proxy` module.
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

    /// "The path cannot be reached" is `.dead`: timeout, refused connection, host not found, DNS failure, TLS
    /// handshake failure, dropped connection, garbage response. Everything else (offline, cancelled, non-URL
    /// errors) says nothing about the path and is `.inconclusive`: an offline phone must not quarantine every host.
    public static func unreachable(_ error: any Error) -> PathVerdict {
        guard let code = (error as? URLError)?.code else { return .inconclusive }
        switch code {
        case .timedOut, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed,
             .networkConnectionLost, .secureConnectionFailed, .badServerResponse:
            return .dead
        default:
            return .inconclusive
        }
    }
}
