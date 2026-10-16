import Foundation

/// Strict decimal-string parsing for rate-hub's money fields (prices, percent changes, market numbers).
///
/// rate-hub sends decimals as JSON STRINGS so no binary floating point ever touches a price. `Decimal(string:)`
/// alone is lenient (it reads the numeric prefix of "12abc" as 12), so the whole string must match a plain
/// decimal literal first. A JSON number is not a string and is never parsed.
public enum RateHubDecimal {
    private static let pattern = #"^-?[0-9]+(\.[0-9]+)?([eE][-+]?[0-9]+)?$"#
    private static let posix = Locale(identifier: "en_US_POSIX")

    /// A finite decimal of any sign; `nil` for anything that is not a plain decimal literal (empty, "NaN",
    /// "inf", "1,5", "12abc", hex, surrounding spaces).
    public static func parse(_ string: String) -> Decimal? {
        guard string.range(of: pattern, options: .regularExpression) != nil,
              let value = Decimal(string: string, locale: posix), value.isFinite else { return nil }
        return value
    }

    /// A price: finite and strictly positive. Zero, negative and NaN mean "no rate" (finsumo#574), never a
    /// price of zero.
    public static func parsePrice(_ string: String) -> Decimal? {
        guard let value = parse(string), value > 0 else { return nil }
        return value
    }
}

/// RFC 3339 timestamps as rate-hub sends them, with or without fractional seconds.
public enum RateHubTimestamp {
    public static func parse(_ string: String) -> Date? {
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: string) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: string)
    }
}
