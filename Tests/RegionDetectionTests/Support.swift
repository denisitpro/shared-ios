import Foundation
import Synchronization
@testable import RegionDetection

/// In-memory store.
final class MemoryStore: RegionStore {
    private let value = Mutex<DetectedRegion?>(nil)
    init(_ initial: DetectedRegion? = nil) { value.withLock { $0 = initial } }
    var stored: DetectedRegion? { value.withLock { $0 } }
    func load() -> DetectedRegion? { stored }
    func save(_ region: DetectedRegion) { value.withLock { $0 = region } }
}

/// Scripted fetch: per-host responses, call log, optional delay.
final class FakeNetwork: Sendable {
    enum Reply: Sendable { case text(String), fail }
    private let replies: Mutex<[String: Reply]>
    private let calls = Mutex<[String]>([])
    let delay: Duration

    init(_ replies: [String: Reply], delay: Duration = .zero) {
        self.replies = Mutex(replies)
        self.delay = delay
    }

    var callCount: Int { calls.withLock { $0.count } }
    var hosts: [String] { calls.withLock { $0 } }
    func set(_ host: String, _ reply: Reply) { replies.withLock { $0[host] = reply } }

    var fetch: RegionDetector.Fetch {
        { [self] url in
            let host = url.host ?? ""
            calls.withLock { $0.append(host) }
            if delay > .zero { try await Task.sleep(for: delay) }
            switch replies.withLock({ $0[host] }) {
            case .text(let body): return Data(body.utf8)
            case .fail, nil: throw URLError(.notConnectedToInternet)
            }
        }
    }
}

let cfHost = "cloudflare.com"
let isHost = "api.country.is"
func trace(_ loc: String) -> String { "fl=1\nip=1.2.3.4\nloc=\(loc)\ntls=TLSv1.3\n" }
func countryIsJSON(_ c: String) -> String { #"{"ip":"1.2.3.4","country":"\#(c)"}"# }
func region(_ code: String?, at date: Date = Date(timeIntervalSince1970: 1_000)) -> DetectedRegion {
    DetectedRegion(countryCode: code, checkedAt: date, source: "cloudflare")
}
