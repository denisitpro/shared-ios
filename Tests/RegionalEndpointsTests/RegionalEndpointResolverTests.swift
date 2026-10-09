import Foundation
import Synchronization
import Testing
import RegionDetection
@testable import RegionalEndpoints

struct StubResponse: RegionalEndpointResponse, Equatable {
    let statusCode: Int
    let host: String
}

/// Scripted attempts: per-host status or transport failure, call log.
final class Script: Sendable {
    enum Reply: Sendable { case status(Int), fail }
    private let replies: Mutex<[String: Reply]>
    private let calls = Mutex<[String]>([])

    init(_ replies: [String: Reply]) { self.replies = Mutex(replies) }

    var hosts: [String] { calls.withLock { $0 } }
    func clearCalls() { calls.withLock { $0.removeAll() } }
    func set(_ host: String, _ reply: Reply) { replies.withLock { $0[host] = reply } }

    var attempt: @Sendable (URL) async throws -> StubResponse {
        { [self] url in
            let host = url.host ?? ""
            calls.withLock { $0.append(host) }
            switch replies.withLock({ $0[host] }) {
            case .status(let code): return StubResponse(statusCode: code, host: host)
            case .fail, nil: throw URLError(.cannotConnectToHost)
            }
        }
    }
}

final class Clock: Sendable {
    private let value = Mutex(Date(timeIntervalSince1970: 1_000_000))
    var now: @Sendable () -> Date { { [self] in value.withLock { $0 } } }
    func advance(_ seconds: TimeInterval) { value.withLock { $0 = $0.addingTimeInterval(seconds) } }
}

private struct FixedStore: RegionStore {
    let region: DetectedRegion?
    func load() -> DetectedRegion? { region }
    func save(_ region: DetectedRegion) {}
}

private let chain3 = [regionalURL, globalURL, reserveURL]

struct RegionalEndpointResolverTests {
    private func resolver(_ clock: Clock, chain: [URL] = chain3) -> RegionalEndpointResolver {
        RegionalEndpointResolver(chain: { chain }, now: clock.now)
    }

    @Test func firstHealthyHostWinsAndBecomesActive() async throws {
        let script = Script(["regional.example": .status(200)])
        let resolver = resolver(Clock())
        let response = try await resolver.send(script.attempt)
        #expect(response.host == "regional.example")
        #expect(script.hosts == ["regional.example"])
        #expect(await resolver.activeBaseURL == regionalURL)
    }

    @Test func failoverStatusMovesToNextHostAndQuarantinesTheFailed() async throws {
        let script = Script(["regional.example": .status(503), "global.example": .status(200)])
        let resolver = resolver(Clock())
        let response = try await resolver.send(script.attempt)
        #expect(response.host == "global.example")
        #expect(script.hosts == ["regional.example", "global.example"])
        #expect(await resolver.isQuarantined(regionalURL))
        #expect(await resolver.activeBaseURL == globalURL)
    }

    @Test func transportErrorFailsOverAndReportsIt() async throws {
        let reported = Mutex<[String]>([])
        let script = Script(["regional.example": .fail, "global.example": .status(200)])
        let resolver = RegionalEndpointResolver(chain: { chain3 }, onFailure: { url, _ in
            reported.withLock { $0.append(url.host ?? "") }
        })
        _ = try await resolver.send(script.attempt)
        #expect(reported.withLock { $0 } == ["regional.example"])
        #expect(await resolver.isQuarantined(regionalURL))
    }

    @Test(arguments: [403, 404, 429, 500, 502])
    func everyFailoverStatusQuarantines(_ code: Int) async throws {
        let script = Script(["regional.example": .status(code), "global.example": .status(200)])
        let resolver = resolver(Clock())
        _ = try await resolver.send(script.attempt)
        #expect(await resolver.isQuarantined(regionalURL))
    }

    @Test func clientErrorIsReturnedWithoutFailover() async throws {
        let script = Script(["regional.example": .status(401), "global.example": .status(200)])
        let resolver = resolver(Clock())
        let response = try await resolver.send(script.attempt)
        #expect(response.statusCode == 401)
        #expect(script.hosts == ["regional.example"])
        #expect(!(await resolver.isQuarantined(regionalURL)))
    }

    // MARK: Injectable failover rule

