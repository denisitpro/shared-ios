import Foundation
import Testing
import RegionDetection
@testable import RegionalEndpoints

// Hosts are test fixtures only; the package ships none.
let regionalURL = URL(string: "https://regional.example")!
let globalURL = URL(string: "https://global.example")!
let reserveURL = URL(string: "https://reserve.example")!

let fullConfig = RegionalHostConfig(regional: ["ru": regionalURL], global: globalURL, reserve: reserveURL)

func region(_ code: String?) -> DetectedRegion {
    DetectedRegion(countryCode: code, checkedAt: Date(timeIntervalSince1970: 1_000), source: "test")
}

struct RegionalHostsTests {
    // MARK: Chain per region

    @Test func regionWithRegionalHostGetsRegionalGlobalReserve() {
        #expect(RegionalHosts.chain(region: region("RU"), config: fullConfig) == [regionalURL, globalURL, reserveURL])
    }

    @Test func otherRegionGetsGlobalReserve() {
        #expect(RegionalHosts.chain(region: region("SG"), config: fullConfig) == [globalURL, reserveURL])
    }

    @Test func undetectedRegionGetsGlobalReserve() {
        #expect(RegionalHosts.chain(region: nil, config: fullConfig) == [globalURL, reserveURL])
        #expect(RegionalHosts.chain(region: region(nil), config: fullConfig) == [globalURL, reserveURL])
    }

    @Test func countryCodesAreNormalized() {
        #expect(fullConfig.regional.keys.contains("RU"))
        #expect(RegionalHosts.chain(region: region("ru"), config: fullConfig) == [regionalURL, globalURL, reserveURL])
    }

    @Test func severalRegionalHostsPickTheRegionsOwn() {
        let br = URL(string: "https://br.example")!
        let config = RegionalHostConfig(regional: ["RU": regionalURL, "BR": br], global: globalURL)
        #expect(RegionalHosts.chain(region: region("BR"), config: config) == [br, globalURL])
        #expect(RegionalHosts.chain(region: region("RU"), config: config) == [regionalURL, globalURL])
    }

    @Test func absentHostsDropOutOfTheChain() {
        let noReserve = RegionalHostConfig(regional: ["RU": regionalURL], global: globalURL)
        #expect(RegionalHosts.chain(region: region("RU"), config: noReserve) == [regionalURL, globalURL])
        let globalOnly = RegionalHostConfig(global: globalURL)
        #expect(RegionalHosts.chain(region: region("RU"), config: globalOnly) == [globalURL])
        let noGlobal = RegionalHostConfig(regional: ["RU": regionalURL], reserve: reserveURL)
        #expect(RegionalHosts.chain(region: region("RU"), config: noGlobal) == [regionalURL, reserveURL])
        #expect(RegionalHosts.chain(region: region("SG"), config: noGlobal) == [reserveURL])
        #expect(RegionalHosts.chain(region: region("SG"), config: RegionalHostConfig()).isEmpty)
    }

    @Test func duplicateHostsAreDroppedByHostAndPort() {
        let config = RegionalHostConfig(global: URL(string: "https://Same.example")!,
                                        reserve: URL(string: "https://same.example")!)
        #expect(RegionalHosts.chain(region: nil, config: config).count == 1)
        let otherPort = RegionalHostConfig(global: URL(string: "https://same.example")!,
                                           reserve: URL(string: "https://same.example:8443")!)
        #expect(RegionalHosts.chain(region: nil, config: otherPort).count == 2)
    }

    // MARK: Host mode and overrides

    @Test func pinnedModeGoesFirstAndIsDeduplicated() {
        #expect(RegionalHosts.chain(region: region("SG"), config: fullConfig, mode: .reserve)
                == [reserveURL, globalURL])
        #expect(RegionalHosts.chain(region: region("SG"), config: fullConfig, mode: .global)
                == [globalURL, reserveURL])
        #expect(RegionalHosts.chain(region: region("RU"), config: fullConfig, mode: .regional)
                == [regionalURL, globalURL, reserveURL])
        #expect(RegionalHosts.chain(region: region("RU"), config: fullConfig, mode: .reserve)
                == [reserveURL, regionalURL, globalURL])
    }

    @Test func pinnedRegionalOutsideItsCountryDropsOutWithoutAnOverride() {
        #expect(RegionalHosts.chain(region: region("SG"), config: fullConfig, mode: .regional)
                == [globalURL, reserveURL])
    }

    @Test func overridesReplaceTheirRole() {
        let dev = URL(string: "https://dev.example")!
        let overrides = RegionalHostOverrides(hosts: [.global: dev])
        #expect(RegionalHosts.chain(region: region("RU"), config: fullConfig, overrides: overrides)
                == [regionalURL, dev, reserveURL])
    }

    @Test func overrideForAnAbsentRoleAddsIt() {
        let dev = URL(string: "https://dev.example")!
        let overrides = RegionalHostOverrides(hosts: [.reserve: dev])
        #expect(RegionalHosts.chain(region: nil, config: RegionalHostConfig(global: globalURL), overrides: overrides)
                == [globalURL, dev])
    }

    @Test func pinnedRegionalWithOverrideWorksOutsideItsCountry() {
        let dev = URL(string: "https://dev.example")!
        let overrides = RegionalHostOverrides(hosts: [.regional: dev])
        #expect(RegionalHosts.chain(region: region("SG"), config: fullConfig, mode: .regional, overrides: overrides)
                == [dev, globalURL, reserveURL])
    }

    @Test func modeRawValuesAreStable() {
        #expect(RegionalHostMode.allCases.map(\.rawValue) == ["auto", "regional", "global", "reserve"])
        #expect(RegionalHostMode.auto.pinnedRole == nil)
        #expect(RegionalHostMode.reserve.pinnedRole == .reserve)
    }

    // MARK: Failover status rule

    @Test func failoverStatuses() {
        for code in [403, 404, 429, 500, 502, 503, 599] {
            #expect(RegionalHosts.shouldFailover(statusCode: code), "\(code)")
        }
        for code in [200, 204, 301, 400, 401, 402, 405, 422, 600] {
            #expect(!RegionalHosts.shouldFailover(statusCode: code), "\(code)")
        }
    }
}
