import Foundation
import L7Proxy

extension FailoverPolicy {
    /// Preset for live `lux-l7` proxy servers (protocol: `lux-l7` `docs/reference/protocol.md`).
    ///
    /// - A transport error is judged by ``unreachable(_:)``.
    /// - A proxy-generated answer (`X-L7-Proxy: 1`) with 429, 502 or 504 means this proxy is overloaded or cannot
    ///   forward: `.dead`. With 401, 403 or 407 it is an auth or policy answer, not a dead server: `.inconclusive`.
    /// - Anything else, including an upstream's own 4xx/5xx (no marker), is `.alive`.
    public static let l7Proxy = FailoverPolicy(
        response: { response in
            guard response.value(forHTTPHeaderField: L7Proxy.originHeader) == "1" else { return .alive }
            switch response.statusCode {
            case 429, 502, 504: return .dead
            case 401, 403, 407: return .inconclusive
            default: return .alive
            }
        }
    )
}
