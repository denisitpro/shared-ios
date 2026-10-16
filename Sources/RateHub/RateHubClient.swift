import Foundation
import RegionalEndpoints
import Synchronization

/// What the client reports through ``RateHubClient/onEvent`` (a logging hook; the package logs nothing itself).
public enum RateHubEvent: Sendable, Equatable {
    /// An HTTP answer arrived from `host`.
    case response(path: String, host: String?, status: Int, attempt: Int, retryAfter: TimeInterval?)
    /// A request failed at the transport, or its body could not be decoded.
    case failed(path: String, failure: RateHubFailure, attempt: Int)
    /// An item came back with a status this build does not know.
    case unknownStatus(uid: UInt64, raw: String)
    /// An item was dropped because its `type` contradicts the requested class.
    case typeMismatch(uid: UInt64, type: String?)
    /// The retry budget ran out (or the wait exceeded `maxDelay`) with `remaining` items unresolved.
    case notRetrying(remaining: Int)
}

/// The answer of one request that went through the host chain.
public struct RateHubReply: Sendable, Equatable {
    public let response: RateHubHTTPResponse
    /// The host that produced this answer.
    public let host: URL
}

/// Result of ``RateHubClient/quotes(uids:vs:include:source:assetClass:)``.
public struct RateHubQuoteResult: Sendable, Equatable {
    /// The usable (`ok` or `stale`, with a valid positive price) item per uid. A uid that is unsupported, of an
    /// unknown status, unusable, or from a failed batch is simply absent.
    public var rates: [UInt64: RateHubRate] = [:]
    /// Uids still `pending` after the retries this run allows; ask again later.
    public var pending: Set<UInt64> = []
    /// The last failure of any batch (a 429/503 carries its `Retry-After`), `nil` when every batch completed.
    /// Partial results in `rates` are still valid when this is set.
    public var failure: RateHubFailure?
}

/// Result of ``RateHubClient/dailyRates(uids:days:quote:assetClass:finality:)``.
public struct RateHubDailyResult: Sendable, Equatable {
    /// One outcome per `(uid, day)` that got an answer. A pair that is missing had no usable answer (failed
    /// request, unknown status).
    public var outcomes: [RateHubDailyKey: RateHubDailyOutcome] = [:]
    public var failure: RateHubFailure?
}

/// `(uid, day)` pairs rate-hub answered `out_of_range` / `unsupported`. Final by contract, so an app that keeps one
/// of these never asks them again. Memory only, owned by the app (a fiat "after today UTC" answer is final only
/// until the day arrives, so apps pass none for fiat).
public final class RateHubDailyFinality: Sendable {
    private let known = Mutex<Set<RateHubDailyKey>>([])

    public init() {}

    public func contains(_ key: RateHubDailyKey) -> Bool { known.withLock { $0.contains(key) } }
    public func insert(_ key: RateHubDailyKey) { known.withLock { _ = $0.insert(key) } }
}

/// Client for the owner's rate-hub service over an injectable transport: `POST /v1/rates` and
/// `POST /v1/rates/daily` for fiat and crypto alike.
///
/// Host choice and failover belong to the `HostSelector` the app passes in (with ``FailoverPolicy/rateHub(attemptTimeout:lastAttemptTimeout:quarantine:strictErrors:)``
/// reproducing finsumo's behaviour); the client adds the API key, honours `Retry-After`, batches, retries with
/// back-off and decodes strictly. Money is `Decimal` end to end; a zero, negative or NaN price is "no rate".
///
/// Client contract (rate-hub `api/openapi.yaml`), enforced here:
/// - unknown JSON fields are ignored; an unknown `status` decodes to `.unknown`, and one malformed item never
///   drops the rest of the response;
/// - a `stale` quote is returned (dated by its `as_of`), never discarded;
/// - prices are decimal STRINGS parsed strictly (``RateHubDecimal``);
/// - `Retry-After` on 429/503 and per-asset `retry_after` on `pending` are honoured; retries back off
///   exponentially with jitter (``RateHubRetryPolicy``), never in a tight loop; a wait longer than `maxDelay` is
///   not slept: the failure carries the `Retry-After` for the app to schedule;
/// - at most 100 assets and 3 `vs` codes per request.
public struct RateHubClient: Sendable {
    public typealias Sleeper = @Sendable (Duration) async throws -> Void

