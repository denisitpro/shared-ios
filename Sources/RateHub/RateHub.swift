import Foundation

/// Namespace for rate-hub's contract constants and the pure request-shaping helpers.
///
/// The package ships no host, no API key and no uid table: hosts come from the app (or `RegionalHosts`), the key
/// value is supplied by the app at runtime, and which assets to ask for is the app's business.
public enum RateHub {
    /// The path of `POST /v1/rates` (no leading slash; appended to a host base URL).
    public static let ratesPath = "v1/rates"
    /// The path of `POST /v1/rates/daily`.
    public static let dailyPath = "v1/rates/daily"

    /// Server-enforced request limits (`GET /v1/meta`: `max_assets`, `max_vs`, `max_daily_pairs`).
    public static let maxAssetsPerRequest = 100
    public static let maxVsPerRequest = 3
    public static let maxDailyPairs = 1000

    /// The quote code of the usual request: `prices.usd` is USD per 1 unit of the asset.
    public static let usd = "usd"

    /// Splits `uids` into request-sized batches, de-duplicated, in first-seen order.
    public static func batches(_ uids: [UInt64], size: Int = maxAssetsPerRequest) -> [[UInt64]] {
        guard size > 0 else { return [] }
        var seen: Set<UInt64> = []
        let unique = uids.filter { seen.insert($0).inserted }
        return stride(from: 0, to: unique.count, by: size).map {
            Array(unique[$0..<min($0 + size, unique.count)])
        }
    }

    /// One request of the daily endpoint: a full `uids x days` grid.
    public struct DailyChunk: Sendable, Equatable {
        public let uids: [UInt64]
        public let days: [String]
    }

    /// Splits the `uids x days` grid into requests of at most `maxPairs` pairs (and 100 assets); each chunk is
    /// itself a full grid, as the endpoint takes one.
    public static func dailyChunks(uids: [UInt64], days: [String], maxPairs: Int = maxDailyPairs) -> [DailyChunk] {
        guard !uids.isEmpty, !days.isEmpty, maxPairs > 0 else { return [] }
        let perRequestAssets = min(maxAssetsPerRequest, maxPairs)
        var out: [DailyChunk] = []
        for uidChunk in batches(uids, size: perRequestAssets) {
            let perRequestDays = max(1, maxPairs / uidChunk.count)
            for start in stride(from: 0, to: days.count, by: perRequestDays) {
                out.append(DailyChunk(uids: uidChunk, days: Array(days[start..<min(start + perRequestDays, days.count)])))
            }
        }
        return out
    }

    /// `YYYY-MM-DD` of the UTC calendar day containing `date` (the daily endpoint's day key).
    public static func dayString(utcDay date: Date) -> String {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let parts = utc.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}
