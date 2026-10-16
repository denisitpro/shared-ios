import Foundation
import RegionalEndpoints

/// One request the client hands to the transport. The API key header is already in `headers`.
public struct RateHubHTTPRequest: Sendable, Equatable {
    public var url: URL
    public var method: String
    public var headers: [String: String]
    public var body: Data?
    /// The per-attempt timeout chosen by the host selector's policy (`URLRequest.timeoutInterval`).
    public var timeout: TimeInterval

    public init(url: URL, method: String, headers: [String: String] = [:], body: Data? = nil, timeout: TimeInterval) {
        self.url = url; self.method = method; self.headers = headers; self.body = body; self.timeout = timeout
    }
}

/// A transport answer. Conforms to `HostResponse` so the host selector can judge it with the app's policy.
public struct RateHubHTTPResponse: HostResponse, Equatable {
    public let statusCode: Int
    public let headers: [String: String]
    public let body: Data

    public init(statusCode: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.statusCode = statusCode; self.headers = headers; self.body = body
    }

    public func value(forHTTPHeaderField field: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(field) == .orderedSame }?.value
    }

    /// `Retry-After` in seconds (rate-hub always sends an integer, never an HTTP date); `nil` when absent, not a
    /// number or negative.
    public var retryAfter: TimeInterval? {
        guard let raw = value(forHTTPHeaderField: "Retry-After"),
              let seconds = TimeInterval(raw.trimmingCharacters(in: .whitespaces)), seconds >= 0 else { return nil }
        return seconds
    }
}

/// How requests leave the process. The package only ships the `URLSession` one; tests inject a stub, so no test
/// touches the network. A transport throws on network errors and returns every HTTP status as a response.
public protocol RateHubTransport: Sendable {
    func send(_ request: RateHubHTTPRequest) async throws -> RateHubHTTPResponse
}

/// `URLSession` transport. Inject a session when the app needs its own delegate (for example a trust policy).
public struct URLSessionRateHubTransport: RateHubTransport {
    public let session: URLSession

    public init(session: URLSession = .shared) { self.session = session }

    public func send(_ request: RateHubHTTPRequest) async throws -> RateHubHTTPResponse {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        urlRequest.timeoutInterval = request.timeout
        for (name, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: name) }
        urlRequest.httpBody = request.body
        let (data, response) = try await session.data(for: urlRequest)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            if let key = key as? String, let value = value as? String { headers[key] = value }
        }
        return RateHubHTTPResponse(statusCode: http.statusCode, headers: headers, body: data)
    }
}

/// How the app authenticates. The key VALUE comes from the app at runtime; the package holds none.
/// The provider is read per request, so a Developer override applies without a relaunch.
public struct RateHubAuth: Sendable {
    /// Header fields to add to every request; empty values are skipped.
    public var headers: @Sendable () -> [String: String]

    public init(headers: @escaping @Sendable () -> [String: String]) { self.headers = headers }

    /// The classic deployment's `X-API-Key` header. A blank key adds no header (rate-hub then answers 401).
    public static func apiKey(_ key: @escaping @Sendable () -> String) -> RateHubAuth {
        RateHubAuth {
            let value = key().trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? [:] : [apiKeyHeader: value]
        }
    }

    /// No authentication (tests, an open local deployment).
    public static let none = RateHubAuth { [:] }

    public static let apiKeyHeader = "X-API-Key"
}
