import Foundation
import Testing
import RegionalEndpoints
@testable import RateHub

struct ClientRequestTests {
    @Test func apiKeyHeaderAndShape() async throws {
        let rig = makeRig(["a.example": [.json(okRates)]], key: "  secret-value \n")
        let result = await rig.client.quotes(uids: [200000001], vs: ["usd"], include: ["change"])
        #expect(result.failure == nil)
        let request = try #require(rig.transport.requests.first)
        #expect(request.url.absoluteString == "https://a.example/v1/rates")
        #expect(request.method == "POST")
        #expect(request.headers["X-API-Key"] == "secret-value")
        #expect(request.headers["Content-Type"] == "application/json")
        #expect(request.timeout == 6)
        let body = try rig.transport.body(0)
        #expect(body["assets"] as? [Int] == [200000001])
        #expect(body["vs"] as? [String] == ["usd"])
        #expect(body["include"] as? [String] == ["change"])
    }

    @Test func blankKeySendsNoHeader() async {
        let rig = makeRig(["a.example": [.json(okRates)]], key: "   ")
        _ = await rig.client.quotes(uids: [1])
        #expect(rig.transport.requests.first?.headers["X-API-Key"] == nil)
    }

    @Test func keyIsReadPerRequest() async {
        let box = KeyBox("one")
        let transport = StubTransport(["a.example": [.json(okRates)]])
        let selector = HostSelector<URL>(policy: .rateHub(), candidates: { [URL(string: "https://a.example")!] })
        let client = RateHubClient(selector: selector, transport: transport, auth: .apiKey { box.value })
        _ = await client.quotes(uids: [1])
        box.value = "two"
        _ = await client.quotes(uids: [1])
        #expect(transport.requests.map { $0.headers["X-API-Key"] } == ["one", "two"])
    }

    @Test func usablePriceDecimalSurvivesTheWire() async throws {
        let json = #"{"rates":[{"uid":100000009,"type":"fiat","status":"ok","prices":{"usd":"83.64182091"}}]}"#
        let rig = makeRig(["a.example": [.json(json)]])
        let result = await rig.client.quotes(uids: [100000009], assetClass: .fiat)
        let price = try #require(result.rates[100000009]?.usablePrice())
        #expect(price == Decimal(string: "83.64182091"))
        #expect("\(price)" == "83.64182091")
    }

    @Test func zeroNegativeAndContradictingItemsAreDropped() async {
        let json = """
        {"rates":[
          {"uid":1,"status":"ok","type":"crypto","prices":{"usd":"0"}},
          {"uid":2,"status":"ok","type":"crypto","prices":{"usd":"-3"}},
          {"uid":3,"status":"ok","type":"crypto","prices":{"usd":"NaN"}},
          {"uid":4,"status":"ok","type":"fiat","prices":{"usd":"1.1"}},
          {"uid":5,"status":"ok","type":"crypto","prices":{"usd":"2.5"}},
          {"uid":6,"status":"stale","type":"crypto","prices":{"usd":"3.5"}},
          {"uid":7,"status":"mystery"}
        ]}
        """
        let rig = makeRig(["a.example": [.json(json)]])
        let result = await rig.client.quotes(uids: Array(1...7), assetClass: .crypto)
        #expect(Set(result.rates.keys) == [5, 6])
        #expect(result.pending.isEmpty && result.failure == nil)
        #expect(rig.events.values.contains(.typeMismatch(uid: 4, type: "fiat")))
        #expect(rig.events.values.contains(.unknownStatus(uid: 7, raw: "mystery")))
    }

