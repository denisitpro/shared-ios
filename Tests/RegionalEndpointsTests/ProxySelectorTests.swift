import Foundation
import Synchronization
import Testing
import L7Proxy
@testable import RegionalEndpoints

/// Answers requests from a per-host table; never touches the network.
private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    enum Reply: Sendable { case status(Int), fail(URLError.Code) }
    nonisolated(unsafe) static let table = Mutex<[String: Reply]>([:])
    nonisolated(unsafe) static let seen = Mutex<[URLRequest]>([])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        Self.seen.withLock { $0.append(request) }
        let reply = Self.table.withLock { $0[request.url?.host ?? ""] }
        switch reply {
        case .status(let code):
            let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("ok".utf8))
            client?.urlProtocolDidFinishLoading(self)
        case .fail(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        case nil:
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
        }
    }
}

private func stubSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubURLProtocol.self]
    return URLSession(configuration: configuration)
}

private func proxy(_ host: String) throws -> L7Proxy {
    try #require(L7Proxy(baseURL: URL(string: "https://\(host)")!))
}

struct ProxySelectorTests {
    @Test func healthzProbeIsAliveOn2xx() async throws {
        StubURLProtocol.table.withLock { $0["ok.proxy.test"] = .status(200) }
        let probe = ProxySelector.healthzProbe(session: stubSession())
        #expect(await probe(try proxy("ok.proxy.test"), 3) == .alive)
        let request = try #require(StubURLProtocol.seen.withLock { $0.last { $0.url?.host == "ok.proxy.test" } })
        #expect(request.url?.path == "/healthz")
        #expect(request.httpMethod == "GET")
        #expect(request.timeoutInterval == 3)
    }

    @Test func healthzProbeIsDeadOnNon2xxAndUnreachable() async throws {
        StubURLProtocol.table.withLock {
            $0["bad.proxy.test"] = .status(502)
            $0["down.proxy.test"] = .fail(.cannotConnectToHost)
            $0["offline.proxy.test"] = .fail(.notConnectedToInternet)
        }
        let probe = ProxySelector.healthzProbe(session: stubSession())
        #expect(await probe(try proxy("bad.proxy.test"), 3) == .dead)
        #expect(await probe(try proxy("down.proxy.test"), 3) == .dead)
        #expect(await probe(try proxy("offline.proxy.test"), 3) == .inconclusive)
    }

    @Test func proxySelectorSkipsADeadProxyAfterProbeAll() async throws {
        StubURLProtocol.table.withLock {
            $0["a.proxy.test"] = .fail(.cannotConnectToHost)
            $0["b.proxy.test"] = .status(200)
        }
        let a = try proxy("a.proxy.test"), b = try proxy("b.proxy.test")
        let selector = ProxySelector(policy: .l7Proxy, probe: ProxySelector.healthzProbe(session: stubSession()),
                                     candidates: { [a, b] })
        await selector.probeAll()
        #expect(await selector.isQuarantined(a))
        #expect(await selector.pick() == b)
    }
}
