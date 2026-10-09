import Foundation

/// Header-routed L7 reverse proxy: same method/path/query/body, the upstream is named via `X-L7-*` headers.
///
/// Protocol reference: `lux-l7` `docs/reference/protocol.md` (header mode).
public struct L7Proxy: Sendable, Hashable {
    public static let targetHostHeader = "X-L7-Target-Host"
    public static let targetSchemeHeader = "X-L7-Target-Scheme"
    public static let tokenHeader = "X-L7-Proxy-Token"
    /// Marker on every proxy-generated error response (`X-L7-Proxy: 1`); upstream responses never carry it.
    public static let originHeader = "X-L7-Proxy"

    /// Single canonical default proxy base (scheme + host only).
    public static let defaultBaseURL = URL(string: "https://lum-l7.sky-1.org")!

    public let baseURL: URL
    /// Proxy auth token actually sent as ``tokenHeader``; `nil` when none is sent. Never log it.
    ///
    /// **Token rule:** the token is kept only when `baseURL.host` equals `defaultBaseURL.host`. For any
    /// other base (a user-supplied proxy) it is dropped, so the app's built-in token never leaks to a
    /// third-party host. The package never stores a token; the app supplies it.
    public let token: String?

    /// Validates an https proxy base: host required; path empty or `/` only; no query or fragment.
    /// Returns `nil` for an invalid base. `token` is applied under the token rule on ``token``.
    public init?(baseURL: URL = L7Proxy.defaultBaseURL, token: String? = nil) {
        guard baseURL.scheme?.lowercased() == "https",
              let host = baseURL.host, !host.isEmpty else { return nil }
        if baseURL.fragment != nil { return nil }
        if baseURL.query != nil { return nil }
        let path = baseURL.path
        if !path.isEmpty && path != "/" { return nil }
        var normalized = URLComponents()
        normalized.scheme = "https"
        normalized.host = host
        normalized.port = baseURL.port
        normalized.path = ""
        guard let url = normalized.url else { return nil }
        self.baseURL = url
        self.token = host == Self.defaultBaseURL.host ? token : nil
    }

    /// Rewrites the request URL to the proxy base; preserves path, query, method, body and other headers.
    /// A request without a host is returned unchanged.
    public func route(_ request: URLRequest) -> URLRequest {
        guard let originalURL = request.url,
              let originalHost = originalURL.host else { return request }

        var targetHost = originalHost
        if let port = originalURL.port {
            targetHost = "\(originalHost):\(port)"
        }
        let targetScheme = (originalURL.scheme ?? "https").lowercased()

        var proxyComps = URLComponents(url: baseURL, resolvingAgainstBaseURL: true)
        let origComps = URLComponents(url: originalURL, resolvingAgainstBaseURL: false)
        // Percent-encoded forms only: the upstream must receive the path and query byte-for-byte.
        proxyComps?.percentEncodedPath = origComps?.percentEncodedPath ?? ""
        proxyComps?.percentEncodedQuery = origComps?.percentEncodedQuery
        proxyComps?.fragment = nil

        guard let proxiedURL = proxyComps?.url else { return request }

        var routed = request
        routed.url = proxiedURL
        // Every upstream shares the proxy URL space (`/api?…` on many explorers), and URLCache keys on the URL
        // alone — a cached response or 301 for one target host would be served for another.
        routed.cachePolicy = .reloadIgnoringLocalCacheData
        routed.setValue(targetHost, forHTTPHeaderField: Self.targetHostHeader)
        routed.setValue(targetScheme, forHTTPHeaderField: Self.targetSchemeHeader)
        if let token, !token.isEmpty {
            routed.setValue(token, forHTTPHeaderField: Self.tokenHeader)
        }
        return routed
    }
}

extension L7Proxy: CustomStringConvertible, CustomDebugStringConvertible {
    /// The base URL; the token is redacted so a proxy can be logged safely.
    public var description: String {
        "L7Proxy(\(baseURL.absoluteString), token: \(token == nil ? "none" : "<redacted>"))"
    }

    public var debugDescription: String { description }
}
