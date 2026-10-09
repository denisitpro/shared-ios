import Foundation
import L7Proxy

/// Picks among live `lux-l7` proxy servers; pair with ``FailoverPolicy/l7Proxy``.
public typealias ProxySelector = HostSelector<L7Proxy>

extension HostSelector where Host == L7Proxy {
    /// Probe for ``ProxySelector``: GET `/healthz` on the proxy base (the `lux-l7` front answers it locally with
    /// 200, never forwarding it upstream). 2xx is `.alive`; any other status is `.dead`; a transport error is
    /// judged by ``FailoverPolicy/unreachable(_:)``.
    public static func healthzProbe(session: URLSession = .shared) -> Probe {
        { proxy, timeout in
            var request = URLRequest(url: proxy.baseURL.appendingPathComponent("healthz"))
            request.httpMethod = "GET"
            request.timeoutInterval = timeout
            request.cachePolicy = .reloadIgnoringLocalCacheData
            do {
                let (_, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else { return .dead }
                return (200..<300).contains(http.statusCode) ? .alive : .dead
            } catch {
                return FailoverPolicy.unreachable(error)
            }
        }
    }
}
