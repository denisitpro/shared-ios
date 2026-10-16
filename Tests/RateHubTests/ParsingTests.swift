import Foundation
import Testing
@testable import RateHub

struct DecimalTests {
    @Test func rateRoundTripsExactly() throws {
        let value = try #require(RateHubDecimal.parsePrice("83.64182091"))
        #expect(value == Decimal(string: "83.64182091", locale: Locale(identifier: "en_US_POSIX")))
        #expect("\(value)" == "83.64182091")
        let big = try #require(RateHubDecimal.parsePrice("64123.12346"))
        #expect("\(big)" == "64123.12346")
    }

    @Test(arguments: ["0", "0.0", "-1.5", "NaN", "nan", "inf", "", " 1", "1 ", "abc", "1,5", "12abc", "0x10", ".5", "1.", "--1"])
    func badPricesAreNoRate(_ raw: String) {
        #expect(RateHubDecimal.parsePrice(raw) == nil)
    }

    @Test func parseKeepsSignForChanges() {
        #expect(RateHubDecimal.parse("-3.21") == Decimal(string: "-3.21"))
        #expect(RateHubDecimal.parse("NaN") == nil)
    }

    @Test func timestampsWithAndWithoutFraction() {
        #expect(RateHubTimestamp.parse("2026-09-26T10:00:00Z") != nil)
        #expect(RateHubTimestamp.parse("2026-09-26T10:00:03.123Z") != nil)
        #expect(RateHubTimestamp.parse("yesterday") == nil)
    }
}

struct RatesParsingTests {
    @Test func everyStatusAndTolerance() throws {
        let json = """
        {"rates":[
          {"uid":200000001,"symbol":"btc","type":"crypto","status":"ok","prices":{"usd":"64123.12346","eur":"59876.54321"},
           "as_of":"2026-09-26T10:00:00.250Z","fetched_at":"2026-09-26T10:00:01Z","source_code":"s1","sources":["s1","s2"],
           "change":{"quote":"usd","h1":"0.125","h24":"1.234","d7":"-3.21","d30":"x"},
           "market":{"quote":"usd","market_cap":"1265000000000","volume_24h":"32000000000","rank":1,"circulating_supply":"19800000.5","ath":"73738","ath_at":"2024-03-14T07:10:36.635Z"},
           "sparkline":["1.5","bad","2.5"],"future_field":{"a":1}},
          {"uid":999999999,"status":"unsupported"},
          {"uid":200000057,"type":"crypto","status":"pending","retry_after":5},
          {"uid":100000002,"symbol":"eur","type":"fiat","status":"stale","prices":{"usd":"1.071234"},"as_of":"2026-09-24T00:00:00Z","day":"2026-09-24","source_code":"s3"},
          {"uid":300000001,"status":"quantum"},
          {"status":"ok"},
          {"uid":200000009,"status":"ok","prices":{"usd":1.5}}
        ],"server_time":"2026-09-26T10:00:03.000Z","build":"0.1.0-a1b2"}
        """
        let response = try RateHubRatesResponse.decode(Data(json.utf8))
        #expect(response.rates.map(\.uid) == [200000001, 999999999, 200000057, 100000002, 300000001, 200000009])
        #expect(response.build == "0.1.0-a1b2")

        let btc = response.rates[0]
        #expect(btc.usablePrice() == Decimal(string: "64123.12346"))
        #expect(btc.usablePrice(quote: "eur") == Decimal(string: "59876.54321"))
        #expect(btc.usablePrice(quote: "gbp") == nil)
        #expect(btc.asOfInstant != nil && btc.fetchedAtInstant != nil)
        #expect(btc.sourceCode == "s1" && btc.sources == ["s1", "s2"])
        #expect(btc.change?.h24 == Decimal(string: "1.234") && btc.change?.d7 == Decimal(string: "-3.21"))
        #expect(btc.change?.d30 == nil)
        #expect(btc.market?.rank == 1 && btc.market?.circulatingSupply == Decimal(string: "19800000.5"))
        #expect(btc.market?.athAt != nil)
        #expect(btc.sparkline == [Decimal(string: "1.5")!, Decimal(string: "2.5")!])

        #expect(response.rates[1].status == .unsupported && response.rates[1].usablePrice() == nil)
        #expect(response.rates[2].status == .pending && response.rates[2].retryAfter == 5)
        #expect(response.rates[3].status == .stale && response.rates[3].usablePrice() == Decimal(string: "1.071234"))
        #expect(response.rates[3].day == "2026-09-24")
        #expect(response.rates[4].status == .unknown("quantum"))
        // A JSON number is not a decimal string: dropped, so no price.
        #expect(response.rates[5].prices.isEmpty && response.rates[5].usablePrice() == nil)
    }