    @Test(arguments: [403, 404])
    func serverErrorRuleReturnsBusinessAnswersWithoutFailover(_ code: Int) async throws {
        let script = Script(["regional.example": .status(code), "global.example": .status(200)])
        let resolver = RegionalEndpointResolver(chain: { chain3 },
                                                shouldFailover: RegionalHosts.shouldFailoverOnServerError(statusCode:))
        let response = try await resolver.send(script.attempt)
        #expect(response.statusCode == code)
        #expect(script.hosts == ["regional.example"])
        #expect(!(await resolver.isQuarantined(regionalURL)))
        #expect(await resolver.activeBaseURL == regionalURL)
    }

    @Test(arguments: [429, 500, 503])
    func serverErrorRuleStillFailsOverOnThrottlingAndServerErrors(_ code: Int) async throws {
        let script = Script(["regional.example": .status(code), "global.example": .status(200)])
        let resolver = RegionalEndpointResolver(chain: { chain3 },
                                                shouldFailover: RegionalHosts.shouldFailoverOnServerError(statusCode:))
        #expect(try await resolver.send(script.attempt).host == "global.example")
        #expect(await resolver.isQuarantined(regionalURL))
    }

    @Test func defaultRuleFailsOverOn403() async throws {
        let script = Script(["regional.example": .status(403), "global.example": .status(200)])
        let resolver = resolver(Clock())
        #expect(try await resolver.send(script.attempt).host == "global.example")
    }

    @Test func customRuleIsUsedByTheDetectorInitializer() async throws {
        let detector = RegionDetector(fetch: { _ in throw URLError(.notConnectedToInternet) },
                                      store: FixedStore(region: region("RU")))
        let script = Script(["regional.example": .status(404)])
        let resolver = RegionalEndpointResolver(detector: detector, config: fullConfig,
                                                shouldFailover: { _ in false })
        #expect(try await resolver.send(script.attempt).statusCode == 404)
        #expect(script.hosts == ["regional.example"])
    }

