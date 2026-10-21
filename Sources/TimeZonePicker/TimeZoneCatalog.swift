import Foundation

/// One curated zone: a representative IANA identifier plus the English
/// fallback name, the cities shown beside it and hidden search aliases.
public struct TimeZoneEntry: Sendable, Hashable {
    public let identifier: String
    /// Curated English generic name, used when Foundation has no usable localized one.
    public let englishName: String
    /// One to four English cities, shown in secondary colour (and searchable). They are
    /// the display fallback for any language without an entry in `localizedCities`.
    public let cities: [String]
    /// The same cities, in the same order, per language code (`"ru"`, `"es"`). Displayed
    /// and searched when the UI language matches; English is always searchable too.
    public let localizedCities: [String: [String]]
    /// Abbreviations such as `est` or `cet`; searchable, never displayed.
    public let aliases: [String]

    public init(
        identifier: String,
        englishName: String,
        cities: [String],
        aliases: [String],
        localizedCities: [String: [String]] = [:]
    ) {
        self.identifier = identifier
        self.englishName = englishName
        self.cities = cities
        self.aliases = aliases
        self.localizedCities = localizedCities
    }

    /// The cities for `locale`'s language, or the English ones when there is no translation.
    public func cities(for locale: Locale) -> [String] {
        guard let code = locale.language.languageCode?.identifier else { return cities }
        return localizedCities[code] ?? cities
    }
}