    /// Host chain with failover. Pass host-only base URLs (`https://host`), so the quarantine key is the host.
    public let selector: HostSelector<URL>
    public var transport: any RateHubTransport
    public var auth: RateHubAuth
    public var retry: RateHubRetryPolicy
    public var sleep: Sleeper
    /// Jitter source in [0, 1). Timing only, never touches money.
    public var jitter: @Sendable () -> Double
    public var onEvent: @Sendable (RateHubEvent) -> Void

    public init(
        selector: HostSelector<URL>,
        transport: any RateHubTransport = URLSessionRateHubTransport(),
        auth: RateHubAuth,
        retry: RateHubRetryPolicy = RateHubRetryPolicy(),
        sleep: @escaping Sleeper = { try await Task.sleep(for: $0) },
        jitter: @escaping @Sendable () -> Double = { Double.random(in: 0..<1) },
        onEvent: @escaping @Sendable (RateHubEvent) -> Void = { _ in }
    ) {
        self.selector = selector
        self.transport = transport
        self.auth = auth
        self.retry = retry
        self.sleep = sleep
        self.jitter = jitter
        self.onEvent = onEvent
    }

    // MARK: - Low level

    private struct Served: HostResponse {
        let reply: RateHubReply
        var statusCode: Int { reply.response.statusCode }
        func value(forHTTPHeaderField field: String) -> String? { reply.response.value(forHTTPHeaderField: field) }
    }

    /// One request through the host chain, no retries: the selector walks the hosts per the app's policy and the
    /// answer says which host produced it. `body` is built per host, so an app whose payload depends on the host
    /// (sigma-tracker's host-bound dynamic uids) can vary it. When every host is dead the last response is
    /// returned (check `statusCode` and `retryAfter`), else the last error is thrown.
    public func post(path: String, body: @escaping @Sendable (URL) throws -> Data) async throws -> RateHubReply {
        try await perform(method: "POST", path: path, body: body)
    }

    /// `GET`, for `/healthz` or `/v1/meta` probes. The API key is sent too (harmless on open routes).
    public func get(path: String) async throws -> RateHubReply {
        try await perform(method: "GET", path: path, body: nil)
    }

    private func perform(method: String, path: String, body: (@Sendable (URL) throws -> Data)?) async throws -> RateHubReply {
        let transport = transport
        let headers = auth.headers
        let served = try await selector.send { (host: URL, timeout: TimeInterval) async throws -> Served in
            var fields = headers()
            if body != nil { fields["Content-Type"] = "application/json" }
            fields["Accept"] = "application/json"
            let request = RateHubHTTPRequest(
                url: host.appendingPathComponent(path), method: method, headers: fields,
                body: try body?(host), timeout: timeout
            )
            return Served(reply: RateHubReply(response: try await transport.send(request), host: host))
        }
        return served.reply
    }

    // MARK: - One round

    private enum Round {
        case ok(Data)
        case retry(failure: RateHubFailure, retryAfter: TimeInterval?)
        case giveUp(RateHubFailure)
    }

    /// One request and its classification: 200 is data; 429/503 and transport errors are worth retrying; any other
    /// status is final.
    private func round(path: String, body: Data, attempt: Int) async -> Round {
        do {
            let reply = try await post(path: path) { _ in body }
            let response = reply.response
            onEvent(.response(path: path, host: reply.host.host, status: response.statusCode, attempt: attempt,
                              retryAfter: response.retryAfter))
            if response.statusCode == 200 { return .ok(response.body) }
            let failure = RateHubFailure.http(
                status: response.statusCode, retryAfter: response.retryAfter, error: RateHubErrorBody.parse(response.body)
            )
            if response.statusCode == 429 || response.statusCode == 503 {
                return .retry(failure: failure, retryAfter: response.retryAfter)
            }
            return .giveUp(failure)
        } catch {
            if Task.isCancelled || error is CancellationError { return .giveUp(.cancelled) }
            let failure = RateHubFailure.transport(String(describing: error))
            onEvent(.failed(path: path, failure: failure, attempt: attempt))
            return .retry(failure: failure, retryAfter: nil)
        }
    }

