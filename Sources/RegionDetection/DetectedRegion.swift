import Foundation

/// The country the device's public IP resolves to, plus how fresh and how
/// trustworthy that answer is. IP-based on purpose: no location permission, and
/// a VPN changes the answer exactly as it changes the route to a backend.
public struct DetectedRegion: Sendable, Codable, Equatable {
    /// ISO 3166-1 alpha-2, uppercased (`RU`, `SG`). `nil` = never detected.
    public var countryCode: String?
    /// When `countryCode` was last *successfully* detected. A failed probe never
    /// moves this forward, so a TTL check stays honest. `.distantPast` when
    /// nothing was ever detected.
    public var checkedAt: Date
    /// Name of the probe that produced `countryCode` (`cloudflare`, `country.is`).
    public var source: String?
    /// Why the most recent refresh failed, `nil` when it succeeded. When set,
    /// `countryCode` is the last known (possibly outdated) answer.
    public var errorDescription: String?

    public init(countryCode: String?, checkedAt: Date, source: String? = nil, errorDescription: String? = nil) {
        self.countryCode = countryCode
        self.checkedAt = checkedAt
        self.source = source
        self.errorDescription = errorDescription
    }

    /// "Singapore" in `locale`; the bare code when the locale has no name for
    /// it; `nil` while unknown.
    public func localizedName(in locale: Locale) -> String? {
        guard let code = countryCode else { return nil }
        return locale.localizedString(forRegionCode: code) ?? code
    }

    /// `true` when there is no answer, or it is `ttl` seconds old or older.
    public func isStale(ttl: TimeInterval, now: Date = Date()) -> Bool {
        guard countryCode != nil else { return true }
        return now.timeIntervalSince(checkedAt) >= ttl
    }

    /// Uppercased two-letter ASCII code, or `nil` when `raw` is not one.
    public static func normalizedCode(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let code = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard code.count == 2, code.unicodeScalars.allSatisfy({ $0.isASCII && CharacterSet.uppercaseLetters.contains($0) }) else {
            return nil
        }
        return code
    }
}
