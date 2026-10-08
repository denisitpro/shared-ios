import Foundation

/// Re-routes the redirect of a proxied request through the proxy. Redirects of direct requests
/// (no `X-L7-Target-Host` on the task's original request) pass through untouched, so it is safe as a
/// session-wide delegate.
public final class L7RedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    let proxy: L7Proxy

    public init(proxy: L7Proxy) {
        self.proxy = proxy
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask,
                           willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest) async -> URLRequest? {
        guard task.originalRequest?.value(forHTTPHeaderField: L7Proxy.targetHostHeader) != nil else { return request }
        guard let url = request.url else { return nil }
        // A relative `Location` resolves against the proxy itself: keep the current upstream target.
        if url.host == proxy.baseURL.host, url.port == proxy.baseURL.port {
            var kept = request
            kept.cachePolicy = .reloadIgnoringLocalCacheData
            for header in [L7Proxy.targetHostHeader, L7Proxy.targetSchemeHeader, L7Proxy.tokenHeader] {
                kept.setValue(task.currentRequest?.value(forHTTPHeaderField: header), forHTTPHeaderField: header)
            }
            return kept
        }
        return proxy.route(request)
    }
}
