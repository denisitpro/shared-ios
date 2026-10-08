import Foundation

/// Proxy routing injected into HTTP clients (`nil` routing in a client = direct requests unchanged).
public struct L7Routing: Sendable, Equatable {
    public enum Scope: Sendable, Equatable {
        /// Every request goes through the proxy.
        case allRequests
        /// Only requests whose original URL is in the set (exact URL match).
        case endpoints(Set<URL>)
    }

    public let proxy: L7Proxy
    public let scope: Scope

    public init(proxy: L7Proxy, scope: Scope = .allRequests) {
        self.proxy = proxy
        self.scope = scope
    }

    public func routes(url: URL) -> Bool {
        switch scope {
        case .allRequests:
            return true
        case .endpoints(let set):
            return set.contains(url)
        }
    }

    /// Applies proxy routing when the request's original URL is in scope; otherwise returns it unchanged.
    public func apply(to request: URLRequest) -> URLRequest {
        guard let url = request.url, routes(url: url) else { return request }
        return proxy.route(request)
    }

    /// Task delegate that keeps a proxied request's redirects on the proxy; `nil` for a direct request.
    /// Without it URLSession follows an upstream 3xx `Location` straight to the new host, bypassing the proxy.
    public func redirectDelegate(for request: URLRequest) -> (any URLSessionTaskDelegate)? {
        request.value(forHTTPHeaderField: L7Proxy.targetHostHeader) == nil ? nil : L7RedirectDelegate(proxy: proxy)
    }

    /// A session whose redirects of proxied requests stay on the proxy. Direct requests (out of scope) are
    /// not touched by the delegate. Send requests through ``apply(to:)`` first.
    public func makeSession(configuration: URLSessionConfiguration = .default) -> URLSession {
        URLSession(configuration: configuration, delegate: L7RedirectDelegate(proxy: proxy), delegateQueue: nil)
    }

    /// Whether an HTTP status should trigger endpoint failover (proxied: any non-2xx).
    public static func shouldFailOverHTTP(statusCode: Int, wasRouted: Bool) -> Bool {
        if wasRouted { return true }
        return statusCode >= 500 || statusCode == 429
    }
}
