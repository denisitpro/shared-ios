import Foundation

/// Tells ``FailoverPolicy/standard(recognizer:attemptTimeout:lastAttemptTimeout:quarantine:)`` which answers come
/// from the app's own backend. Anything in front of it (an ingress default backend on an undeployed host, a CDN
/// or WAF page, a proxy, a crashed upstream) answers in some other shape, and that path is dead.
public struct BackendRecognizer: Sendable {
    /// True when the answer, at any status, is the backend speaking (its error envelope, its JSON). It must accept
    /// the backend's successes too: an answer it rejects is a dead host, except 204, 304 and a 2xx image.
    public var isOwnAnswer: @Sendable (any HostResponse) -> Bool
    /// True when a health-probe answer is the backend's healthy answer.
    public var isHealthy: @Sendable (any HostResponse) -> Bool

    public init(
        isOwnAnswer: @escaping @Sendable (any HostResponse) -> Bool,
        isHealthy: @escaping @Sendable (any HostResponse) -> Bool
    ) {
        self.isOwnAnswer = isOwnAnswer
        self.isHealthy = isHealthy
    }

    /// The common shape: errors are `{"error":{"code":"<non-empty string>", ...}}` at any status, and non-empty
    /// JSON of any kind on 2xx. The health answer is a JSON object where every key in `healthKeys` is a non-empty
    /// string (and `status`, when listed, is `"ok"`).
    public static func errorEnvelope(healthKeys: [String]) -> BackendRecognizer {
        BackendRecognizer(
            isOwnAnswer: { response in
                if let error = jsonObject(response.body)?["error"] as? [String: Any],
                   let code = error["code"] as? String, !code.isEmpty { return true }
                guard (200 ..< 300).contains(response.statusCode), let data = response.body, !data.isEmpty else { return false }
                return (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) != nil
            },
            isHealthy: { response in
                guard let object = jsonObject(response.body) else { return false }
                return healthKeys.allSatisfy { key in
                    guard let value = object[key] as? String, !value.isEmpty else { return false }
                    return key != "status" || value == "ok"
                }
            }
        )
    }

    private static func jsonObject(_ data: Data?) -> [String: Any]? {
        guard let data, !data.isEmpty else { return nil }
        // Health answers and error envelopes are JSON objects.
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

extension FailoverPolicy {
    /// The one rule set for apps that talk to their own backend through several hosts (#33). An error on any
    /// host must never break the app: it moves to the next host.
    ///
    /// - Transport errors: ``unreachable(_:)`` (dead except phone-side errors).
    /// - Health probe (``HostResponse/isHealthProbe``): alive only on 2xx that the recognizer calls healthy.
    /// - Any other answer: alive when the recognizer calls it the backend's own, or on 204/304 or a 2xx image;
    ///   every other answer is dead.
    ///
    /// The selector's safety net still holds: when every host is quarantined they are cleared and the whole chain
    /// is walked again, so a wrong "dead" never strands the app.
    public static func standard(
        recognizer: BackendRecognizer,
        attemptTimeout: TimeInterval = FailoverPolicy.defaultAttemptTimeout,
        lastAttemptTimeout: TimeInterval = FailoverPolicy.defaultLastAttemptTimeout,
        quarantine: TimeInterval = FailoverPolicy.defaultQuarantine
    ) -> FailoverPolicy {
        FailoverPolicy(
            response: { standardVerdict(for: $0, recognizer: recognizer) },
            error: { unreachable($0) },
            attemptTimeout: attemptTimeout,
            lastAttemptTimeout: lastAttemptTimeout,
            quarantine: quarantine
        )
    }

    /// The response half of ``standard(recognizer:attemptTimeout:lastAttemptTimeout:quarantine:)``.
    public static func standardVerdict(for response: any HostResponse, recognizer: BackendRecognizer) -> PathVerdict {
        if response.isHealthProbe {
            return (200 ..< 300).contains(response.statusCode) && recognizer.isHealthy(response) ? .alive : .dead
        }
        if recognizer.isOwnAnswer(response) { return .alive }
        if response.statusCode == 204 || response.statusCode == 304 { return .alive }
        if (200 ..< 300).contains(response.statusCode),
           response.value(forHTTPHeaderField: "Content-Type")?.lowercased().hasPrefix("image/") == true { return .alive }
        return .dead
    }
}
