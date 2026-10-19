import Foundation
import Testing
import L7Proxy
@testable import RegionalEndpoints

private struct HeaderlessResponse: HostResponse { let statusCode: Int }

private struct MarkedResponse: HostResponse {
    let statusCode: Int
    let headers: [String: String]
    func value(forHTTPHeaderField field: String) -> String? { headers[field] }
}

private func proxyAnswer(_ status: Int, marked: Bool) -> MarkedResponse {
    MarkedResponse(statusCode: status, headers: marked ? ["X-L7-Proxy": "1"] : [:])
}

struct FailoverPolicyTests {
    // MARK: Defaults

    @Test func defaultsAreAliveForEveryResponseAndUnreachableForErrors() {
        let policy = FailoverPolicy()
        for code in [200, 301, 403, 404, 429, 500, 503] {
            #expect(policy.response(HeaderlessResponse(statusCode: code)) == .alive, "\(code)")
        }
        #expect(policy.error(URLError(.timedOut)) == .dead)
        #expect(policy.error(URLError(.notConnectedToInternet)) == .inconclusive)
        #expect(policy.attemptTimeout == 3)
        #expect(policy.lastAttemptTimeout == 10)
        #expect(policy.quarantine == 300)
    }

    // MARK: unreachable

    @Test(arguments: [URLError.Code.timedOut, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed,
                      .networkConnectionLost, .secureConnectionFailed, .badServerResponse,
                      // #33: certificate trust ("unable to get local issuer certificate" is -1202) and the rest.
                      .serverCertificateHasBadDate, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
                      .serverCertificateNotYetValid, .clientCertificateRejected, .clientCertificateRequired,
                      .cannotParseResponse, .zeroByteResource, .httpTooManyRedirects, .redirectToNonExistentLocation,
                      .resourceUnavailable, .cannotLoadFromNetwork, .userAuthenticationRequired, .badURL,
                      .appTransportSecurityRequiresSecureConnection, .unknown])
    func unreachableErrorsAreDead(_ code: URLError.Code) {
        #expect(FailoverPolicy.unreachable(URLError(code)) == .dead)
    }

    @Test(arguments: [URLError.Code.notConnectedToInternet, .cancelled, .dataNotAllowed, .internationalRoamingOff,
                      .callIsActive])
    func phoneSideErrorsAreInconclusive(_ code: URLError.Code) {
        #expect(FailoverPolicy.unreachable(URLError(code)) == .inconclusive)
    }

    @Test func cancellationAndForeignErrorsAreInconclusive() {
        #expect(FailoverPolicy.unreachable(CancellationError()) == .inconclusive)
        #expect(FailoverPolicy.unreachable(OtherError()) == .inconclusive)
    }

    // MARK: HostResponse

    @Test func defaultHeaderLookupIsNil() {
        #expect(HeaderlessResponse(statusCode: 200).value(forHTTPHeaderField: "X-L7-Proxy") == nil)
    }

    @Test func httpURLResponseUsesItsRealHeaderLookup() throws {
        let http = try #require(HTTPURLResponse(url: URL(string: "https://x.example")!, statusCode: 502,
                                                httpVersion: nil, headerFields: ["X-L7-Proxy": "1"]))
        let response: any HostResponse = http
        #expect(response.value(forHTTPHeaderField: "X-L7-Proxy") == "1")
        #expect(response.value(forHTTPHeaderField: "x-l7-proxy") == "1") // case-insensitive, i.e. not the default
        #expect(response.value(forHTTPHeaderField: "Absent") == nil)
        #expect(FailoverPolicy.l7Proxy.response(http) == .dead)
    }

    // MARK: l7Proxy preset

    @Test(arguments: [429, 502, 504])
    func markedProxyFailuresAreDead(_ code: Int) {
        #expect(FailoverPolicy.l7Proxy.response(proxyAnswer(code, marked: true)) == .dead)
    }

    @Test(arguments: [401, 403, 407])
    func markedAuthAnswersAreInconclusive(_ code: Int) {
        #expect(FailoverPolicy.l7Proxy.response(proxyAnswer(code, marked: true)) == .inconclusive)
    }

    @Test(arguments: [200, 204, 404, 500, 503])
    func otherMarkedStatusesAreAlive(_ code: Int) {
        #expect(FailoverPolicy.l7Proxy.response(proxyAnswer(code, marked: true)) == .alive)
    }

    @Test(arguments: [200, 401, 403, 407, 429, 502, 504])
    func unmarkedAnswersAreTheUpstreamsOwnAndAlive(_ code: Int) {
        #expect(FailoverPolicy.l7Proxy.response(proxyAnswer(code, marked: false)) == .alive)
        #expect(FailoverPolicy.l7Proxy.response(HeaderlessResponse(statusCode: code)) == .alive)
    }

    @Test func markerMustBeExactlyOne() {
        let other = MarkedResponse(statusCode: 502, headers: ["X-L7-Proxy": "0"])
        #expect(FailoverPolicy.l7Proxy.response(other) == .alive)
    }

    @Test func l7ProxyTransportErrorsUseUnreachable() {
        #expect(FailoverPolicy.l7Proxy.error(URLError(.cannotConnectToHost)) == .dead)
        #expect(FailoverPolicy.l7Proxy.error(URLError(.notConnectedToInternet)) == .inconclusive)
        #expect(FailoverPolicy.l7Proxy.error(URLError(.cancelled)) == .inconclusive)
    }

    // MARK: L7Proxy conformances

    @Test func proxyDescriptionRedactsTheToken() throws {
        let proxy = try #require(L7Proxy(token: "s3cret-token"))
        #expect(!proxy.description.contains("s3cret-token"))
        #expect(!proxy.debugDescription.contains("s3cret-token"))
        #expect(!"\(proxy)".contains("s3cret-token"))
        #expect(proxy.description.contains("lum-l7.sky-1.org"))
        #expect(proxy.description.contains("<redacted>"))
        let tokenless = try #require(L7Proxy(baseURL: URL(string: "https://other.example")!, token: "x"))
        #expect(tokenless.description.contains("none"))
    }

    @Test func proxyIsHashable() throws {
        let a = try #require(L7Proxy(token: "t"))
        let b = try #require(L7Proxy(token: "t"))
        #expect(Set([a, b]).count == 1)
    }
}
