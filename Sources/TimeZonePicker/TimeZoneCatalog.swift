import Foundation

/// One curated zone: a representative IANA identifier plus the English
/// fallback name, the cities shown beside it and hidden search aliases.
public struct TimeZoneEntry: Sendable, Hashable {
    public let identifier: String
    /// Curated English generic name, used when Foundation has no usable localized one.
    public let englishName: String
    /// One to three cities, shown in secondary colour (and searchable).
    public let cities: [String]
    /// Abbreviations such as `est` or `cet`; searchable, never displayed.
    public let aliases: [String]

    public init(identifier: String, englishName: String, cities: [String], aliases: [String]) {
        self.identifier = identifier
        self.englishName = englishName
        self.cities = cities
        self.aliases = aliases
    }
}

/// The built-in 30-zone catalog. Zones outside it are still supported as a selection
/// (see `TimeZoneDirectory`).
public enum TimeZoneCatalog {
    public static let entries: [TimeZoneEntry] = [
        ("America/Los_Angeles", "Pacific Time", ["Los Angeles", "Vancouver"], "pst pdt pt"),
        ("America/Denver", "Mountain Time", ["Denver"], "mst mdt mt"),
        ("America/Chicago", "Central Time", ["Chicago"], "cst cdt ct"),
        ("America/Mexico_City", "Mexico Time", ["Mexico City"], "cst"),
        ("America/New_York", "Eastern Time", ["New York", "Toronto"], "est edt et"),
        ("America/St_Johns", "Newfoundland Time", ["St. John's"], "nst ndt"),
        ("America/Sao_Paulo", "Brasília Time", ["São Paulo", "Rio de Janeiro"], "brt"),
        ("America/Argentina/Buenos_Aires", "Argentina Time", ["Buenos Aires"], "art"),
        ("UTC", "UTC", [], "utc"),
        ("Europe/London", "British Time", ["London", "Edinburgh"], "gmt bst"),
        ("Europe/Lisbon", "Western European Time", ["Lisbon"], "wet west"),
        ("Europe/Berlin", "Central European Time", ["Berlin", "Paris", "Belgrade"], "cet cest"),
        ("Europe/Kyiv", "Eastern European Time", ["Kyiv", "Athens", "Helsinki"], "eet eest"),
        ("Europe/Moscow", "Moscow Time", ["Moscow"], "msk"),
        ("Europe/Istanbul", "Turkey Time", ["Istanbul"], "trt"),
        ("Asia/Dubai", "Gulf Time", ["Dubai"], "gst"),
        ("Asia/Tbilisi", "Georgia Time", ["Tbilisi"], "get"),
        ("Asia/Yerevan", "Armenia Time", ["Yerevan"], "amt"),
        ("Asia/Almaty", "Kazakhstan Time", ["Almaty"], "almt"),
        ("Asia/Tashkent", "Uzbekistan Time", ["Tashkent"], "uzt"),
        ("Asia/Kolkata", "India Time", ["Kolkata", "Mumbai", "Delhi"], "ist"),
        ("Asia/Kathmandu", "Nepal Time", ["Kathmandu"], "npt"),
        ("Asia/Bangkok", "Indochina Time", ["Bangkok", "Hanoi", "Ho Chi Minh City"], "ict"),
        ("Asia/Singapore", "Singapore Time", ["Singapore"], "sgt"),
        ("Asia/Makassar", "Central Indonesia Time", ["Bali"], "wita"),
        ("Asia/Shanghai", "China Time", ["Beijing", "Shanghai", "Hong Kong"], "hkt cst"),
        ("Asia/Tokyo", "Japan Time", ["Tokyo"], "jst"),
        ("Asia/Seoul", "Korea Time", ["Seoul"], "kst"),
        ("Australia/Sydney", "Eastern Australia Time", ["Sydney", "Melbourne"], "aest aedt"),
        ("Pacific/Auckland", "New Zealand Time", ["Auckland"], "nzst nzdt"),
    ].map { id, name, cities, aliases in
        TimeZoneEntry(
            identifier: id,
            englishName: name,
            cities: cities,
            aliases: aliases.split(separator: " ").map(String.init)
        )
    }
}
