import Foundation
import Testing
@testable import L7Proxy

struct L7ProxyTests {
    private func proxy(_ base: String, token: String? = nil) throws -> L7Proxy {
        try #require(L7Proxy(baseURL: URL(string: base)!, token: token))
    }

    private func redirect(_ delegate: L7RedirectDelegate, task: URLSessionTask, to location: String,
                          status: Int = 302) async -> URLRequest? {
        let response = HTTPURLResponse(url: task.originalRequest!.url!, statusCode: status, httpVersion: nil,
                                       headerFields: nil)!
        return await delegate.urlSession(URLSession.shared, task: task, willPerformHTTPRedirection: response,
                                         newRequest: URLRequest(url: URL(string: location)!))
    }

    // MARK: Base URL validation

    @Test func initAcceptsValidBaseURLs() {
        #expect(L7Proxy(baseURL: URL(string: "https://proxy.example.com")!) != nil)
        #expect(L7Proxy(baseURL: URL(string: "https://proxy.example.com/")!) != nil)
        #expect(L7Proxy(baseURL: URL(string: "https://proxy.example.com:8443")!) != nil)
    }

    @Test func initRejectsInvalidBaseURLs() {
        #expect(L7Proxy(baseURL: URL(string: "http://proxy.example.com")!) == nil)
        #expect(L7Proxy(baseURL: URL(string: "https://proxy.example.com/extra")!) == nil)
        #expect(L7Proxy(baseURL: URL(string: "https://proxy.example.com?x=1")!) == nil)
        #expect(L7Proxy(baseURL: URL(string: "https://proxy.example.com#frag")!) == nil)
        #expect(L7Proxy(baseURL: URL(string: "https://")!) == nil)
    }

    @Test func defaultInitUsesTheDefaultBase() throws {
        let proxy = try #require(L7Proxy())
        #expect(proxy.baseURL == L7Proxy.defaultBaseURL)
        #expect(L7Proxy.defaultBaseURL.absoluteString == "https://lum-l7.sky-1.org")
    }

    // MARK: Routing

    @Test func routeRewritesURLPreservesPathAndQuery() throws {
        let proxy = try proxy("https://lum-l7.sky-1.org")
        var req = URLRequest(url: URL(string: "https://testnet.arcscan.app/api?module=account&action=txlist&address=0xabc")!)
        req.httpMethod = "GET"
        req.setValue("keep-me", forHTTPHeaderField: "X-Custom")

        let routed = proxy.route(req)
        #expect(routed.url?.host == "lum-l7.sky-1.org")
        #expect(routed.url?.path == "/api")
        #expect(routed.url?.query == "module=account&action=txlist&address=0xabc")
        #expect(routed.httpMethod == "GET")
        #expect(routed.value(forHTTPHeaderField: "X-Custom") == "keep-me")
        #expect(routed.value(forHTTPHeaderField: L7Proxy.targetHostHeader) == "testnet.arcscan.app")
        #expect(routed.value(forHTTPHeaderField: L7Proxy.targetSchemeHeader) == "https")
        #expect(routed.cachePolicy == .reloadIgnoringLocalCacheData)
    }

    @Test func routePreservesPercentEncodedPathAndQueryByteForByte() throws {
        let proxy = try proxy("https://proxy.example.net")
        let original = "https://rpc.example.com/v2/a%2Fb?api-key=k%2B1&q=a+b&e=%3D"
        let routed = proxy.route(URLRequest(url: URL(string: original)!))
        #expect(routed.url?.absoluteString == "https://proxy.example.net/v2/a%2Fb?api-key=k%2B1&q=a+b&e=%3D")
    }

    @Test func routeIncludesPortInTargetHostWhenExplicit() throws {
        let proxy = try proxy("https://lum-l7.sky-1.org")
        var req = URLRequest(url: URL(string: "https://rpc.example.com:8545/")!)
        req.httpMethod = "POST"
        req.httpBody = Data("{}".utf8)

        let routed = proxy.route(req)
        #expect(routed.value(forHTTPHeaderField: L7Proxy.targetHostHeader) == "rpc.example.com:8545")
        #expect(routed.httpBody == Data("{}".utf8))
    }

    @Test func routeKeepsTheOriginalSchemeInTargetHeader() throws {
        let proxy = try proxy("https://proxy.example.net")
        let routed = proxy.route(URLRequest(url: URL(string: "http://plain.example.com/x")!))
        #expect(routed.value(forHTTPHeaderField: L7Proxy.targetSchemeHeader) == "http")
    }

    // MARK: Scope

    @Test func endpointsScopeRoutesOnlyListedURLs() throws {
        let proxy = try proxy("https://lum-l7.sky-1.org")
        let custom = URL(string: "https://custom-rpc.example.com")!
        let builtin = URL(string: "https://public-rpc.example.com")!
        let routing = L7Routing(proxy: proxy, scope: .endpoints([custom]))

        let customReq = routing.apply(to: URLRequest(url: custom))
        #expect(customReq.url?.host == "lum-l7.sky-1.org")
        #expect(customReq.value(forHTTPHeaderField: L7Proxy.targetHostHeader) != nil)

        let builtinReq = routing.apply(to: URLRequest(url: builtin))
        #expect(builtinReq.url?.host == "public-rpc.example.com")
        #expect(builtinReq.value(forHTTPHeaderField: L7Proxy.targetHostHeader) == nil)
    }

    @Test func allRequestsIsTheDefaultScope() throws {
        let routing = L7Routing(proxy: try proxy("https://proxy.example.net"))
        #expect(routing.scope == .allRequests)
        let routed = routing.apply(to: URLRequest(url: URL(string: "https://anything.example.com/p")!))
        #expect(routed.url?.host == "proxy.example.net")
    }

