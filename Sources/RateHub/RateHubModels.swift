import Foundation

/// The per-item `status` of `/v1/rates` and `/v1/rates/daily`. An unknown value decodes to ``unknown(_:)``,
/// never to a decode failure: the contract only ever adds values.
public enum RateHubStatus: Sendable, Equatable, Hashable, Decodable {
    case ok, stale, pending, unsupported
    /// Daily endpoint only: FINAL "no rate for that day" (before the asset's first day, after today UTC, no market).
    case outOfRange
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "ok": self = .ok
        case "stale": self = .stale
        case "pending": self = .pending
        case "unsupported": self = .unsupported
        case "out_of_range": self = .outOfRange
        default: self = .unknown(rawValue)
        }
    }

    public init(from decoder: Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }
}

/// Which side of fiat vs crypto an app asked for; used to cross-check an item's `type`.
public enum RateHubAssetClass: Sendable, Equatable {
    case fiat
    /// Crypto and tokens (stablecoins included).
    case crypto
}

// MARK: - Decoding helpers

struct RateHubAnyKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

/// Decodes one array element at a time: an element that fails is skipped instead of discarding the rest.
struct RateHubLossy<Element: Decodable>: Decodable {
    let value: Element?
    init(from decoder: Decoder) throws { value = try? Element(from: decoder) }
}

extension KeyedDecodingContainer {
    /// A `{code: "decimal string"}` object; a value that is not a string is dropped, not an error.
    func rateHubStringMap(forKey key: Key) -> [String: String] {
        guard let nested = try? nestedContainer(keyedBy: RateHubAnyKey.self, forKey: key) else { return [:] }
        var out: [String: String] = [:]
        for k in nested.allKeys {
            if let s = try? nested.decode(String.self, forKey: k) { out[k.stringValue] = s }
        }
        return out
    }

    func rateHubOptional<T: Decodable>(_ type: T.Type, forKey key: Key) -> T? {
        (try? decodeIfPresent(type, forKey: key)) ?? nil
    }

    func rateHubDecimal(forKey key: Key) -> Decimal? {
        rateHubOptional(String.self, forKey: key).flatMap(RateHubDecimal.parse)
    }
}

// MARK: - /v1/rates

/// Percent change windows (`include: ["change"]`), in `quote`. Each is `nil` when absent or unreadable.
public struct RateHubChange: Sendable, Equatable, Decodable {
    public let quote: String?
    public let h1: Decimal?
    public let h24: Decimal?
    public let d7: Decimal?
    public let d30: Decimal?

    public init(quote: String? = nil, h1: Decimal? = nil, h24: Decimal? = nil, d7: Decimal? = nil, d30: Decimal? = nil) {
        self.quote = quote; self.h1 = h1; self.h24 = h24; self.d7 = d7; self.d30 = d30
    }

    private enum CodingKeys: String, CodingKey { case quote, h1, h24, d7, d30 }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        quote = c.rateHubOptional(String.self, forKey: .quote)
        h1 = c.rateHubDecimal(forKey: .h1)
        h24 = c.rateHubDecimal(forKey: .h24)
        d7 = c.rateHubDecimal(forKey: .d7)
        d30 = c.rateHubDecimal(forKey: .d30)
    }
}

/// The market card (`include: ["market"]`). Every field is optional and an unreadable one is simply absent.
public struct RateHubMarket: Sendable, Equatable, Decodable {
    public let quote: String?
    public let marketCap: Decimal?
    public let volume24h: Decimal?
    public let rank: Int?
    public let circulatingSupply: Decimal?
    public let totalSupply: Decimal?
    public let maxSupply: Decimal?
    public let ath: Decimal?
    public let athAt: Date?

    public init(
        quote: String? = nil, marketCap: Decimal? = nil, volume24h: Decimal? = nil, rank: Int? = nil,
        circulatingSupply: Decimal? = nil, totalSupply: Decimal? = nil, maxSupply: Decimal? = nil,
        ath: Decimal? = nil, athAt: Date? = nil
    ) {
        self.quote = quote; self.marketCap = marketCap; self.volume24h = volume24h; self.rank = rank
        self.circulatingSupply = circulatingSupply; self.totalSupply = totalSupply; self.maxSupply = maxSupply
        self.ath = ath; self.athAt = athAt
    }