    @Test func zeroNegativeAndNaNPricesAreNoRate() throws {
        let json = """
        {"rates":[
          {"uid":1,"status":"ok","prices":{"usd":"0"}},
          {"uid":2,"status":"ok","prices":{"usd":"-4.2"}},
          {"uid":3,"status":"ok","prices":{"usd":"NaN"}},
          {"uid":4,"status":"stale","prices":{"usd":"0.000000"}},
          {"uid":5,"status":"ok","prices":{"usd":"0.00000001"}}
        ]}
        """
        let response = try RateHubRatesResponse.decode(Data(json.utf8))
        #expect(response.rates.map { $0.usablePrice() == nil } == [true, true, true, true, false])
    }

    @Test func pendingAndUnsupportedHaveNoPriceEvenWithOne() {
        #expect(RateHubRate(uid: 1, status: .pending, prices: ["usd": "5"]).usablePrice() == nil)
        #expect(RateHubRate(uid: 1, status: .outOfRange, prices: ["usd": "5"]).usablePrice() == nil)
    }

    @Test func typeCrossCheck() {
        let fiat = RateHubRate(uid: 1, status: .ok, type: "fiat")
        let token = RateHubRate(uid: 2, status: .ok, type: "token")
        let untyped = RateHubRate(uid: 3, status: .ok, type: nil)
        let future = RateHubRate(uid: 4, status: .ok, type: "commodity")
        #expect(fiat.contradicts(.crypto) && !fiat.contradicts(.fiat))
        #expect(token.contradicts(.fiat) && !token.contradicts(.crypto))
        #expect(!untyped.contradicts(.fiat) && !untyped.contradicts(.crypto))
        #expect(!future.contradicts(.fiat) && !future.contradicts(.crypto))
    }

    @Test func undecodableBodyThrows() {
        #expect(throws: RateHubFailure.undecodable) { try RateHubRatesResponse.decode(Data("<html>".utf8)) }
        #expect(throws: RateHubFailure.undecodable) { try RateHubRatesResponse.decode(Data("{\"nope\":1}".utf8)) }
    }

    @Test func requestEncoding() throws {
        let data = try JSONEncoder().encode(RateHubRatesRequest(assets: [1, 2], vs: ["usd", "eur"], include: ["change"]))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["assets"] as? [Int] == [1, 2])
        #expect(object["vs"] as? [String] == ["usd", "eur"])
        #expect(object["include"] as? [String] == ["change"])
        #expect(object["source"] == nil)
    }
}

struct DailyParsingTests {
    @Test func everyStatus() throws {
        let json = """
        {"rates":[
          {"uid":200000001,"day":"2025-01-15","status":"ok","type":"crypto","prices":{"usd":"83.64182091"},"as_of":"2025-01-15T00:00:00Z","source_code":"s8"},
          {"uid":200000001,"day":"2005-01-15","status":"out_of_range","type":"crypto"},
          {"uid":999,"day":"2025-01-15","status":"unsupported"},
          {"uid":200000057,"day":"2025-01-15","status":"pending","retry_after":7},
          {"uid":100000002,"day":"2025-01-15","status":"stale","type":"fiat","prices":{"usd":"1.07"}},
          {"uid":100000003,"day":"2025-01-15","status":"mystery"},
          {"uid":100000004,"day":"2025-01-15","status":"ok","type":"fiat","prices":{"usd":"0"}},
          {"uid":100000005,"day":"2025-01-15","status":"ok","type":"fiat","prices":{"usd":"-1"}},
          {"uid":100000006,"day":"2025-01-15","status":"ok","type":"fiat","prices":{"usd":"1.25"}},
          {"uid":100000007,"status":"ok"}
        ]}
        """
        let response = try RateHubDailyResponse.decode(Data(json.utf8))
        #expect(response.rates.count == 9)
        let outcomes = response.rates.map { $0.outcome() }
        #expect(outcomes[0] == .rate(Decimal(string: "83.64182091")!))
        #expect(outcomes[1] == .noRate)
        #expect(outcomes[2] == .noRate)
        #expect(outcomes[3] == .retryLater(seconds: 7))
        #expect(outcomes[4] == nil)  // stale never appears on the daily endpoint
        #expect(outcomes[5] == nil)  // unknown status: neither a rate nor final
        #expect(outcomes[6] == nil && outcomes[7] == nil)  // zero / negative price
        #expect(outcomes[8] == .rate(Decimal(string: "1.25")!))
        #expect(response.rates[0].sourceCode == "s8" && response.rates[0].key == RateHubDailyKey(uid: 200000001, day: "2025-01-15"))
    }