    /// Sleeps the back-off before the next attempt; `false` means stop (budget spent, wait too long, cancelled).
    private func wait(afterAttempt attempt: Int, retryAfter: TimeInterval?, remaining: Int) async -> Bool {
        guard let delay = retry.delay(beforeRetry: attempt, retryAfter: retryAfter, jitter: jitter()) else {
            onEvent(.notRetrying(remaining: remaining))
            return false
        }
        do { try await sleep(delay) } catch { return false }
        return true
    }

    // MARK: - Current rates

    /// The usable quote per uid, from `POST /v1/rates`. Batches of at most 100, sent one after another.
    ///
    /// A 429/503 or a transport error retries the same uids; `pending` items are re-asked on their own after their
    /// `retry_after`. Any other status or an undecodable body gives that batch up. Usability is judged on the first
    /// `vs` code (`usd` by default).
    /// - Parameter assetClass: when given, an item whose `type` contradicts it is dropped (finsumo#376). One call
    ///   asks one class; an app mixing fiat and crypto calls once per class or cross-checks with
    ///   ``RateHubRate/contradicts(_:)`` itself.
    public func quotes(
        uids: [UInt64], vs: [String] = [RateHub.usd], include: [String]? = nil, source: String? = nil,
        assetClass: RateHubAssetClass? = nil
    ) async -> RateHubQuoteResult {
        precondition(!vs.isEmpty && vs.count <= RateHub.maxVsPerRequest, "vs holds 1...\(RateHub.maxVsPerRequest) codes")
        var result = RateHubQuoteResult()
        for batch in RateHub.batches(uids) {
            if Task.isCancelled { result.failure = .cancelled; break }
            let got = await fetchQuotes(batch: batch, vs: vs, include: include, source: source, assetClass: assetClass)
            result.rates.merge(got.rates) { _, new in new }
            result.pending.formUnion(got.pending)
            if let failure = got.failure { result.failure = failure }
        }
        return result
    }

    private func fetchQuotes(
        batch: [UInt64], vs: [String], include: [String]?, source: String?, assetClass: RateHubAssetClass?
    ) async -> RateHubQuoteResult {
        var out = RateHubQuoteResult()
        var remaining = batch
        var attempt = 0
        while !remaining.isEmpty {
            attempt += 1
            let retryAfter: TimeInterval?
            do {
                let body = try JSONEncoder().encode(RateHubRatesRequest(assets: remaining, vs: vs, include: include, source: source))
                switch await round(path: RateHub.ratesPath, body: body, attempt: attempt) {
                case .ok(let data):
                    guard let decoded = try? RateHubRatesResponse.decode(data) else {
                        onEvent(.failed(path: RateHub.ratesPath, failure: .undecodable, attempt: attempt))
                        out.failure = .undecodable
                        return out
                    }
                    out.failure = nil
                    var pending: [UInt64] = []
                    var pendingWait: Int?
                    for item in decoded.rates {
                        if let assetClass, item.contradicts(assetClass) {
                            onEvent(.typeMismatch(uid: item.uid, type: item.type))
                        } else if item.usablePrice(quote: vs[0]) != nil {
                            out.rates[item.uid] = item
                        } else if item.status == .pending, remaining.contains(item.uid) {
                            pending.append(item.uid)
                            if let s = item.retryAfter { pendingWait = max(pendingWait ?? 0, s) }
                        } else if case .unknown(let raw) = item.status {
                            onEvent(.unknownStatus(uid: item.uid, raw: raw))
                        }
                    }
                    remaining = pending
                    out.pending = Set(pending)
                    retryAfter = pendingWait.map(TimeInterval.init)
                case .retry(let failure, let seconds):
                    out.failure = failure
                    retryAfter = seconds
                case .giveUp(let failure):
                    out.failure = failure
                    return out
                }
            } catch {
                out.failure = .undecodable
                return out
            }
            guard !remaining.isEmpty else { break }
            guard await wait(afterAttempt: attempt, retryAfter: retryAfter, remaining: remaining.count) else { break }
        }
        return out
    }

    // MARK: - Daily history

