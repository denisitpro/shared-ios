import Foundation
import Testing
@testable import RegionDetection

struct ParserTests {
    @Test func cloudflareParsesLoc() {
        #expect(RegionProbe.parseCloudflareTrace(trace("SG")) == "SG")
        #expect(RegionProbe.parseCloudflareTrace("loc=ru\r\nip=1") == "RU")
    }

    @Test func cloudflareRejectsUnknownTorMalformedAndMissing() {
        #expect(RegionProbe.parseCloudflareTrace(trace("XX")) == nil)
        #expect(RegionProbe.parseCloudflareTrace(trace("T1")) == nil)
        #expect(RegionProbe.parseCloudflareTrace(trace("SGP")) == nil)
        #expect(RegionProbe.parseCloudflareTrace(trace("1A")) == nil)
        #expect(RegionProbe.parseCloudflareTrace("ip=1.2.3.4") == nil)
        #expect(RegionProbe.parseCloudflareTrace("") == nil)
    }

    @Test func countryIsParsesAndRejects() {
        #expect(RegionProbe.parseCountryIs(Data(countryIsJSON("sg").utf8)) == "SG")
        #expect(RegionProbe.parseCountryIs(Data(#"{"ip":"1"}"#.utf8)) == nil)
        #expect(RegionProbe.parseCountryIs(Data(#"{"country":"SGP"}"#.utf8)) == nil)
        #expect(RegionProbe.parseCountryIs(Data("not json".utf8)) == nil)
    }
}

struct DetectedRegionTests {
    @Test func localizedName() {
        let en = Locale(identifier: "en_US")
        #expect(region("SG").localizedName(in: en) == "Singapore")
        #expect(region(nil).localizedName(in: en) == nil)
    }

    @Test func ttl() {
        let r = region("SG", at: Date(timeIntervalSince1970: 1_000))
        #expect(!r.isStale(ttl: 100, now: Date(timeIntervalSince1970: 1_050)))
        #expect(r.isStale(ttl: 100, now: Date(timeIntervalSince1970: 1_100)))
        #expect(region(nil).isStale(ttl: 1_000_000, now: Date(timeIntervalSince1970: 1_001)))
    }
}

struct StoreTests {
    private func makeStore() -> (UserDefaultsRegionStore, String) {
        let suite = "shared-ios-test-\(UUID().uuidString)"
        return (UserDefaultsRegionStore(suiteName: suite, key: "r"), suite)
    }

    @Test func roundTrip() {
        let (store, suite) = makeStore()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        #expect(store.load() == nil)
        store.save(region("SG"))
        #expect(store.load()?.countryCode == "SG")
        #expect(store.load()?.checkedAt == Date(timeIntervalSince1970: 1_000))
    }