    private enum CodingKeys: String, CodingKey {
        case quote, rank, ath
        case marketCap = "market_cap"
        case volume24h = "volume_24h"
        case circulatingSupply = "circulating_supply"
        case totalSupply = "total_supply"
        case maxSupply = "max_supply"
        case athAt = "ath_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        quote = c.rateHubOptional(String.self, forKey: .quote)
        marketCap = c.rateHubDecimal(forKey: .marketCap)
        volume24h = c.rateHubDecimal(forKey: .volume24h)
        rank = c.rateHubOptional(Int.self, forKey: .rank)
        circulatingSupply = c.rateHubDecimal(forKey: .circulatingSupply)
        totalSupply = c.rateHubDecimal(forKey: .totalSupply)
        maxSupply = c.rateHubDecimal(forKey: .maxSupply)
        ath = c.rateHubDecimal(forKey: .ath)
        athAt = c.rateHubOptional(String.self, forKey: .athAt).flatMap(RateHubTimestamp.parse)
    }
}

/// One item of a `/v1/rates` response. Unknown JSON fields are ignored and a malformed optional field reads as
/// absent; only a missing `uid` or `status` makes the item undecodable (and the response then skips just it).
public struct RateHubRate: Sendable, Equatable, Decodable {
    public let uid: UInt64
    public let symbol: String?
    public let status: RateHubStatus
    /// Quote code -> the server's decimal STRING. Use ``usablePrice(quote:)``; never read this as a number.
    public let prices: [String: String]
    /// When the upstream quote was observed (RFC 3339). For fiat it is the source's publication day at midnight UTC.
    public let asOf: String?
    /// When rate-hub last polled this quote upstream (RFC 3339); a server-side liveness stamp, not the device's
    /// receipt time.
    public let fetchedAt: String?
    /// The calendar day (`YYYY-MM-DD`) a fiat quote names, when the server repeats it.
    public let day: String?
    /// Seconds before asking again for this asset; `pending` only.
    public let retryAfter: Int?
    /// rate-hub's asset type (`fiat`, `crypto`, `token`, ...), as the raw string: the contract only adds values.
    public let type: String?
    /// Opaque upstream source code (`s1`, `s3`, `agg`, ...).
    public let sourceCode: String?
    /// The source codes behind an `agg` quote.
    public let sources: [String]?
    public let change: RateHubChange?
    public let market: RateHubMarket?
    /// Hourly sparkline samples, oldest first (`include: ["sparkline"]`); unreadable samples are dropped.
    public let sparkline: [Decimal]?

    private enum CodingKeys: String, CodingKey {
        case uid, symbol, status, prices, type, day, sources, change, market, sparkline
        case asOf = "as_of"
        case fetchedAt = "fetched_at"
        case retryAfter = "retry_after"
        case sourceCode = "source_code"
    }

    public init(
        uid: UInt64, symbol: String? = nil, status: RateHubStatus, prices: [String: String] = [:],
        asOf: String? = nil, fetchedAt: String? = nil, day: String? = nil, retryAfter: Int? = nil,
        type: String? = nil, sourceCode: String? = nil, sources: [String]? = nil,
        change: RateHubChange? = nil, market: RateHubMarket? = nil, sparkline: [Decimal]? = nil
    ) {
        self.uid = uid; self.symbol = symbol; self.status = status; self.prices = prices
        self.asOf = asOf; self.fetchedAt = fetchedAt; self.day = day; self.retryAfter = retryAfter
        self.type = type; self.sourceCode = sourceCode; self.sources = sources
        self.change = change; self.market = market; self.sparkline = sparkline
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        uid = try c.decode(UInt64.self, forKey: .uid)
        status = try c.decode(RateHubStatus.self, forKey: .status)
        symbol = c.rateHubOptional(String.self, forKey: .symbol)
        asOf = c.rateHubOptional(String.self, forKey: .asOf)
        fetchedAt = c.rateHubOptional(String.self, forKey: .fetchedAt)
        day = c.rateHubOptional(String.self, forKey: .day)
        retryAfter = c.rateHubOptional(Int.self, forKey: .retryAfter)
        type = c.rateHubOptional(String.self, forKey: .type)
        sourceCode = c.rateHubOptional(String.self, forKey: .sourceCode)
        sources = c.rateHubOptional([String].self, forKey: .sources)
        change = c.rateHubOptional(RateHubChange.self, forKey: .change)
        market = c.rateHubOptional(RateHubMarket.self, forKey: .market)
        sparkline = c.rateHubOptional([String].self, forKey: .sparkline).map { $0.compactMap(RateHubDecimal.parse) }
        prices = c.rateHubStringMap(forKey: .prices)
    }