    @Test func ruleStatuses() {
        for code in [429, 500, 599] { #expect(RegionalHosts.shouldFailoverOnServerError(statusCode: code), "\(code)") }
        for code in [200, 301, 400, 401, 403, 404, 600] {
            #expect(!RegionalHosts.shouldFailoverOnServerError(statusCode: code), "\(code)")
        }
    }

    // MARK: Quarantine

    @Test func quarantinedHostIsSkippedOnTheNextCall() async throws {
        let script = Script(["regional.example": .status(500), "global.example": .status(200)])
        let resolver = resolver(Clock())
        _ = try await resolver.send(script.attempt)
        script.clearCalls()
        _ = try await resolver.send(script.attempt)
        #expect(script.hosts == ["global.example"])
    }

    @Test func quarantineExpiresAfterFiveMinutes() async throws {
        let clock = Clock()
        let script = Script(["regional.example": .status(500), "global.example": .status(200)])
        let resolver = resolver(clock)
        _ = try await resolver.send(script.attempt)

        clock.advance(RegionalEndpointResolver.defaultQuarantineDuration - 1)
        #expect(await resolver.isQuarantined(regionalURL))
        clock.advance(2)
        #expect(!(await resolver.isQuarantined(regionalURL)))

        script.set("regional.example", .status(200))
        script.clearCalls()
        let response = try await resolver.send(script.attempt)
        #expect(response.host == "regional.example")
        #expect(script.hosts == ["regional.example"])
    }

    @Test func customQuarantineDurationIsHonoured() async throws {
        let clock = Clock()
        let script = Script(["global.example": .status(500), "reserve.example": .status(200)])
        let resolver = RegionalEndpointResolver(chain: { [globalURL, reserveURL] },
                                                quarantineDuration: 10, now: clock.now)
        _ = try await resolver.send(script.attempt)
        clock.advance(11)
        #expect(!(await resolver.isQuarantined(globalURL)))
    }

    @Test func successClearsAHostsQuarantine() async throws {
        let script = Script(["regional.example": .status(500), "global.example": .status(200)])
        let resolver = resolver(Clock())
        _ = try await resolver.send(script.attempt)
        // Everything but regional fails, so the wrap-around reaches regional again.
        script.set("global.example", .status(500))
        script.set("reserve.example", .status(500))
        script.set("regional.example", .status(200))
        _ = try await resolver.send(script.attempt) // global 500 -> quarantined, reserve 500 -> quarantined
        // All three quarantined now; next call resets and walks from the head.
        script.clearCalls()
        let response = try await resolver.send(script.attempt)
        #expect(response.host == "regional.example")
        #expect(!(await resolver.isQuarantined(regionalURL)))
    }

    // MARK: Reset

    @Test func allQuarantinedClearsAndRestartsFromTheHead() async throws {
        let script = Script(["regional.example": .status(500), "global.example": .status(500),
                             "reserve.example": .status(500)])
        let resolver = resolver(Clock())
        let first = try await resolver.send(script.attempt)
        #expect(first.statusCode == 500)
        #expect(first.host == "reserve.example") // last failing response wins
        #expect(await resolver.activeBaseURL == nil)

        script.set("regional.example", .status(200))
        script.clearCalls()
        let second = try await resolver.send(script.attempt)
        #expect(second.host == "regional.example")
        #expect(script.hosts == ["regional.example"]) // chain restarted from its head
    }

    @Test func resetQuarantineForgetsVerdictsAndActiveHost() async throws {
        let script = Script(["regional.example": .status(500), "global.example": .status(200)])
        let resolver = resolver(Clock())
        _ = try await resolver.send(script.attempt)
        await resolver.resetQuarantine()
        #expect(!(await resolver.isQuarantined(regionalURL)))
        #expect(await resolver.activeBaseURL == nil)
        script.clearCalls()
        _ = try await resolver.send(script.attempt)
        #expect(script.hosts.first == "regional.example")
    }

    // MARK: Total failure

    @Test func allTransportErrorsThrowTheLastError() async throws {
        let script = Script([:])
        let resolver = resolver(Clock())
        await #expect(throws: URLError.self) { try await resolver.send(script.attempt) }
        #expect(script.hosts == ["regional.example", "global.example", "reserve.example"])
        #expect(await resolver.activeBaseURL == nil)
    }

    @Test func emptyChainThrowsCannotFindHost() async throws {
        let resolver = resolver(Clock(), chain: [])
        let script = Script([:])
        await #expect(throws: URLError.self) { try await resolver.send(script.attempt) }
        #expect(script.hosts.isEmpty)
    }

    @Test func mixedFailureReturnsTheLastHTTPResponseOverAnError() async throws {
        let script = Script(["regional.example": .status(429), "global.example": .fail, "reserve.example": .fail])
        let resolver = resolver(Clock())
        let response = try await resolver.send(script.attempt)
        #expect(response.statusCode == 429)
    }

    // MARK: Chain provider is read per call

    @Test func chainIsReadOnEveryCall() async throws {
        let current = Mutex<[URL]>([globalURL])
        let resolver = RegionalEndpointResolver(chain: { current.withLock { $0 } })
        let script = Script(["global.example": .status(200), "reserve.example": .status(200)])
        _ = try await resolver.send(script.attempt)
        current.withLock { $0 = [reserveURL] }
        let response = try await resolver.send(script.attempt)
        #expect(response.host == "reserve.example")
    }

    // MARK: Detector-backed chain

    @Test func detectorBackedResolverRoutesByTheSettledRegionAndLiveMode() async throws {
        let detector = RegionDetector(fetch: { _ in throw URLError(.notConnectedToInternet) },
                                      store: FixedStore(region: region("RU")))
        let mode = Mutex(RegionalHostMode.auto)
        let script = Script(["regional.example": .status(200), "reserve.example": .status(200)])
        let resolver = RegionalEndpointResolver(detector: detector, config: fullConfig, mode: { mode.withLock { $0 } })

        #expect(try await resolver.send(script.attempt).host == "regional.example")
        mode.withLock { $0 = .reserve }
        #expect(try await resolver.send(script.attempt).host == "reserve.example")
    }

    @Test func detectorBackedResolverUsesGlobalChainForOtherCountries() async throws {
        let detector = RegionDetector(fetch: { _ in throw URLError(.notConnectedToInternet) },
                                      store: FixedStore(region: region("SG")))
        let script = Script(["global.example": .status(200)])
        let resolver = RegionalEndpointResolver(detector: detector, config: fullConfig)
        #expect(try await resolver.send(script.attempt).host == "global.example")
        #expect(script.hosts == ["global.example"])
    }
}
