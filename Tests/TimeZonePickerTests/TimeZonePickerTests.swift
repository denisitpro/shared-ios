import Foundation
import Testing
@testable import TimeZonePicker

// 2026-01-15 12:00 UTC (northern winter) and 2026-07-15 12:00 UTC (northern summer).
private let winter = Date(timeIntervalSince1970: 1_768_478_400)
private let summer = Date(timeIntervalSince1970: 1_784_116_800)
private let en = Locale(identifier: "en_US")

private func directory(
    now: Date = winter,
    locale: Locale = en,
    resolver: @escaping TimeZoneDirectory.NameResolver = { _, _ in nil }
) -> TimeZoneDirectory {
    TimeZoneDirectory(locale: locale, now: now, nameResolver: resolver)
}

private func ids(_ rows: [TimeZoneRow]) -> [String] { rows.map(\.identifier) }

struct OffsetFormatterTests {
    @Test func wholeHalfAndQuarterHours() {
        #expect(TimeZoneOffsetFormatter.gmt(seconds: 3 * 3600) == "GMT+3")
        #expect(TimeZoneOffsetFormatter.gmt(seconds: 5 * 3600 + 1800) == "GMT+5:30")
        #expect(TimeZoneOffsetFormatter.gmt(seconds: 5 * 3600 + 2700) == "GMT+5:45")
    }

    @Test func negativeOffsets() {
        #expect(TimeZoneOffsetFormatter.gmt(seconds: -(2 * 3600 + 1800)) == "GMT-2:30")
        #expect(TimeZoneOffsetFormatter.utc(seconds: -(3 * 3600 + 1800)) == "UTC-3:30")
        #expect(TimeZoneOffsetFormatter.utc(seconds: -5 * 3600) == "UTC-5")
    }

    @Test func zeroAndUnderOneHour() {
        #expect(TimeZoneOffsetFormatter.gmt(seconds: 0) == "GMT+0")
        #expect(TimeZoneOffsetFormatter.utc(seconds: 0) == "UTC+0")
        #expect(TimeZoneOffsetFormatter.utc(seconds: -1800) == "UTC-0:30")
        #expect(TimeZoneOffsetFormatter.utc(seconds: 1800) == "UTC+0:30")
    }

    @Test func rowsCarryBothLabels() {
        let moscow = directory().row(for: "Europe/Moscow")
        #expect(moscow.gmtLabel == "GMT+3")
        #expect(moscow.utcLabel == "UTC+3")
        #expect(directory().row(for: "Asia/Kolkata").utcLabel == "UTC+5:30")
        #expect(directory().row(for: "Asia/Kathmandu").gmtLabel == "GMT+5:45")
        #expect(directory().row(for: "UTC").gmtLabel == "GMT+0")
        #expect(directory(now: summer).row(for: "America/St_Johns").utcLabel == "UTC-2:30")
        #expect(directory(now: winter).row(for: "America/St_Johns").utcLabel == "UTC-3:30")
    }
}

struct DaylightSavingTests {
    @Test func berlinFollowsDST() {
        #expect(directory(now: winter).row(for: "Europe/Berlin").gmtLabel == "GMT+1")
        #expect(directory(now: summer).row(for: "Europe/Berlin").gmtLabel == "GMT+2")
    }

    @Test func newYorkFollowsDST() {
        #expect(directory(now: winter).row(for: "America/New_York").gmtLabel == "GMT-5")
        #expect(directory(now: summer).row(for: "America/New_York").gmtLabel == "GMT-4")
    }
}

struct SortTests {
    @Test func sortedByCurrentOffsetThenName() {
        let rows = directory().rows()
        #expect(rows.count == TimeZoneCatalog.entries.count)
        #expect(rows.map(\.offsetSeconds) == rows.map(\.offsetSeconds).sorted())
        #expect(rows.first?.identifier == "America/Los_Angeles")
        #expect(rows.last?.identifier == "Pacific/Auckland")
        // Tie at GMT-6 in winter: "Central Time" before "Mexico Time".
        let all = ids(rows)
        let chicago = all.firstIndex(of: "America/Chicago")!
        #expect(all[chicago + 1] == "America/Mexico_City")
    }