    /// The price in `quote` for an `ok` or `stale` item whose string is a well-formed, finite, strictly positive
    /// decimal; `nil` for every other status and for a zero, negative, NaN or malformed price. `stale` is the last
    /// known quote, still a real observation dated by `asOf`, so it is returned (a stale rate beats none).
    public func usablePrice(quote: String = RateHub.usd) -> Decimal? {
        guard status == .ok || status == .stale, let raw = prices[quote] else { return nil }
        return RateHubDecimal.parsePrice(raw)
    }

    /// `asOf` as an instant; `nil` when absent or unparseable. Mapping it to a calendar day is app policy.
    public var asOfInstant: Date? { asOf.flatMap(RateHubTimestamp.parse) }

    /// `fetchedAt` as an instant; `nil` when absent or unparseable.
    public var fetchedAtInstant: Date? { fetchedAt.flatMap(RateHubTimestamp.parse) }

    /// True when `type` names the OTHER side of fiat vs crypto than `assetClass`: such a price belongs to a
    /// different asset than the one asked for and must not be applied. A missing or unknown `type` cannot
    /// contradict anything.
    public func contradicts(_ assetClass: RateHubAssetClass) -> Bool {
        RateHubTypeCheck.contradicts(type: type, assetClass)
    }
}

enum RateHubTypeCheck {
    static func contradicts(type: String?, _ assetClass: RateHubAssetClass) -> Bool {
        switch type {
        case "fiat": assetClass != .fiat
        case "crypto", "token": assetClass == .fiat
        default: false
        }
    }
}

/// A `/v1/rates` response. Items decode one by one, so one malformed item never drops the rest.
public struct RateHubRatesResponse: Sendable, Equatable, Decodable {
    public let rates: [RateHubRate]
    public let serverTime: String?
    /// Server release identity, for logs only.
    public let build: String?

    private enum CodingKeys: String, CodingKey {
        case rates, build
        case serverTime = "server_time"
    }

    public init(rates: [RateHubRate], serverTime: String? = nil, build: String? = nil) {
        self.rates = rates; self.serverTime = serverTime; self.build = build
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rates = try c.decode([RateHubLossy<RateHubRate>].self, forKey: .rates).compactMap(\.value)
        serverTime = c.rateHubOptional(String.self, forKey: .serverTime)
        build = c.rateHubOptional(String.self, forKey: .build)
    }

    public static func decode(_ data: Data) throws -> RateHubRatesResponse {
        do { return try JSONDecoder().decode(RateHubRatesResponse.self, from: data) } catch { throw RateHubFailure.undecodable }
    }
}

/// Body of `POST /v1/rates`.
public struct RateHubRatesRequest: Sendable, Equatable, Encodable {
    /// Catalog uids, at most ``RateHub/maxAssetsPerRequest``.
    public var assets: [UInt64]
    /// Lowercase fiat codes and/or `btc`, at most ``RateHub/maxVsPerRequest``.
    public var vs: [String]
    /// Optional blocks (`change`, `sparkline`, `market`), at most 3.
    public var include: [String]?
    /// Optional opaque source code to price from one source.
    public var source: String?

    public init(assets: [UInt64], vs: [String] = [RateHub.usd], include: [String]? = nil, source: String? = nil) {
        self.assets = assets; self.vs = vs; self.include = include; self.source = source
    }
}

// MARK: - /v1/rates/daily