    @Test func invalidCodeIsNotSavedAndCorruptDataReadsAsMissing() {
        let (store, suite) = makeStore()
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        store.save(region("SGP"))
        store.save(region(nil))
        #expect(defaults.data(forKey: "r") == nil)
        defaults.set(Data(#"{"countryCode":"Singapore","checkedAt":0}"#.utf8), forKey: "r")
        #expect(store.load() == nil)
        defaults.set(Data("garbage".utf8), forKey: "r")
        #expect(store.load() == nil)
    }

    @Test func lowercaseStoredCodeIsNormalized() {
        let (store, suite) = makeStore()
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data(#"{"countryCode":"sg","checkedAt":10}"#.utf8), forKey: "r")
        #expect(store.load()?.countryCode == "SG")
    }
}

struct DetectorTests {
    private func detector(_ net: FakeNetwork, store: MemoryStore = MemoryStore(),
                          policy: RegionDetector.LaunchPolicy = .everyLaunch,
                          now: @escaping @Sendable () -> Date = { Date(timeIntervalSince1970: 5_000) }) -> RegionDetector {
        RegionDetector(fetch: net.fetch, store: store, launchPolicy: policy, now: now)
    }

    @Test func firstProbeWinsAndIsPersisted() async {
        let net = FakeNetwork([cfHost: .text(trace("SG")), isHost: .text(countryIsJSON("US"))])
        let store = MemoryStore()
        let result = await detector(net, store: store).refresh()
        #expect(result.countryCode == "SG")
        #expect(result.source == "cloudflare")
        #expect(result.errorDescription == nil)
        #expect(store.stored?.countryCode == "SG")
        #expect(net.hosts == [cfHost])
    }

    @Test func fallsBackWhenFirstProbeThrows() async {
        let net = FakeNetwork([cfHost: .fail, isHost: .text(countryIsJSON("RU"))])
        let result = await detector(net).refresh()
        #expect(result.countryCode == "RU")
        #expect(result.source == "country.is")
        #expect(net.hosts == [cfHost, isHost])
    }

    @Test func fallsBackWhenFirstProbeReturnsUnknownCountry() async {
        let net = FakeNetwork([cfHost: .text(trace("XX")), isHost: .text(countryIsJSON("TH"))])
        #expect(await detector(net).refresh().countryCode == "TH")
    }

    @Test func customProbeListIsUsed() async {
        let probe = RegionProbe(name: "mine", url: URL(string: "https://example.com/x")!, parse: { _ in "DE" })
        let net = FakeNetwork(["example.com": .text("anything")])
        let d = RegionDetector(probes: [probe], fetch: net.fetch, store: MemoryStore())
        let result = await d.refresh()
        #expect(result.countryCode == "DE")
        #expect(result.source == "mine")
    }

    @Test func totalFailureKeepsOldCountryReportsErrorAndDoesNotAdvanceChecked() async {
        let old = region("SG")
        let store = MemoryStore(old)
        let net = FakeNetwork([cfHost: .fail, isHost: .fail])
        let d = detector(net, store: store)
        let result = await d.refresh()
        #expect(result.countryCode == "SG")
        #expect(result.checkedAt == old.checkedAt)
        #expect(result.errorDescription?.contains("cloudflare") == true)
        #expect(result.errorDescription?.contains("country.is") == true)
        #expect(store.stored == old)
        #expect(await d.current?.errorDescription != nil)
        // A later success clears the error.
        net.set(cfHost, .text(trace("US")))
        let ok = await d.refresh()
        #expect(ok.countryCode == "US" && ok.errorDescription == nil)
    }

    @Test func failureWithNothingCachedHasNoCountry() async {
        let result = await detector(FakeNetwork([:])).refresh()
        #expect(result.countryCode == nil)
        #expect(result.errorDescription != nil)
        #expect(result.isStale(ttl: 1))
    }

    @Test func concurrentRefreshesShareOneProbe() async {
        let net = FakeNetwork([cfHost: .text(trace("SG"))], delay: .milliseconds(150))
        let d = detector(net)
        async let a = d.refresh()
        async let b = d.refresh()
        async let c = d.refreshOnLaunch()
        let results = await [a, b, c]
        #expect(net.callCount == 1)
        #expect(Set(results.map(\.countryCode)) == ["SG"])
    }

    @Test func settledRegionWaitsForTheInFlightProbe() async {
        let store = MemoryStore(region("RU"))
        let net = FakeNetwork([cfHost: .text(trace("SG"))], delay: .milliseconds(150))
        let d = detector(net, store: store)
        let probe = Task { await d.refresh() }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(await d.current?.countryCode == "RU")      // pre-probe value
        #expect(await d.settledRegion()?.countryCode == "SG") // waits
        _ = await probe.value
    }

    @Test func cancellingTheCallerDoesNotAbortTheSharedProbe() async {
        let net = FakeNetwork([cfHost: .text(trace("SG"))], delay: .milliseconds(100))
        let d = detector(net)
        let task = Task { await d.refresh() }
        try? await Task.sleep(for: .milliseconds(20))
        task.cancel()
        _ = await task.value
        #expect(await d.settledRegion()?.countryCode == "SG")
    }

    @Test func refreshIfMissingProbesOnlyWhenNothingKnown() async {
        let net = FakeNetwork([cfHost: .text(trace("SG"))])
        let known = detector(net, store: MemoryStore(region("RU")))
        #expect(await known.refreshIfMissing().countryCode == "RU")
        #expect(net.callCount == 0)
        let empty = detector(net)
        #expect(await empty.refreshIfMissing().countryCode == "SG")
        #expect(net.callCount == 1)
    }

    @Test func launchPolicyEveryLaunchAlwaysProbes() async {
        let net = FakeNetwork([cfHost: .text(trace("SG"))])
        let d = detector(net, store: MemoryStore(region("RU")), policy: .everyLaunch)
        #expect(await d.refreshOnLaunch().countryCode == "SG")
        #expect(net.callCount == 1)
    }

    @Test func launchPolicyWhenMissing() async {
        let net = FakeNetwork([cfHost: .text(trace("SG"))])
        let cached = detector(net, store: MemoryStore(region("RU")), policy: .whenMissing)
        #expect(await cached.refreshOnLaunch().countryCode == "RU")
        #expect(net.callCount == 0)
        #expect(await detector(net, policy: .whenMissing).refreshOnLaunch().countryCode == "SG")
    }

    @Test func launchPolicyWhenStaleHonoursTTL() async {
        let net = FakeNetwork([cfHost: .text(trace("SG"))])
        let stored = region("RU", at: Date(timeIntervalSince1970: 1_000))
        let fresh = detector(net, store: MemoryStore(stored), policy: .whenStale(10_000), now: { Date(timeIntervalSince1970: 5_000) })
        #expect(await fresh.refreshOnLaunch().countryCode == "RU")
        #expect(net.callCount == 0)
        let stale = detector(net, store: MemoryStore(stored), policy: .whenStale(100), now: { Date(timeIntervalSince1970: 5_000) })
        #expect(await stale.refreshOnLaunch().countryCode == "SG")
        #expect(net.callCount == 1)
    }

    @Test func updatesStreamDeliversFinishedRefreshes() async {
        let net = FakeNetwork([cfHost: .text(trace("SG"))])
        let d = detector(net)
        var iterator = d.updates.makeAsyncIterator()
        await d.refresh()
        let first = await iterator.next()
        #expect(first?.countryCode == "SG")
    }
}

@MainActor
struct ModelTests {
    private func model(_ net: FakeNetwork, store: MemoryStore = MemoryStore(),
                       onChange: (@MainActor (String?, String?) async -> Void)? = nil) -> RegionDetectionModel {
        RegionDetectionModel(detector: RegionDetector(fetch: net.fetch, store: store), onRegionChange: onChange)
    }

    @Test func failedRedetectSetsLastErrorAndSuccessClearsIt() async {
        let net = FakeNetwork([cfHost: .fail, isHost: .fail])
        let m = model(net, store: MemoryStore(region("SG")))
        await m.load()
        #expect(m.lastError == nil)
        await m.redetect()
        #expect(m.lastError != nil)
        #expect(m.region?.countryCode == "SG")
        #expect(!m.isDetecting)
        net.set(cfHost, .text(trace("SG")))
        await m.redetect()
        #expect(m.lastError == nil)
    }

    @Test func spinnerIsResetEvenWhenTheTaskIsCancelled() async {
        let net = FakeNetwork([cfHost: .text(trace("SG"))], delay: .milliseconds(200))
        let m = model(net)
        let task = Task { await m.redetect() }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(m.isDetecting)
        task.cancel()
        _ = await task.value
        #expect(!m.isDetecting)
    }

    @Test func launchAndManualRefreshOverlapShareOneProbe() async {
        let net = FakeNetwork([cfHost: .text(trace("SG"))], delay: .milliseconds(100))
        let m = model(net)
        async let launch: Void = m.detectOnLaunch()
        async let manual: Void = m.redetect()
        _ = await (launch, manual)
        #expect(net.callCount == 1)
        #expect(!m.isDetecting)
        #expect(m.region?.countryCode == "SG")
    }

    @Test func regionChangeCallbackFiresOnlyOnChange() async {
        let net = FakeNetwork([cfHost: .text(trace("SG"))])
        var changes: [String] = []
        let m = model(net, store: MemoryStore(region("RU"))) { old, new in changes.append("\(old ?? "-")>\(new ?? "-")") }
        await m.load()
        await m.redetect()
        await m.redetect()
        #expect(changes == ["RU>SG"])
    }

    @Test func countryNameUsesGivenLocale() async {
        let m = model(FakeNetwork([cfHost: .text(trace("SG"))]))
        await m.redetect()
        #expect(m.countryName(in: Locale(identifier: "en_US")) == "Singapore")
    }

    @Test func redetectFinishedFiresForSameCountryAndForFailure() async {
        let net = FakeNetwork([cfHost: .text(trace("SG"))])
        var finished: [DetectedRegion] = []
        var changes = 0
        let m = RegionDetectionModel(
            detector: RegionDetector(fetch: net.fetch, store: MemoryStore(region("SG"))),
            onRegionChange: { _, _ in changes += 1 },
            onRedetectFinished: { finished.append($0) }
        )
        await m.load()
        await m.redetect()                       // same country
        #expect(finished.count == 1 && finished[0].errorDescription == nil)
        #expect(changes == 0)
        net.set(cfHost, .fail); net.set(isHost, .fail)
        await m.redetect()                       // failure
        #expect(finished.count == 2 && finished[1].errorDescription != nil)
        await m.detectOnLaunch()                 // launch does not fire it
        #expect(finished.count == 2)
    }
}