    /// One outcome per `(uid, day)`, from `POST /v1/rates/daily` (fiat and crypto).
    ///
    /// Requests are chunked to ``RateHub/maxDailyPairs`` and sent one after another. A pair already known final in
    /// `finality` is answered locally without a request; `pending` pairs are re-asked after their `retry_after` and
    /// come back as `.retryLater` when still pending. `.noRate` answers are recorded into `finality`.
    /// - Parameter assetClass: one request is for one class; an item of the other class is dropped.
    public func dailyRates(
        uids: [UInt64], days: [String], quote: String = RateHub.usd, assetClass: RateHubAssetClass? = nil,
        finality: RateHubDailyFinality? = nil
    ) async -> RateHubDailyResult {
        var result = RateHubDailyResult()
        var uidsToAsk: [UInt64] = []
        var daysToAsk: [String] = []
        for uid in Set(uids).sorted() {
            for day in days {
                let key = RateHubDailyKey(uid: uid, day: day)
                if finality?.contains(key) == true {
                    result.outcomes[key] = .noRate
                } else {
                    if !uidsToAsk.contains(uid) { uidsToAsk.append(uid) }
                    if !daysToAsk.contains(day) { daysToAsk.append(day) }
                }
            }
        }
        for chunk in RateHub.dailyChunks(uids: uidsToAsk, days: daysToAsk) {
            if Task.isCancelled { result.failure = .cancelled; break }
            let wanted = Set(chunk.uids.flatMap { uid in chunk.days.map { RateHubDailyKey(uid: uid, day: $0) } })
                .filter { finality?.contains($0) != true }
            let got = await fetchDaily(
                uids: chunk.uids, days: chunk.days, wanted: wanted, quote: quote, assetClass: assetClass
            )
            for (key, outcome) in got.outcomes {
                if outcome == .noRate { finality?.insert(key) }
                result.outcomes[key] = outcome
            }
            if let failure = got.failure { result.failure = failure }
        }
        return result
    }

    private func fetchDaily(
        uids: [UInt64], days: [String], wanted: Set<RateHubDailyKey>, quote: String, assetClass: RateHubAssetClass?
    ) async -> RateHubDailyResult {
        var out = RateHubDailyResult()
        var remaining = wanted
        var askUIDs = uids
        var askDays = days
        var attempt = 0
        while !remaining.isEmpty {
            attempt += 1
            let retryAfter: TimeInterval?
            do {
                let body = try JSONEncoder().encode(RateHubDailyRequest(assets: askUIDs, vs: [quote], days: askDays))
                switch await round(path: RateHub.dailyPath, body: body, attempt: attempt) {
                case .ok(let data):
                    guard let decoded = try? RateHubDailyResponse.decode(data) else {
                        onEvent(.failed(path: RateHub.dailyPath, failure: .undecodable, attempt: attempt))
                        out.failure = .undecodable
                        return out
                    }
                    out.failure = nil
                    var stillPending: Set<RateHubDailyKey> = []
                    var pendingWait: Int?
                    for item in decoded.rates where remaining.contains(item.key) {
                        guard let outcome = item.outcome(quote: quote, assetClass: assetClass) else {
                            if case .unknown(let raw) = item.status { onEvent(.unknownStatus(uid: item.uid, raw: raw)) }
                            remaining.remove(item.key)
                            continue
                        }
                        out.outcomes[item.key] = outcome
                        if case .retryLater(let seconds) = outcome {
                            stillPending.insert(item.key)
                            if let seconds { pendingWait = max(pendingWait ?? 0, seconds) }
                        }
                    }
                    // Pairs the response did not mention at all are not retried.
                    remaining = stillPending
                    askUIDs = Array(Set(stillPending.map(\.uid))).sorted()
                    askDays = Array(Set(stillPending.map(\.day))).sorted()
                    retryAfter = pendingWait.map(TimeInterval.init)
                case .retry(let failure, let seconds):
                    out.failure = failure
                    retryAfter = seconds
                case .giveUp(let failure):
                    out.failure = failure
                    return out
                }
            } catch {
                out.failure = .undecodable
                return out
            }
            guard !remaining.isEmpty else { break }
            guard await wait(afterAttempt: attempt, retryAfter: retryAfter, remaining: remaining.count) else { break }
        }
        return out
    }
}