    @Test func orderFollowsDST() {
        // Winter: Chicago (-6) ties Mexico City (-6); summer: Chicago is -5, after Mexico City (-6).
        let winterIDs = ids(directory(now: winter).rows())
        let summerIDs = ids(directory(now: summer).rows())
        #expect(winterIDs.firstIndex(of: "America/Chicago")! < winterIDs.firstIndex(of: "America/Mexico_City")!)
        #expect(summerIDs.firstIndex(of: "America/Mexico_City")! < summerIDs.firstIndex(of: "America/Chicago")!)
        let rows = directory(now: summer).rows()
        #expect(rows.map(\.offsetSeconds) == rows.map(\.offsetSeconds).sorted())
    }
}

struct SearchTests {
    @Test func caseInsensitive() {
        #expect(ids(directory().rows(matching: "BERLIN")).contains("Europe/Berlin"))
        #expect(ids(directory().rows(matching: "  moscow ")) == ["Europe/Moscow"])
    }

    @Test func diacriticInsensitive() {
        #expect(ids(directory().rows(matching: "sao")) == ["America/Sao_Paulo"])
        #expect(ids(directory().rows(matching: "brasilia")) == ["America/Sao_Paulo"])
    }

    @Test func hiddenAlias() {
        let rows = directory().rows(matching: "est")
        #expect(ids(rows).contains("America/New_York"))
        #expect(ids(directory().rows(matching: "cest")) == ["Europe/Berlin"])
        // Aliases are never part of what the row displays.
        let ny = directory().row(for: "America/New_York")
        #expect(!ny.name.lowercased().contains("edt"))
        #expect(!ny.citiesText.lowercased().contains("edt"))
    }

    @Test func offsetText() {
        let plus3 = ids(directory().rows(matching: "+3"))
        #expect(plus3.contains("Europe/Moscow"))
        #expect(!plus3.contains("Europe/Berlin"))
        let gmt3 = ids(directory().rows(matching: "gmt+3"))
        #expect(gmt3.contains("Europe/Moscow"))
        #expect(gmt3.contains("Europe/Istanbul"))
        #expect(!gmt3.contains("Europe/Berlin"))
        #expect(ids(directory().rows(matching: "-5")).contains("America/New_York"))
        #expect(ids(directory().rows(matching: "+5:30")) == ["Asia/Kolkata"])
    }

    @Test func noMatchIsEmpty() {
        #expect(directory().rows(matching: "zzzz-nowhere").isEmpty)
    }

    @Test func emptyQueryReturnsEverything() {
        #expect(directory().rows(matching: "   ").count == TimeZoneCatalog.entries.count)
    }
}

struct UnknownSelectionTests {
    @Test func uncataloguedIdentifierRendersAndIsListed() {
        let dir = directory(resolver: { _, _ in "Novosibirsk Time" })
        let row = dir.row(for: "Asia/Novosibirsk")
        #expect(row.name == "Novosibirsk Time")
        #expect(row.gmtLabel == "GMT+7")
        #expect(row.isInCatalog == false)
        let rows = dir.rows(including: "Asia/Novosibirsk")
        #expect(rows.count == TimeZoneCatalog.entries.count + 1)
        #expect(ids(rows).contains("Asia/Novosibirsk"))
        #expect(rows.map(\.offsetSeconds) == rows.map(\.offsetSeconds).sorted())
    }