/// The built-in 45-zone catalog (30 world zones plus the Russian time zones and their CIS neighbours). Zones outside it are still supported as a selection
/// (see `TimeZoneDirectory`).
///
/// City names are curated here, not read from Foundation (which has no city names): a
/// plain Swift table keeps them testable, free of resource-bundle lookups, and independent
/// of the system language, so the app's in-app language (an environment locale) decides
/// what is shown. Languages: English (base), Spanish, Russian; any other falls back to English.
public enum TimeZoneCatalog {
    public static let entries: [TimeZoneEntry] = [
        entry("America/Los_Angeles", "Pacific Time", "Los Angeles|Vancouver", es: "Los Ángeles|Vancouver", ru: "Лос-Анджелес|Ванкувер", "pst pdt pt"),
        entry("America/Denver", "Mountain Time", "Denver", es: "Denver", ru: "Денвер", "mst mdt mt"),
        entry("America/Chicago", "Central Time", "Chicago", es: "Chicago", ru: "Чикаго", "cst cdt ct"),
        entry("America/Mexico_City", "Mexico Time", "Mexico City", es: "Ciudad de México", ru: "Мехико", "cst"),
        entry("America/New_York", "Eastern Time", "New York|Toronto", es: "Nueva York|Toronto", ru: "Нью-Йорк|Торонто", "est edt et"),
        entry("America/St_Johns", "Newfoundland Time", "St. John's", es: "San Juan de Terranova", ru: "Сент-Джонс", "nst ndt"),
        entry("America/Sao_Paulo", "Brasília Time", "São Paulo|Rio de Janeiro", es: "São Paulo|Río de Janeiro", ru: "Сан-Паулу|Рио-де-Жанейро", "brt"),
        entry("America/Argentina/Buenos_Aires", "Argentina Time", "Buenos Aires", es: "Buenos Aires", ru: "Буэнос-Айрес", "art"),
        entry("UTC", "UTC", "", es: "", ru: "", "utc"),
        entry("Europe/London", "British Time", "London|Edinburgh", es: "Londres|Edimburgo", ru: "Лондон|Эдинбург", "gmt bst"),
        entry("Europe/Lisbon", "Western European Time", "Lisbon", es: "Lisboa", ru: "Лиссабон", "wet west"),
        entry("Europe/Berlin", "Central European Time", "Berlin|Paris|Madrid|Belgrade", es: "Berlín|París|Madrid|Belgrado", ru: "Берлин|Париж|Мадрид|Белград", "cet cest"),
        entry("Europe/Kyiv", "Eastern European Time", "Kyiv|Athens|Helsinki", es: "Kiev|Atenas|Helsinki", ru: "Киев|Афины|Хельсинки", "eet eest"),
        entry("Europe/Kaliningrad", "Kaliningrad Time", "Kaliningrad", es: "Kaliningrado", ru: "Калининград", "eet"),
        entry("Europe/Chisinau", "Moldova Time", "Chisinau", es: "Chisináu", ru: "Кишинёв", "eet eest"),
        entry("Europe/Moscow", "Moscow Time", "Moscow|Saint Petersburg|Kazan|Nizhny Novgorod", es: "Moscú|San Petersburgo|Kazán|Nizhni Nóvgorod", ru: "Москва|Санкт-Петербург|Казань|Нижний Новгород", "msk"),
        entry("Europe/Minsk", "Belarus Time", "Minsk", es: "Minsk", ru: "Минск", ""),
        entry("Europe/Istanbul", "Turkey Time", "Istanbul", es: "Estambul", ru: "Стамбул", "trt"),
        entry("Asia/Dubai", "Gulf Time", "Dubai", es: "Dubái", ru: "Дубай", "gst"),
        entry("Europe/Samara", "Samara Time", "Samara|Izhevsk", es: "Samara|Izhevsk", ru: "Самара|Ижевск", "samt"),
        entry("Asia/Baku", "Azerbaijan Time", "Baku", es: "Bakú", ru: "Баку", "azt"),
        entry("Asia/Tbilisi", "Georgia Time", "Tbilisi", es: "Tiflis", ru: "Тбилиси", "get"),
        entry("Asia/Yerevan", "Armenia Time", "Yerevan", es: "Ereván", ru: "Ереван", "amt"),
        entry("Asia/Almaty", "Kazakhstan Time", "Almaty", es: "Almatý", ru: "Алматы", "almt"),
        entry("Asia/Tashkent", "Uzbekistan Time", "Tashkent", es: "Taskent", ru: "Ташкент", "uzt"),
        entry("Asia/Yekaterinburg", "Yekaterinburg Time", "Yekaterinburg|Chelyabinsk|Perm|Ufa", es: "Ekaterimburgo|Cheliábinsk|Perm|Ufá", ru: "Екатеринбург|Челябинск|Пермь|Уфа", "yekt"),
        entry("Asia/Kolkata", "India Time", "Kolkata|Mumbai|Delhi", es: "Calcuta|Bombay|Delhi", ru: "Калькутта|Мумбаи|Дели", "ist"),
        entry("Asia/Kathmandu", "Nepal Time", "Kathmandu", es: "Katmandú", ru: "Катманду", "npt"),
        entry("Asia/Omsk", "Omsk Time", "Omsk", es: "Omsk", ru: "Омск", "omst"),
        entry("Asia/Bishkek", "Kyrgyzstan Time", "Bishkek", es: "Biskek", ru: "Бишкек", "kgt"),
        entry("Asia/Bangkok", "Indochina Time", "Bangkok|Hanoi|Ho Chi Minh City", es: "Bangkok|Hanói|Ciudad Ho Chi Minh", ru: "Бангкок|Ханой|Хошимин", "ict"),
        entry("Asia/Novosibirsk", "Novosibirsk Time", "Novosibirsk|Tomsk|Barnaul", es: "Novosibirsk|Tomsk|Barnaúl", ru: "Новосибирск|Томск|Барнаул", "novt"),
        entry("Asia/Krasnoyarsk", "Krasnoyarsk Time", "Krasnoyarsk|Kemerovo", es: "Krasnoyarsk|Kémerovo", ru: "Красноярск|Кемерово", "krat"),
        entry("Asia/Singapore", "Singapore Time", "Singapore", es: "Singapur", ru: "Сингапур", "sgt"),
        entry("Asia/Makassar", "Central Indonesia Time", "Bali", es: "Bali", ru: "Бали", "wita"),
        entry("Asia/Shanghai", "China Time", "Beijing|Shanghai|Hong Kong", es: "Pekín|Shanghái|Hong Kong", ru: "Пекин|Шанхай|Гонконг", "hkt cst"),
        entry("Asia/Irkutsk", "Irkutsk Time", "Irkutsk|Ulan-Ude", es: "Irkutsk|Ulán-Udé", ru: "Иркутск|Улан-Удэ", "irkt"),
        entry("Asia/Tokyo", "Japan Time", "Tokyo", es: "Tokio", ru: "Токио", "jst"),
        entry("Asia/Seoul", "Korea Time", "Seoul", es: "Seúl", ru: "Сеул", "kst"),
        entry("Asia/Yakutsk", "Yakutsk Time", "Yakutsk|Chita", es: "Yakutsk|Chitá", ru: "Якутск|Чита", "yakt"),
        entry("Australia/Sydney", "Eastern Australia Time", "Sydney|Melbourne", es: "Sídney|Melbourne", ru: "Сидней|Мельбурн", "aest aedt"),
        entry("Asia/Vladivostok", "Vladivostok Time", "Vladivostok|Khabarovsk", es: "Vladivostok|Jabárovsk", ru: "Владивосток|Хабаровск", "vlat"),
        entry("Asia/Magadan", "Magadan Time", "Magadan|Yuzhno-Sakhalinsk", es: "Magadán|Yuzhno-Sajalinsk", ru: "Магадан|Южно-Сахалинск", "magt"),
        entry("Asia/Kamchatka", "Kamchatka Time", "Petropavlovsk-Kamchatsky", es: "Petropavlovsk-Kamchatski", ru: "Петропавловск-Камчатский", "pett"),
        entry("Pacific/Auckland", "New Zealand Time", "Auckland", es: "Auckland", ru: "Окленд", "nzst nzdt"),
    ]

    /// `|` separates cities; an empty string means none.
    private static func entry(
        _ id: String, _ name: String, _ en: String, es: String, ru: String, _ aliases: String
    ) -> TimeZoneEntry {
        func split(_ text: String) -> [String] { text.split(separator: "|").map(String.init) }
        return TimeZoneEntry(
            identifier: id,
            englishName: name,
            cities: split(en),
            aliases: aliases.split(separator: " ").map(String.init),
            localizedCities: ["es": split(es), "ru": split(ru)]
        )
    }
}