/// Body of `POST /v1/rates/daily`: one item per `(uid, day)`.
public struct RateHubDailyRequest: Sendable, Equatable, Encodable {
    public var assets: [UInt64]
    public var vs: [String]
    /// UTC calendar days, `YYYY-MM-DD` (``RateHub/dayString(utcDay:)``).
    public var days: [String]

    public init(assets: [UInt64], vs: [String] = [RateHub.usd], days: [String]) {
        self.assets = assets; self.vs = vs; self.days = days
    }
}

/// What the daily endpoint says about one `(uid, day)`.
public enum RateHubDailyOutcome: Sendable, Equatable {
    /// An exact, immutable price for the day.
    case rate(Decimal)
    /// FINAL: no rate exists for that day (`out_of_range` / `unsupported`).
    case noRate
    /// `pending` (or still pending after this run's retries): ask again after `seconds`, when the server said.
    case retryLater(seconds: Int?)
}

public struct RateHubDailyKey: Sendable, Hashable {
    public let uid: UInt64
    public let day: String

    public init(uid: UInt64, day: String) {
        self.uid = uid; self.day = day
    }
}

/// One item of a `/v1/rates/daily` response.
public struct RateHubDailyItem: Sendable, Equatable, Decodable {
    public let uid: UInt64
    public let day: String
    public let status: RateHubStatus
    public let prices: [String: String]
    public let asOf: String?
    public let retryAfter: Int?
    public let type: String?
    /// `s3` for fiat, `s8` for crypto daily candles.
    public let sourceCode: String?

    private enum CodingKeys: String, CodingKey {
        case uid, day, status, prices, type
        case asOf = "as_of"
        case retryAfter = "retry_after"
        case sourceCode = "source_code"
    }

    public init(
        uid: UInt64, day: String, status: RateHubStatus, prices: [String: String] = [:], asOf: String? = nil,
        retryAfter: Int? = nil, type: String? = nil, sourceCode: String? = nil
    ) {
        self.uid = uid; self.day = day; self.status = status; self.prices = prices; self.asOf = asOf
        self.retryAfter = retryAfter; self.type = type; self.sourceCode = sourceCode
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        uid = try c.decode(UInt64.self, forKey: .uid)
        day = try c.decode(String.self, forKey: .day)
        status = try c.decode(RateHubStatus.self, forKey: .status)
        asOf = c.rateHubOptional(String.self, forKey: .asOf)
        retryAfter = c.rateHubOptional(Int.self, forKey: .retryAfter)
        type = c.rateHubOptional(String.self, forKey: .type)
        sourceCode = c.rateHubOptional(String.self, forKey: .sourceCode)
        prices = c.rateHubStringMap(forKey: .prices)
    }

    public var key: RateHubDailyKey { RateHubDailyKey(uid: uid, day: day) }

    /// The outcome this item stands for, or `nil` for an item that says nothing usable: an unknown status, a
    /// `stale` one (the daily endpoint never sends it), a malformed, zero, negative or NaN price, or an item whose
    /// `type` contradicts `assetClass` (a `fiat` item for a crypto request, or the reverse).
    public func outcome(quote: String = RateHub.usd, assetClass: RateHubAssetClass? = nil) -> RateHubDailyOutcome? {
        if let assetClass, RateHubTypeCheck.contradicts(type: type, assetClass) { return nil }
        switch status {
        case .ok:
            guard let raw = prices[quote], let value = RateHubDecimal.parsePrice(raw) else { return nil }
            return .rate(value)
        case .outOfRange, .unsupported:
            return .noRate
        case .pending:
            return .retryLater(seconds: retryAfter)
        case .stale, .unknown:
            return nil
        }
    }
}

public struct RateHubDailyResponse: Sendable, Equatable, Decodable {
    public let rates: [RateHubDailyItem]

    private enum CodingKeys: String, CodingKey { case rates }

    public init(rates: [RateHubDailyItem]) { self.rates = rates }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rates = try c.decode([RateHubLossy<RateHubDailyItem>].self, forKey: .rates).compactMap(\.value)
    }

    public static func decode(_ data: Data) throws -> RateHubDailyResponse {
        do { return try JSONDecoder().decode(RateHubDailyResponse.self, from: data) } catch { throw RateHubFailure.undecodable }
    }
}