    // MARK: Token rule

    @Test func tokenIsSentForTheDefaultHost() throws {
        let proxy = try proxy("https://lum-l7.sky-1.org", token: "tok-123")
        let routed = proxy.route(URLRequest(url: URL(string: "https://rpc.example.com/x")!))
        #expect(routed.value(forHTTPHeaderField: L7Proxy.tokenHeader) == "tok-123")
        #expect(L7Proxy.tokenHeader == "X-L7-Proxy-Token")
    }

    @Test func tokenIsDroppedForANonDefaultHost() throws {
        let proxy = try proxy("https://proxy.example.net", token: "tok-123")
        #expect(proxy.token == nil)
        let routed = proxy.route(URLRequest(url: URL(string: "https://rpc.example.com/x")!))
        #expect(routed.value(forHTTPHeaderField: L7Proxy.tokenHeader) == nil)
    }

    @Test func tokenHeaderOmittedWhenNilOrEmpty() throws {
        let none = try proxy("https://lum-l7.sky-1.org")
        let empty = try proxy("https://lum-l7.sky-1.org", token: "")
        let req = URLRequest(url: URL(string: "https://rpc.example.com/x")!)
        #expect(none.route(req).value(forHTTPHeaderField: L7Proxy.tokenHeader) == nil)
        #expect(empty.route(req).value(forHTTPHeaderField: L7Proxy.tokenHeader) == nil)
    }

    // MARK: Redirects

    @Test func redirectDelegateKeepsTokenAndTargetOnRelativeRedirect() async throws {
        let proxy = try proxy("https://lum-l7.sky-1.org", token: "tok-123")
        let routing = L7Routing(proxy: proxy, scope: .allRequests)
        let routed = routing.apply(to: URLRequest(url: URL(string: "https://old.example.com/api")!))
        let delegate = try #require(routing.redirectDelegate(for: routed) as? L7RedirectDelegate)
        let task = URLSession(configuration: .ephemeral).dataTask(with: routed)

        let next = await redirect(delegate, task: task, to: "https://lum-l7.sky-1.org/v2/api")
        #expect(next?.value(forHTTPHeaderField: L7Proxy.tokenHeader) == "tok-123")
        #expect(next?.value(forHTTPHeaderField: L7Proxy.targetHostHeader) == "old.example.com")
        #expect(next?.value(forHTTPHeaderField: L7Proxy.targetSchemeHeader) == "https")
    }

    @Test func redirectDelegateRoutesAbsoluteRedirectThroughProxy() async throws {
        let proxy = try proxy("https://proxy.example.net")
        let routing = L7Routing(proxy: proxy, scope: .allRequests)
        let routed = routing.apply(to: URLRequest(url: URL(string: "https://old.example.com/api?a=1")!))
        let delegate = try #require(routing.redirectDelegate(for: routed) as? L7RedirectDelegate)
        let task = URLSession(configuration: .ephemeral).dataTask(with: routed)

        let next = await redirect(delegate, task: task, to: "https://new.example.com/api?a=1", status: 301)
        #expect(next?.url?.absoluteString == "https://proxy.example.net/api?a=1")
        #expect(next?.value(forHTTPHeaderField: L7Proxy.targetHostHeader) == "new.example.com")
    }

    @Test func redirectDelegateKeepsTargetOnRelativeRedirect() async throws {
        let proxy = try proxy("https://proxy.example.net")
        let routing = L7Routing(proxy: proxy, scope: .allRequests)
        let routed = routing.apply(to: URLRequest(url: URL(string: "https://old.example.com/api")!))
        let delegate = try #require(routing.redirectDelegate(for: routed) as? L7RedirectDelegate)
        let task = URLSession(configuration: .ephemeral).dataTask(with: routed)

        let next = await redirect(delegate, task: task, to: "https://proxy.example.net/v2/api")
        #expect(next?.url?.absoluteString == "https://proxy.example.net/v2/api")
        #expect(next?.value(forHTTPHeaderField: L7Proxy.targetHostHeader) == "old.example.com")
    }

    @Test func redirectDelegateIsNilForDirectRequest() throws {
        let routing = L7Routing(proxy: try proxy("https://proxy.example.net"), scope: .endpoints([]))
        let direct = routing.apply(to: URLRequest(url: URL(string: "https://rpc.example.com")!))
        #expect(routing.redirectDelegate(for: direct) == nil)
    }

    @Test func sessionWideDelegateLeavesDirectRedirectsAlone() async throws {
        let delegate = L7RedirectDelegate(proxy: try proxy("https://proxy.example.net"))
        let task = URLSession(configuration: .ephemeral).dataTask(with: URLRequest(url: URL(string: "https://direct.example.com/a")!))

        let next = await redirect(delegate, task: task, to: "https://other.example.com/b")
        #expect(next?.url?.absoluteString == "https://other.example.com/b")
        #expect(next?.value(forHTTPHeaderField: L7Proxy.targetHostHeader) == nil)
    }

    @Test func makeSessionInstallsTheRedirectDelegate() throws {
        let session = L7Routing(proxy: try proxy("https://proxy.example.net")).makeSession(configuration: .ephemeral)
        #expect(session.delegate is L7RedirectDelegate)
    }

    // MARK: Failover helper

    @Test func failoverRule() {
        #expect(L7Routing.shouldFailOverHTTP(statusCode: 403, wasRouted: true))
        #expect(!L7Routing.shouldFailOverHTTP(statusCode: 403, wasRouted: false))
        #expect(L7Routing.shouldFailOverHTTP(statusCode: 503, wasRouted: false))
        #expect(L7Routing.shouldFailOverHTTP(statusCode: 429, wasRouted: false))
    }
}
