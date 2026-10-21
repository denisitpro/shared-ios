import Foundation
import Testing
@testable import TimeZonePicker

// 2026-01-15 12:00 UTC.
private let winter = Date(timeIntervalSince1970: 1_768_478_400)
private let en = Locale(identifier: "en_US")
private let ru = Locale(identifier: "ru_RU")
private let es = Locale(identifier: "es_ES")

private func ids(_ rows: [TimeZoneRow]) -> [String] { rows.map(\.identifier) }

struct LocalizedSearchTests {
    @Test func russianCitiesAreDisplayedAndSearchable() {
        let dir = TimeZoneDirectory(locale: ru, now: winter)
        #expect(dir.row(for: "Europe/Moscow").cities.first == "Москва")
        #expect(dir.row(for: "America/Los_Angeles").cities == ["Лос-Анджелес", "Ванкувер"])
        #expect(ids(dir.rows(matching: "моск")).contains("Europe/Moscow"))
        #expect(ids(dir.rows(matching: "ЛОС-анджелес")) == ["America/Los_Angeles"])
    }

    @Test func russianNamesComeFromFoundation() {
        let dir = TimeZoneDirectory(locale: ru, now: winter)
        let name = dir.row(for: "Europe/Moscow").name
        #expect(name != "Moscow Time")
        #expect(name.range(of: "[а-яА-Я]", options: .regularExpression) != nil, "\(name)")
        #expect(ids(dir.rows(matching: name)).contains("Europe/Moscow"))
    }

    @Test func madridFoundInRussianUIInBothScripts() {
        let dir = TimeZoneDirectory(locale: ru, now: winter)
        #expect(ids(dir.rows(matching: "мадрид")) == ["Europe/Berlin"])
        #expect(ids(dir.rows(matching: "madrid")) == ["Europe/Berlin"])
    }

    @Test func englishAndIdentifierStillSearchableInRussianUI() {
        let dir = TimeZoneDirectory(locale: ru, now: winter)
        #expect(ids(dir.rows(matching: "Moscow")).contains("Europe/Moscow"))
        #expect(ids(dir.rows(matching: "Europe/Moscow")) == ["Europe/Moscow"])
        #expect(ids(dir.rows(matching: "sao paulo")) == ["America/Sao_Paulo"])
        #expect(ids(dir.rows(matching: "buenos_aires")) == ["America/Argentina/Buenos_Aires"])
        #expect(ids(dir.rows(matching: "cest")) == ["Europe/Berlin"])
    }

    @Test func spanishCitiesDiacriticInsensitive() {
        let dir = TimeZoneDirectory(locale: es, now: winter)
        #expect(dir.row(for: "Europe/Moscow").cities.first == "Moscú")
        #expect(ids(dir.rows(matching: "moscu")).contains("Europe/Moscow"))
        #expect(ids(dir.rows(matching: "nueva york")) == ["America/New_York"])
        #expect(ids(dir.rows(matching: "Mexico")).contains("America/Mexico_City"))
        #expect(ids(dir.rows(matching: "ciudad de mexico")).contains("America/Mexico_City"))
        #expect(ids(dir.rows(matching: "madrid")) == ["Europe/Berlin"])
    }

    @Test func englishUIKeepsEnglishCitiesAndDoesNotFindRussian() {
        let dir = TimeZoneDirectory(locale: en, now: winter)
        #expect(dir.row(for: "Europe/Moscow").cities.first == "Moscow")
        #expect(ids(dir.rows(matching: "москва")).isEmpty)
    }

    @Test func unknownLanguageFallsBackToEnglishCities() {
        let dir = TimeZoneDirectory(locale: Locale(identifier: "fr_FR"), now: winter)
        #expect(dir.row(for: "Europe/Moscow").cities.first == "Moscow")
    }

    @Test func everyCatalogEntryHasMatchingCityCountsPerLanguage() {
        for entry in TimeZoneCatalog.entries {
            for code in ["es", "ru"] {
                #expect(entry.localizedCities[code]?.count == entry.cities.count, "\(entry.identifier) \(code)")
            }
        }
    }
}

struct RussianZonesTests {
    @Test func russianZonesAreInTheCatalog() {
        let all = Set(TimeZoneCatalog.entries.map(\.identifier))
        for id in ["Europe/Kaliningrad", "Europe/Moscow", "Europe/Samara", "Asia/Yekaterinburg", "Asia/Omsk",
                   "Asia/Novosibirsk", "Asia/Krasnoyarsk", "Asia/Irkutsk", "Asia/Yakutsk", "Asia/Vladivostok",
                   "Asia/Magadan", "Asia/Kamchatka", "Europe/Minsk", "Asia/Baku", "Asia/Bishkek", "Europe/Chisinau"] {
            #expect(all.contains(id), "\(id)")
        }
        #expect(all.count == TimeZoneCatalog.entries.count)
    }

    @Test func russianCitiesFindTheirRowsInRussianUI() {
        let dir = TimeZoneDirectory(locale: ru, now: winter)
        #expect(ids(dir.rows(matching: "новосиб")) == ["Asia/Novosibirsk"])
        #expect(ids(dir.rows(matching: "екатеринбург")) == ["Asia/Yekaterinburg"])
        #expect(ids(dir.rows(matching: "петербург")) == ["Europe/Moscow"])
        #expect(ids(dir.rows(matching: "Кемерово")) == ["Asia/Krasnoyarsk"])
        #expect(ids(dir.rows(matching: "хабаровск")) == ["Asia/Vladivostok"])
        #expect(ids(dir.rows(matching: "кишинев")) == ["Europe/Chisinau"])
    }

    @Test func offsetsMatchRealWorld() {
        let dir = TimeZoneDirectory(locale: en, now: winter)
        let hours = [
            "Europe/Kaliningrad": 2, "Europe/Moscow": 3, "Europe/Minsk": 3, "Europe/Samara": 4, "Asia/Baku": 4,
            "Asia/Yekaterinburg": 5, "Asia/Omsk": 6, "Asia/Bishkek": 6, "Asia/Novosibirsk": 7, "Asia/Krasnoyarsk": 7,
            "Asia/Irkutsk": 8, "Asia/Yakutsk": 9, "Asia/Vladivostok": 10, "Asia/Magadan": 11, "Asia/Kamchatka": 12,
            "Europe/Chisinau": 2,
        ]
        for (id, h) in hours { #expect(dir.row(for: id).offsetSeconds == h * 3600, "\(id)") }
    }

    @Test func englishCitiesSearchableInEnglishUI() {
        let dir = TimeZoneDirectory(locale: en, now: winter)
        #expect(ids(dir.rows(matching: "saint petersburg")) == ["Europe/Moscow"])
        #expect(ids(dir.rows(matching: "ulan-ude")) == ["Asia/Irkutsk"])
    }
}