    @Test func uncataloguedRowGetsIdentifierTailAsCity() {
        let dir = TimeZoneDirectory(locale: en, now: winter)
        #expect(dir.row(for: "Asia/Ho_Chi_Minh").cities == ["Ho Chi Minh"])
        #expect(dir.row(for: "Asia/Novosibirsk").cities == ["Novosibirsk"])
        #expect(dir.row(for: "Europe/Kiev").cities == ["Kiev"])
        // Distinguishable from the catalog's Indochina row, which has the same offset and name.
        let rows = dir.rows(including: "Asia/Ho_Chi_Minh")
        let indochina = rows.filter { $0.offsetSeconds == 7 * 3600 && $0.name == rows.first { $0.identifier == "Asia/Bangkok" }!.name }
        #expect(Set(indochina.map(\.citiesText)).count == indochina.count)
        #expect(ids(dir.rows(including: "Asia/Ho_Chi_Minh", matching: "ho chi minh")).contains("Asia/Ho_Chi_Minh"))
    }

    @Test func cataloguedSelectionAddsNoExtraRow() {
        #expect(directory().rows(including: "Europe/Berlin").count == TimeZoneCatalog.entries.count)
    }

    @Test func extraRowIsSearchable() {
        let dir = directory(resolver: { zone, _ in zone.identifier == "Asia/Novosibirsk" ? "Novosibirsk Time" : nil })
        #expect(ids(dir.rows(including: "Asia/Novosibirsk", matching: "novosib")) == ["Asia/Novosibirsk"])
    }

    @Test func uncataloguedWithNoNameFallsBackToIdentifierTail() {
        #expect(directory().row(for: "Asia/Novosibirsk").name == "Novosibirsk")
    }

    @Test func unresolvableIdentifierDoesNotCrash() {
        let row = directory().row(for: "Not/AZone")
        #expect(row.offsetSeconds == 0)
        #expect(row.name == "AZone")
    }
}

struct LocalizedNameTests {
    @Test func usesFoundationNameWhenUsable() {
        let dir = directory(resolver: { _, _ in "Московское время" })
        #expect(dir.row(for: "Europe/Moscow").name == "Московское время")
    }

    @Test func fallsBackToEnglishWhenNil() {
        #expect(directory(resolver: { _, _ in nil }).row(for: "Europe/Moscow").name == "Moscow Time")
    }

    @Test(arguments: ["GMT+03:00", "GMT-02:30", "GMT", "", "  "])
    func fallsBackToEnglishOnRawGMT(raw: String) {
        #expect(directory(resolver: { _, _ in raw }).row(for: "Europe/Moscow").name == "Moscow Time")
    }

    @Test(arguments: ["UTC", "GMT", "Etc/UTC", "Etc/GMT", "Etc/Universal", "Etc/Zulu", "Universal", "Zulu"])
    func utcAliasesReadUTCWithRealFoundationNames(identifier: String) {
        let row = TimeZoneDirectory(locale: en, now: winter).row(for: identifier)
        #expect(row.name == "UTC")
        #expect(row.cities.isEmpty)
        #expect(row.gmtLabel == "GMT+0")
    }

    @Test func nonGMTNamesStartingWithGMTLettersAreKept() {
        let dir = directory(resolver: { _, _ in "GMT Standard Time" })
        #expect(dir.row(for: "Europe/London").name == "GMT Standard Time")
    }

    @Test func resolverReceivesTheInjectedLocale() {
        let ru = Locale(identifier: "ru_RU")
        let dir = directory(locale: ru, resolver: { _, locale in locale.identifier })
        #expect(dir.row(for: "Europe/Moscow").name == "ru_RU")
    }

    @Test func foundationResolverGivesAUsableNameForEveryCatalogZone() {
        let dir = TimeZoneDirectory(locale: en, now: winter)
        for entry in TimeZoneCatalog.entries {
            let name = dir.row(for: entry.identifier).name
            #expect(!name.isEmpty)
            #expect(TimeZoneDirectory.usableName(name) != nil, "\(entry.identifier) -> \(name)")
        }
    }

    @Test func searchStillFindsTheEnglishNameWhenLocalizedDiffers() {
        let dir = directory(resolver: { zone, _ in zone.identifier == "Europe/Moscow" ? "Московское время" : nil })
        #expect(ids(dir.rows(matching: "moscow")) == ["Europe/Moscow"])
        #expect(ids(dir.rows(matching: "московское")) == ["Europe/Moscow"])
    }
}
