import Foundation

/// A zone as the UI shows it, resolved at one instant.
public struct TimeZoneRow: Sendable, Hashable, Identifiable {
    /// IANA identifier; also the selection value.
    public let identifier: String
    /// Display name (localized when possible, see `TimeZoneDirectory`).
    public let name: String
    public let cities: [String]
    /// Offset from GMT at the directory's `now` (DST-aware).
    public let offsetSeconds: Int
    /// `false` for a selection that is not one of `TimeZoneCatalog.entries`.
    public let isInCatalog: Bool
    let searchFields: [String]

    public var id: String { identifier }
    /// `GMT+5:30`, used in the picker list.
    public var gmtLabel: String { TimeZoneOffsetFormatter.gmt(seconds: offsetSeconds) }
    /// `UTC+5:30`, used on the settings row.
    public var utcLabel: String { TimeZoneOffsetFormatter.utc(seconds: offsetSeconds) }
    /// Cities joined with commas (`Berlin, Paris`); empty when there are none.
    public var citiesText: String { cities.joined(separator: ", ") }
}

/// Resolves, sorts and searches zones for one locale and one instant.
///
/// Nothing here reads the device locale, time zone or clock: both are injected.
///
/// Display-name rule: use `TimeZone.localizedName(for: .generic, locale:)`; when it
/// returns nil, or a raw `GMT+03:00`-style string, fall back to the curated English
/// name (catalog zones) or to the identifier's last path component (other zones).
/// UTC aliases (`UTC`, `GMT`, `Etc/UTC`, `Zulu`, ...) are always named "UTC".
///
/// A selection whose identifier is not in the catalog (e.g. `Asia/Novosibirsk`) renders
/// normally (localized generic name plus offset, and its identifier tail as the city) and is listed as an extra row,
/// sorted with the rest. An identifier Foundation cannot resolve at all is treated as offset 0.
public struct TimeZoneDirectory: Sendable {
    public typealias NameResolver = @Sendable (_ zone: TimeZone, _ locale: Locale) -> String?

    /// Foundation's localized generic name (`Moscow Time`).
    public static let foundationNameResolver: NameResolver = { zone, locale in
        zone.localizedName(for: .generic, locale: locale)
    }

    /// Zero-offset UTC aliases; always named "UTC" with no cities (Foundation says
    /// "Coordinated Universal Time", "Greenwich Mean Time" or a raw "GMT+00:00").
    static let utcAliases: Set<String> = [
        "UTC", "GMT", "UCT", "Zulu", "Universal", "Greenwich", "GMT0",
        "Etc/UTC", "Etc/GMT", "Etc/UCT", "Etc/Zulu", "Etc/Universal", "Etc/Greenwich",
        "Etc/GMT0", "Etc/GMT+0", "Etc/GMT-0",
    ]

    private static let englishLocale = Locale(identifier: "en_US")

    private let catalog: [TimeZoneEntry]
    private let locale: Locale
    private let now: Date
    private let nameResolver: NameResolver

    public init(
        locale: Locale,
        now: Date,
        catalog: [TimeZoneEntry] = TimeZoneCatalog.entries,
        nameResolver: @escaping NameResolver = TimeZoneDirectory.foundationNameResolver
    ) {
        self.locale = locale
        self.now = now
        self.catalog = catalog
        self.nameResolver = nameResolver
    }

    /// The row for any identifier, catalogued or not.
    public func row(for identifier: String) -> TimeZoneRow {
        let entry = catalog.first { $0.identifier == identifier }
        let zone = TimeZone(identifier: identifier)
        let offset = zone?.secondsFromGMT(for: now) ?? 0
        let isUTC = Self.utcAliases.contains(identifier)
        let localized = zone.flatMap { nameResolver($0, locale) }.flatMap(Self.usableName)
        let name = isUTC ? "UTC" : localized ?? entry?.englishName ?? Self.fallbackName(identifier)
        // A zone outside the catalog gets its identifier tail as its only "city", so it
        // is distinguishable from a catalog zone with the same generic name, and searchable.
        let cities = entry?.cities(for: locale) ?? (isUTC ? [] : [Self.fallbackName(identifier)])
        // Searchable in the UI language (name, cities) and still in English (name, cities,
        // IANA id), so "Moscow" works in a Russian UI and "Москва" in a Russian UI too.
        var fields = [name]
        fields.append(contentsOf: cities)
        if let english = zone.flatMap({ nameResolver($0, Self.englishLocale) }).flatMap(Self.usableName) {
            fields.append(english)
        }
        if let entry {
            fields.append(entry.englishName)
            fields.append(contentsOf: entry.cities)
            fields.append(contentsOf: entry.aliases)
        }
        fields.append(identifier)
        fields.append(identifier.replacingOccurrences(of: "_", with: " "))
        fields.append(TimeZoneOffsetFormatter.gmt(seconds: offset))
        fields.append(TimeZoneOffsetFormatter.utc(seconds: offset))
        return TimeZoneRow(
            identifier: identifier,
            name: name,
            cities: cities,
            offsetSeconds: offset,
            isInCatalog: entry != nil,
            searchFields: fields.map(Self.fold)
        )
    }

    /// All catalog rows (plus `selected` when it is not catalogued), sorted by current
    /// offset ascending, ties by name, then filtered by `query` (empty = no filter).
    public func rows(including selected: String? = nil, matching query: String = "") -> [TimeZoneRow] {
        var all = catalog.map { row(for: $0.identifier) }
        if let selected, !catalog.contains(where: { $0.identifier == selected }) {
            all.append(row(for: selected))
        }
        all.sort(by: areInOrder)
        let needle = Self.fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !needle.isEmpty else { return all }
        return all.filter { $0.searchFields.contains { $0.contains(needle) } }
    }

    private func areInOrder(_ a: TimeZoneRow, _ b: TimeZoneRow) -> Bool {
        if a.offsetSeconds != b.offsetSeconds { return a.offsetSeconds < b.offsetSeconds }
        let order = a.name.compare(b.name, options: [.caseInsensitive, .diacriticInsensitive], range: nil, locale: locale)
        if order != .orderedSame { return order == .orderedAscending }
        return a.identifier < b.identifier
    }

    // Case- and diacritic-insensitive, with a fixed locale so the device's never leaks in.
    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    /// nil for a raw `GMT`, `GMT+03:00` or empty name.
    static func usableName(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("GMT") {
            let rest = trimmed.dropFirst(3)
            if rest.isEmpty || rest.first == "+" || rest.first == "-" || rest.first == "\u{2212}" { return nil }
        }
        return trimmed
    }

    static func fallbackName(_ identifier: String) -> String {
        let last = identifier.split(separator: "/").last.map(String.init) ?? identifier
        return last.replacingOccurrences(of: "_", with: " ")
    }
}
