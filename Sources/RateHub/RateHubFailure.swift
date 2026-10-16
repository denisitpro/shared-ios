import Foundation
import RegionalEndpoints

/// rate-hub's error body `{"error": {"code", "message", "id", "origin"}}`. `id` and `origin` are newer than
/// `code`/`message`: an older host omits them, and a value of an unexpected type reads as absent. Nothing here
/// switches on them; decisions stay on the HTTP status and the string `code`.
public struct RateHubErrorBody: Sendable, Equatable, Decodable {
    public let code: String
    public let message: String
    public let id: Int?
    public let origin: String?

    private struct Envelope: Decodable {
        struct Detail: Decodable {
            let code: String
            let message: String?
            let id: Int?
            let origin: String?

            enum CodingKeys: String, CodingKey { case code, message, id, origin }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                code = try c.decode(String.self, forKey: .code)
                message = c.rateHubOptional(String.self, forKey: .message)
                id = c.rateHubOptional(Int.self, forKey: .id)
                origin = c.rateHubOptional(String.self, forKey: .origin)
            }
        }
        let error: Detail
    }

    public init(code: String, message: String = "", id: Int? = nil, origin: String? = nil) {
        self.code = code; self.message = message; self.id = id; self.origin = origin
    }

    public init(from decoder: Decoder) throws {
        let detail = try Envelope(from: decoder).error
        self.init(code: detail.code, message: detail.message ?? "", id: detail.id, origin: detail.origin)
    }

    /// The error body of a response, if it has that shape.
    public static func parse(_ data: Data) -> RateHubErrorBody? {
        try? JSONDecoder().decode(RateHubErrorBody.self, from: data)
    }
}

/// Why a request produced no (or no complete) answer. Surfaced to the caller; the client never swallows a
/// `Retry-After`.
public enum RateHubFailure: Error, Sendable, Equatable {
    /// A final non-200 answer, or a 429/503 that outlasted the retry budget. `retryAfter` is the server's
    /// `Retry-After` in seconds, so the app can pause its own scheduling.
    case http(status: Int, retryAfter: TimeInterval?, error: RateHubErrorBody?)
    /// A 200 whose body is not a rate-hub response.
    case undecodable
    /// Every host failed at the transport (description of the last error).
    case transport(String)
    /// The task was cancelled.
    case cancelled

    /// 401: the API key is missing or unknown. Not a host failure; failing over would only hide a wrong key.
    public var isAuthRejected: Bool {
        if case .http(401, _, _) = self { true } else { false }
    }

    /// The server's `Retry-After`, when this failure carries one.
    public var retryAfter: TimeInterval? {
        if case .http(_, let seconds, _) = self { seconds } else { nil }
    }
}

/// Exponential back-off for the client's own retries.
public struct RateHubRetryPolicy: Sendable, Equatable {
    /// Requests per batch, the first one included.
    public var maxAttempts: Int
    public var baseDelay: Duration
    /// The longest single wait this client will sit through. A server asking for longer (`Retry-After` above this)
    /// is honoured by NOT retrying in this run: the failure carries the `Retry-After` and the app decides.
    public var maxDelay: Duration

    public init(maxAttempts: Int = 3, baseDelay: Duration = .seconds(1), maxDelay: Duration = .seconds(10)) {
        self.maxAttempts = maxAttempts; self.baseDelay = baseDelay; self.maxDelay = maxDelay
    }

    /// Wait before retry number `attempt` (1 = the first retry): `baseDelay x 2^(attempt-1)` scaled by a jitter
    /// factor in [0.5, 1.0), never shorter than the server's `retryAfter`. `nil` means give up: attempts
    /// exhausted, or the required wait exceeds `maxDelay`.
    public func delay(beforeRetry attempt: Int, retryAfter: TimeInterval?, jitter: Double) -> Duration? {
        guard attempt >= 1, attempt < maxAttempts else { return nil }
        let exponential = baseDelay * (1 << min(attempt - 1, 20))
        let jittered = exponential * (0.5 + 0.5 * min(max(jitter, 0), 1))
        let floor = retryAfter.map { Duration.milliseconds(Int64(($0 * 1000).rounded(.up))) } ?? .zero
        let wait = max(jittered, floor)
        return wait <= maxDelay ? wait : nil
    }
}

extension FailoverPolicy {
    /// The rate-hub host-failover policy; the defaults reproduce finsumo's current resolver exactly
    /// (`RateHubEndpointResolver`, finsumo#545):
    ///
    /// - a response with status 403, 404, 429 or 500...599 is `.dead` (deploy placeholders and WAF answers,
    ///   throttling, server errors); everything else, 401 included, is `.alive` (a wrong key is not a host failure);
    /// - a thrown error is `.dead` except cancellation (`.inconclusive`), so an offline phone quarantines every
    ///   host, as today. Pass `strictErrors: false` to use ``FailoverPolicy/unreachable(_:)`` instead, which keeps
    ///   "offline" inconclusive and the host list unpoisoned;
    /// - quarantine 300 s, and a flat 6 s timeout for every attempt.
    ///
    /// sigma-tracker's resolver has the same status list and quarantine; its 503 handling maps onto the same
    /// `.dead` (see the README migration table).
    public static func rateHub(
        attemptTimeout: TimeInterval = 6,
        lastAttemptTimeout: TimeInterval = 6,
        quarantine: TimeInterval = 5 * 60,
        strictErrors: Bool = true
    ) -> FailoverPolicy {
        FailoverPolicy(
            response: { RateHubFailoverStatus.isFailover($0.statusCode) ? .dead : .alive },
            error: { error in
                if strictErrors {
                    return (error as? URLError)?.code == .cancelled ? .inconclusive : .dead
                }
                return FailoverPolicy.unreachable(error)
            },
            attemptTimeout: attemptTimeout,
            lastAttemptTimeout: lastAttemptTimeout,
            quarantine: quarantine
        )
    }
}

/// The statuses that mean "this host is the wrong place right now".
public enum RateHubFailoverStatus {
    public static func isFailover(_ statusCode: Int) -> Bool {
        switch statusCode {
        case 403, 404, 429, 500...599: true
        default: false
        }
    }
}