    @Test func batchesOf100() async {
        let rig = makeRig(["a.example": [.json(#"{"rates":[]}"#)]])
        _ = await rig.client.quotes(uids: Array(1...150) + [1, 2])
        #expect(rig.transport.requests.count == 2)
        let sizes = (0..<2).compactMap { (try? rig.transport.body($0))?["assets"] as? [Int] }.map(\.count)
        #expect(sizes == [100, 50])
    }

    @Test func pendingIsReaskedAfterItsRetryAfter() async throws {
        let first = #"{"rates":[{"uid":1,"status":"ok","prices":{"usd":"2"}},{"uid":2,"status":"pending","retry_after":3}]}"#
        let second = #"{"rates":[{"uid":2,"status":"ok","prices":{"usd":"4"}}]}"#
        let rig = makeRig(["a.example": [.json(first), .json(second)]])
        let result = await rig.client.quotes(uids: [1, 2])
        #expect(Set(result.rates.keys) == [1, 2] && result.pending.isEmpty)
        #expect(rig.sleeps.values == [.seconds(3)])
        #expect(try rig.transport.body(1)["assets"] as? [Int] == [2])
    }

    @Test func pendingForeverIsReportedAfterTheBudget() async {
        let pending = #"{"rates":[{"uid":2,"status":"pending","retry_after":1}]}"#
        let rig = makeRig(["a.example": [.json(pending)]])
        let result = await rig.client.quotes(uids: [2])
        #expect(result.rates.isEmpty && result.pending == [2])
        #expect(rig.transport.requests.count == 3)
        #expect(rig.events.values.contains(.notRetrying(remaining: 1)))
    }

    @Test func undecodableBodyGivesUp() async {
        let rig = makeRig(["a.example": [.json("<html>")]])
        let result = await rig.client.quotes(uids: [1])
        #expect(result.failure == .undecodable && result.rates.isEmpty)
        #expect(rig.transport.requests.count == 1)
    }
}

struct FailoverTests {
    @Test(arguments: [403, 404, 429, 500, 502, 503, 599])
    func failoverStatusMovesToNextHost(status: Int) async {
        let rig = makeRig(["a.example": [.status(status)], "b.example": [.json(okRates)]])
        let result = await rig.client.quotes(uids: [200000001])
        #expect(rig.transport.hosts == ["a.example", "b.example"])
        #expect(result.rates.count == 1 && result.failure == nil)
        #expect(await rig.selector.isQuarantined(URL(string: "https://a.example")!))
        #expect(await rig.selector.active == URL(string: "https://b.example")!)
    }

    @Test(arguments: [200, 400, 401, 402, 413])
    func otherStatusesStayOnTheHost(status: Int) async {
        let rig = makeRig(["a.example": [.status(status)], "b.example": [.json(okRates)]])
        _ = await rig.client.quotes(uids: [1])
        #expect(rig.transport.hosts.first == "a.example")
        #expect(!rig.transport.hosts.contains("b.example"))
    }

    @Test func rejectedKeyIsSurfacedWithoutFailover() async {
        let body = #"{"error":{"code":"unauthorized","message":"unknown key"}}"#
        let rig = makeRig(["a.example": [.json(body, status: 401)], "b.example": [.json(okRates)]])
        let result = await rig.client.quotes(uids: [1])
        #expect(rig.transport.hosts == ["a.example"])
        #expect(result.failure?.isAuthRejected == true)
        #expect(result.failure == .http(status: 401, retryAfter: nil, error: RateHubErrorBody(code: "unauthorized", message: "unknown key")))
    }

    @Test func transportErrorFailsOver() async {
        let rig = makeRig(["a.example": [.failure(.timedOut)], "b.example": [.json(okRates)]])
        let result = await rig.client.quotes(uids: [200000001])
        #expect(rig.transport.hosts == ["a.example", "b.example"])
        #expect(result.rates.count == 1)
    }

    @Test func quarantinedHostIsSkippedOnTheNextCall() async {
        let rig = makeRig(["a.example": [.status(503)], "b.example": [.json(okRates)]])
        _ = await rig.client.quotes(uids: [1])
        _ = await rig.client.quotes(uids: [1])
        #expect(rig.transport.hosts == ["a.example", "b.example", "b.example"])
    }

    @Test func parityPolicyMatchesFinsumoExactly() async {
        let policy = FailoverPolicy.rateHub()
        #expect(policy.attemptTimeout == 6 && policy.lastAttemptTimeout == 6 && policy.quarantine == 300)
        for status in 0...699 {
            let expected: PathVerdict = [403, 404, 429].contains(status) || (500...599).contains(status) ? .dead : .alive
            #expect(policy.response(RateHubHTTPResponse(statusCode: status)) == expected, "status \(status)")
        }
        // Strict errors: offline quarantines too (today's behaviour), only cancellation is neutral.
        #expect(policy.error(URLError(.notConnectedToInternet)) == .dead)
        #expect(policy.error(URLError(.timedOut)) == .dead)
        #expect(policy.error(URLError(.cancelled)) == .inconclusive)
        let lenient = FailoverPolicy.rateHub(strictErrors: false)
        #expect(lenient.error(URLError(.notConnectedToInternet)) == .inconclusive)
        #expect(lenient.error(URLError(.timedOut)) == .dead)
    }

    @Test func offlineQuarantinesEveryHostUnderStrictErrors() async {
        let queues: [String: [StubTransport.Reply]] = ["a.example": [.failure(.notConnectedToInternet)], "b.example": [.failure(.notConnectedToInternet)]]
        let strict = makeRig(queues, retry: RateHubRetryPolicy(maxAttempts: 1))
        let result = await strict.client.quotes(uids: [1])
        #expect(strict.transport.hosts == ["a.example", "b.example"])
        #expect(await strict.selector.isQuarantined(URL(string: "https://a.example")!))
        #expect(await strict.selector.isQuarantined(URL(string: "https://b.example")!))
        if case .transport = result.failure {} else { Issue.record("expected a transport failure, got \(String(describing: result.failure))") }

        let lenient = makeRig(queues, policy: .rateHub(strictErrors: false), retry: RateHubRetryPolicy(maxAttempts: 1))
        _ = await lenient.client.quotes(uids: [1])
        #expect(lenient.transport.hosts == ["a.example"])
        #expect(!(await lenient.selector.isQuarantined(URL(string: "https://a.example")!)))
    }

    @Test func allHostsDownSurfacesTheLastResponse() async {
        let rig = makeRig(
            ["a.example": [.status(500)], "b.example": [.status(502)]], retry: RateHubRetryPolicy(maxAttempts: 1)
        )
        let reply = try? await rig.client.post(path: RateHub.ratesPath) { _ in Data("{}".utf8) }
        #expect(reply?.response.statusCode == 502)
        #expect(reply?.host == URL(string: "https://b.example"))
    }

    @Test func hostFailoverPassesThePerHostBody() async throws {
        let rig = makeRig(["a.example": [.status(503)], "b.example": [.json(okRates)]])
        _ = try await rig.client.post(path: RateHub.ratesPath) { host in Data("{\"host\":\"\(host.host ?? "")\"}".utf8) }
        #expect(try rig.transport.body(0)["host"] as? String == "a.example")
        #expect(try rig.transport.body(1)["host"] as? String == "b.example")
    }

    @Test func getProbe() async throws {
        let rig = makeRig(["a.example": [.json("ok")]])
        let reply = try await rig.client.get(path: "healthz")
        #expect(reply.response.statusCode == 200)
        let request = try #require(rig.transport.requests.first)
        #expect(request.method == "GET" && request.body == nil && request.url.path == "/healthz")
        #expect(request.headers["Content-Type"] == nil)
    }
}

struct RetryAfterTests {
    @Test func smallRetryAfterIsSleptThenRetried() async {
        let rig = makeRig(hosts: ["a.example"], ["a.example": [.status(429, retryAfter: 2), .json(okRates)]])
        let result = await rig.client.quotes(uids: [200000001])
        #expect(result.rates.count == 1 && result.failure == nil)
        #expect(rig.sleeps.values == [.seconds(2)])
    }

    @Test func longRetryAfterIsSurfacedNotSlept() async {
        let rig = makeRig(["a.example": [.status(429, retryAfter: 120)], "b.example": [.status(503, retryAfter: 90)]])
        let result = await rig.client.quotes(uids: [1])
        #expect(rig.sleeps.values.isEmpty)
        // The last host's answer (503, 90 s) is the one reported; the app decides how long to pause.
        #expect(result.failure == .http(status: 503, retryAfter: 90, error: nil))
        #expect(result.failure?.retryAfter == 90)
        #expect(result.rates.isEmpty)
    }

    @Test func retryAfterIsSurfacedOnTheDailyEndpointToo() async {
        let rig = makeRig(hosts: ["a.example"], ["a.example": [.status(429, retryAfter: 300)]])
        let result = await rig.client.dailyRates(uids: [1], days: ["2025-01-15"])
        #expect(result.failure?.retryAfter == 300 && result.outcomes.isEmpty)
        #expect(rig.sleeps.values.isEmpty)
    }

    @Test func serverErrorBodyIsParsed() async {
        let body = #"{"error":{"code":"budget_exhausted","message":"slow down","id":2001,"origin":"server"}}"#
        let rig = makeRig(hosts: ["a.example"], ["a.example": [.json(body, status: 503, headers: ["Retry-After": "40"])]])
        let result = await rig.client.quotes(uids: [1])
        #expect(result.failure == .http(
            status: 503, retryAfter: 40, error: RateHubErrorBody(code: "budget_exhausted", message: "slow down", id: 2001, origin: "server")
        ))
    }
}

struct DailyClientTests {
    private func item(_ uid: Int, _ day: String, _ status: String, _ price: String? = nil, type: String = "crypto", extra: String = "") -> String {
        let prices = price.map { #","prices":{"usd":"\#($0)"}"# } ?? ""
        return #"{"uid":\#(uid),"day":"\#(day)","status":"\#(status)","type":"\#(type)"\#(prices)\#(extra)}"#
    }

    @Test func cryptoOutcomesAndFinality() async throws {
        let body = "{\"rates\":[" + [
            item(200000001, "2025-01-15", "ok", "83.64182091"),
            item(200000001, "2005-01-15", "out_of_range"),
        ].joined(separator: ",") + "]}"
        let rig = makeRig(hosts: ["a.example"], ["a.example": [.json(body)]])
        let finality = RateHubDailyFinality()
        let result = await rig.client.dailyRates(
            uids: [200000001], days: ["2025-01-15", "2005-01-15"], assetClass: .crypto, finality: finality
        )
        #expect(result.outcomes[RateHubDailyKey(uid: 200000001, day: "2025-01-15")] == .rate(Decimal(string: "83.64182091")!))
        #expect(result.outcomes[RateHubDailyKey(uid: 200000001, day: "2005-01-15")] == .noRate)
        #expect(finality.contains(RateHubDailyKey(uid: 200000001, day: "2005-01-15")))
        let sent = try rig.transport.body(0)
        #expect(sent["assets"] as? [Int] == [200000001] && sent["days"] as? [String] == ["2025-01-15", "2005-01-15"])
        #expect(rig.transport.requests.first?.url.path == "/v1/rates/daily")

        // The final pair is answered locally; only the live one goes out again.
        let again = await rig.client.dailyRates(
            uids: [200000001], days: ["2025-01-15", "2005-01-15"], assetClass: .crypto, finality: finality
        )
        #expect(again.outcomes[RateHubDailyKey(uid: 200000001, day: "2005-01-15")] == .noRate)
        #expect(try rig.transport.body(1)["days"] as? [String] == ["2025-01-15"])
    }

    @Test func fiatAndCryptoClassesDropTheOtherSide() async {
        let body = "{\"rates\":[" + [
            item(100000002, "2025-01-15", "ok", "1.07", type: "fiat"),
            item(200000001, "2025-01-15", "ok", "5", type: "crypto"),
        ].joined(separator: ",") + "]}"
        let rig = makeRig(hosts: ["a.example"], ["a.example": [.json(body)]])
        let fiat = await rig.client.dailyRates(uids: [100000002, 200000001], days: ["2025-01-15"], assetClass: .fiat)
        #expect(Set(fiat.outcomes.keys) == [RateHubDailyKey(uid: 100000002, day: "2025-01-15")])
    }

    @Test func pendingPairsAreReaskedThenReportedAsRetryLater() async throws {
        let first = "{\"rates\":[" + [
            item(1, "2025-01-15", "ok", "2"),
            item(2, "2025-01-15", "pending", extra: #","retry_after":4"#),
        ].joined(separator: ",") + "]}"
        let second = "{\"rates\":[" + item(2, "2025-01-15", "ok", "3") + "]}"
        let rig = makeRig(hosts: ["a.example"], ["a.example": [.json(first), .json(second)]])
        let result = await rig.client.dailyRates(uids: [1, 2], days: ["2025-01-15"])
        #expect(result.outcomes[RateHubDailyKey(uid: 2, day: "2025-01-15")] == .rate(3))
        #expect(rig.sleeps.values == [.seconds(4)])
        #expect(try rig.transport.body(1)["assets"] as? [Int] == [2])

        let stuck = "{\"rates\":[" + item(2, "2025-01-15", "pending", extra: #","retry_after":1"#) + "]}"
        let rig2 = makeRig(hosts: ["a.example"], ["a.example": [.json(stuck)]])
        let result2 = await rig2.client.dailyRates(uids: [2], days: ["2025-01-15"])
        #expect(result2.outcomes[RateHubDailyKey(uid: 2, day: "2025-01-15")] == .retryLater(seconds: 1))
    }

    @Test func unknownStatusAndBadPriceAreAbsent() async {
        let body = "{\"rates\":[" + [
            item(1, "2025-01-15", "teleported"),
            item(2, "2025-01-15", "ok", "0"),
            item(3, "2025-01-15", "ok", "-2"),
        ].joined(separator: ",") + "]}"
        let rig = makeRig(hosts: ["a.example"], ["a.example": [.json(body)]])
        let result = await rig.client.dailyRates(uids: [1, 2, 3], days: ["2025-01-15"])
        #expect(result.outcomes.isEmpty && result.failure == nil)
        #expect(rig.transport.requests.count == 1)
    }

    @Test func failoverOnTheDailyEndpoint() async {
        let body = "{\"rates\":[" + item(1, "2025-01-15", "ok", "2") + "]}"
        let rig = makeRig(["a.example": [.status(403)], "b.example": [.json(body)]])
        let result = await rig.client.dailyRates(uids: [1], days: ["2025-01-15"])
        #expect(rig.transport.hosts == ["a.example", "b.example"])
        #expect(result.outcomes[RateHubDailyKey(uid: 1, day: "2025-01-15")] == .rate(2))
    }

    @Test func chunksLargeGrids() async {
        let rig = makeRig(hosts: ["a.example"], ["a.example": [.json(#"{"rates":[]}"#)]])
        let days = (1...30).map { String(format: "2025-01-%02d", $0) }
        _ = await rig.client.dailyRates(uids: Array(1...150), days: days)
        // 100 uids x 10 days (3 requests) then 50 uids x 20 days (2 requests): never over 1000 pairs.
        #expect(rig.transport.requests.count == 5)
    }
}

final class KeyBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String
    init(_ value: String) { stored = value }
    var value: String {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