    @Test func assetClassDropsTheOtherSide() {
        let fiat = RateHubDailyItem(uid: 1, day: "d", status: .ok, prices: ["usd": "2"], type: "fiat")
        let crypto = RateHubDailyItem(uid: 2, day: "d", status: .ok, prices: ["usd": "2"], type: "crypto")
        #expect(fiat.outcome(assetClass: .crypto) == nil)
        #expect(crypto.outcome(assetClass: .fiat) == nil)
        #expect(fiat.outcome(assetClass: .fiat) == .rate(2))
        #expect(crypto.outcome(assetClass: .crypto) == .rate(2))
        #expect(fiat.outcome() == .rate(2))
    }

    @Test func otherQuote() {
        let item = RateHubDailyItem(uid: 1, day: "d", status: .ok, prices: ["eur": "0.9"])
        #expect(item.outcome(quote: "eur") == .rate(Decimal(string: "0.9")!))
        #expect(item.outcome() == nil)
    }

    @Test func helpers() {
        #expect(RateHub.dayString(utcDay: Date(timeIntervalSince1970: 1_736_899_200)) == "2025-01-15")
        #expect(RateHub.dayString(utcDay: Date(timeIntervalSince1970: 1_736_985_599)) == "2025-01-15")
        #expect(RateHub.batches([1, 2, 2, 3, 1], size: 2) == [[1, 2], [3]])
        let chunks = RateHub.dailyChunks(uids: Array(1...150), days: (1...30).map { "d\($0)" })
        #expect(chunks.allSatisfy { $0.uids.count * $0.days.count <= RateHub.maxDailyPairs && $0.uids.count <= 100 })
        #expect(chunks.reduce(0) { $0 + $1.uids.count * $1.days.count } == 150 * 30)
    }
}

struct TransportModelTests {
    @Test func retryAfterParsing() {
        func ra(_ value: String?) -> TimeInterval? {
            RateHubHTTPResponse(statusCode: 429, headers: value.map { ["retry-after": $0] } ?? [:]).retryAfter
        }
        #expect(ra("120") == 120)
        #expect(ra(" 5 ") == 5)
        #expect(ra("-1") == nil)
        #expect(ra("Wed, 21 Oct 2026 07:28:00 GMT") == nil)
        #expect(ra(nil) == nil)
    }

    @Test func errorBody() throws {
        let body = RateHubErrorBody.parse(Data(#"{"error":{"code":"unauthorized","message":"bad key","id":"x","origin":"server"}}"#.utf8))
        #expect(body == RateHubErrorBody(code: "unauthorized", message: "bad key", id: nil, origin: "server"))
        #expect(RateHubErrorBody.parse(Data("nope".utf8)) == nil)
    }

    @Test func backoff() {
        let policy = RateHubRetryPolicy()
        #expect(policy.delay(beforeRetry: 1, retryAfter: nil, jitter: 1) == .seconds(1))
        #expect(policy.delay(beforeRetry: 1, retryAfter: nil, jitter: 0) == .milliseconds(500))
        #expect(policy.delay(beforeRetry: 2, retryAfter: nil, jitter: 1) == .seconds(2))
        #expect(policy.delay(beforeRetry: 1, retryAfter: 4, jitter: 0) == .seconds(4))
        #expect(policy.delay(beforeRetry: 1, retryAfter: 60, jitter: 0) == nil)
        #expect(policy.delay(beforeRetry: 3, retryAfter: nil, jitter: 0) == nil)
    }
}
