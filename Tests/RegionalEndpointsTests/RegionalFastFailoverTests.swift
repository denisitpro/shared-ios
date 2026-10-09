import Foundation
import Synchronization
import Testing
import RegionDetection
@testable import RegionalEndpoints

/// Attempts on a fake clock: a dead host "burns" exactly the timeout it was given, then times out, like a
/// request to a host that drops packets. `elapsed` is the fake time the caller waited.
private final class TimedScript: Sendable {
    enum Reply: Sendable {
        case status(Int)
        case dead
        case error(any Error & Sendable)
    }
    struct Call: Sendable, Equatable { let host: String; let timeout: TimeInterval }

    let clock: Clock
    private let start: Date
    private let replies: Mutex<[String: Reply]>
    private let log = Mutex<[Call]>([])

    init(_ clock: Clock, _ replies: [String: Reply]) {
        self.clock = clock
        self.start = clock.now()
        self.replies = Mutex(replies)
    }

    var calls: [Call] { log.withLock { $0 } }
    var hosts: [String] { calls.map(\.host) }
    var elapsed: TimeInterval { clock.now().timeIntervalSince(start) }
    func set(_ host: String, _ reply: Reply) { replies.withLock { $0[host] = reply } }

    var attempt: @Sendable (URL, TimeInterval) async throws -> StubResponse {
        { [self] url, timeout in
            let host = url.host ?? ""
            log.withLock { $0.append(Call(host: host, timeout: timeout)) }
            switch replies.withLock({ $0[host] }) {
            case .status(let code): return StubResponse(statusCode: code, host: host)
            case .error(let error): throw error
            case .dead, nil:
                clock.advance(timeout)
                throw URLError(.timedOut)
            }
        }
    }
}

private struct OtherError: Error {}

private struct FixedStore: RegionStore {
    let region: DetectedRegion?
    func load() -> DetectedRegion? { region }
    func save(_ region: DetectedRegion) {}
}

private final class Flag: Sendable {
    private let value = Mutex(false)
    func raise() { value.withLock { $0 = true } }
    var isRaised: Bool { value.withLock { $0 } }
}

/// Holds a fake probe open until `open()`.
private actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters.removeAll()
    }
}

private let chain3 = [regionalURL, globalURL, reserveURL]

struct RegionalFastFailoverTests {
    private func resolver(_ clock: Clock, chain: [URL] = chain3,
                          shouldFailoverOnError: @escaping @Sendable (Error) -> Bool = RegionalHosts.shouldFailover(error:))
        -> RegionalEndpointResolver {
        RegionalEndpointResolver(chain: { chain }, shouldFailoverOnError: shouldFailoverOnError, now: clock.now)
    }

    // MARK: Per-attempt timeout

    @Test func deadFirstHostCostsAtMostTheFailoverTimeoutThenNextHostAnswers() async throws {
        let clock = Clock()
        let script = TimedScript(clock, ["regional.example": .dead, "global.example": .status(200)])
        let response = try await resolver(clock).send(script.attempt)
        #expect(response.host == "global.example")
        #expect(script.elapsed == RegionalEndpointResolver.defaultFailoverAttemptTimeout)
        #expect(script.elapsed < 10) // never the 10 s request timeout
    }

    @Test func hostsWithAFallbackGetTheFailoverTimeoutAndTheLastGetsTheFinalOne() async throws {
        let clock = Clock()
        let script = TimedScript(clock, ["regional.example": .dead, "global.example": .dead, "reserve.example": .status(200)])
        _ = try await resolver(clock).send(script.attempt)
        #expect(script.calls == [
            .init(host: "regional.example", timeout: 3),
            .init(host: "global.example", timeout: 3),
            .init(host: "reserve.example", timeout: 10),
        ])
        #expect(script.elapsed == 6) // one failover timeout per dead host before the live one
    }

    @Test func aSingleCandidateGetsTheFinalTimeout() async throws {
        let clock = Clock()
        let script = TimedScript(clock, ["global.example": .status(200)])
        _ = try await resolver(clock, chain: [globalURL]).send(script.attempt)
        #expect(script.calls == [.init(host: "global.example", timeout: 10)])
    }

    @Test func timeoutsAreConfigurable() async throws {
        let clock = Clock()
        let script = TimedScript(clock, ["regional.example": .dead, "global.example": .status(200)])
        let resolver = RegionalEndpointResolver(chain: { [regionalURL, globalURL] },
                                                failoverAttemptTimeout: 1.5, finalAttemptTimeout: 20, now: clock.now)
        _ = try await resolver.send(script.attempt)
        #expect(script.calls == [.init(host: "regional.example", timeout: 1.5), .init(host: "global.example", timeout: 20)])
    }

    @Test func quarantinedHostIsSkippedOnTheSecondRequestWithNoDelay() async throws {
        let clock = Clock()
        let script = TimedScript(clock, ["regional.example": .dead, "global.example": .status(200)])
        let resolver = resolver(clock)
        _ = try await resolver.send(script.attempt)
        let before = script.elapsed
        let second = try await resolver.send(script.attempt)
        #expect(second.host == "global.example")
        #expect(script.elapsed == before) // zero fake time spent on the second request
        #expect(script.hosts == ["regional.example", "global.example", "global.example"])
    }

    @Test func legacySendStillWorksAndIgnoresTimeouts() async throws {
        let script = Script(["regional.example": .fail, "global.example": .status(200)])
        let response = try await resolver(Clock()).send(script.attempt)
        #expect(response.host == "global.example")
    }

    // MARK: Error classification

    @Test(arguments: [URLError.Code.notConnectedToInternet, .cancelled])
    func offlineOrCancelledIsRethrownAtOnceWithNoQuarantine(_ code: URLError.Code) async throws {
        let clock = Clock()
        let script = TimedScript(clock, ["regional.example": .error(URLError(code)), "global.example": .status(200)])
        let resolver = resolver(clock)
        await #expect(throws: URLError.self) { try await resolver.send(script.attempt) }
        #expect(script.hosts == ["regional.example"]) // no further host tried
        for url in chain3 { #expect(!(await resolver.isQuarantined(url))) }
    }

    @Test func nonURLErrorsAreRethrownAtOnceWithNoQuarantine() async throws {
        for error in [OtherError() as any Error & Sendable, CancellationError()] {
            let clock = Clock()
            let script = TimedScript(clock, ["regional.example": .error(error), "global.example": .status(200)])
            let resolver = resolver(clock)
            await #expect(throws: (any Error).self) { try await resolver.send(script.attempt) }
            #expect(script.hosts == ["regional.example"])
            #expect(!(await resolver.isQuarantined(regionalURL)))
        }
    }

    @Test(arguments: [URLError.Code.timedOut, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed,
                      .networkConnectionLost, .secureConnectionFailed, .badServerResponse])
    func hostUnreachableErrorsFailOverAndQuarantine(_ code: URLError.Code) async throws {
        let clock = Clock()
        let script = TimedScript(clock, ["regional.example": .error(URLError(code)), "global.example": .status(200)])
        let resolver = resolver(clock)
        #expect(try await resolver.send(script.attempt).host == "global.example")
        #expect(await resolver.isQuarantined(regionalURL))
    }

    @Test func errorRuleIsInjectable() async throws {
        let clock = Clock()
        let script = TimedScript(clock, ["regional.example": .error(OtherError()), "global.example": .status(200)])
        let resolver = resolver(clock, shouldFailoverOnError: { $0 is OtherError })
        #expect(try await resolver.send(script.attempt).host == "global.example")
        #expect(await resolver.isQuarantined(regionalURL))
    }

    @Test func errorRuleIsUsedByTheDetectorInitializerToo() async throws {
        let detector = RegionDetector(fetch: { _ in throw URLError(.notConnectedToInternet) },
                                      store: FixedStore(region: region("RU")))
        let script = TimedScript(Clock(), ["regional.example": .error(URLError(.notConnectedToInternet))])
        let resolver = RegionalEndpointResolver(detector: detector, config: fullConfig)
        await #expect(throws: URLError.self) { try await resolver.send(script.attempt) }
        #expect(script.hosts == ["regional.example"])
    }

    // MARK: Warm-up

    @Test func warmUpQuarantinesADeadHostSoTheFirstRequestSkipsIt() async throws {
        let clock = Clock()
        let probed = Mutex<[TimedScript.Call]>([])
        let resolver = resolver(clock)
        await resolver.warmUp { url, timeout in
            probed.withLock { $0.append(.init(host: url.host ?? "", timeout: timeout)) }
            return url.host != "regional.example"
        }
        #expect(Set(probed.withLock { $0.map(\.host) }) == ["regional.example", "global.example", "reserve.example"])
        #expect(probed.withLock { $0.allSatisfy { $0.timeout == 3 } }) // the failover timeout
        #expect(await resolver.isQuarantined(regionalURL))
        #expect(!(await resolver.isQuarantined(globalURL)))

        let script = TimedScript(clock, ["regional.example": .dead, "global.example": .status(200)])
        #expect(try await resolver.send(script.attempt).host == "global.example")
        #expect(script.hosts == ["global.example"])
        #expect(script.elapsed == 0)
    }

    @Test func warmUpLiftsTheQuarantineOfAHostThatAnswers() async throws {
        let clock = Clock()
        let script = TimedScript(clock, ["regional.example": .dead, "global.example": .status(200)])
        let resolver = resolver(clock)
        _ = try await resolver.send(script.attempt)
        #expect(await resolver.isQuarantined(regionalURL))
        await resolver.warmUp { _, _ in true }
        #expect(!(await resolver.isQuarantined(regionalURL)))
    }

    @Test func requestsAreNotBlockedWhileWarmUpRuns() async throws {
        let clock = Clock()
        let gate = Gate()
        let resolver = resolver(clock)
        let warm = Task { await resolver.warmUp { _, _ in await gate.wait(); return true } }
        let script = TimedScript(clock, ["regional.example": .status(200)])
        #expect(try await resolver.send(script.attempt).host == "regional.example") // returns while probes hang
        await gate.open()
        await warm.value
    }

    // MARK: Region wait

    /// A detector whose launch probe hangs until the gate opens; the stored region is `stored`.
    private func hangingDetector(stored: String?, answer: String, gate: Gate, entered: Flag) -> RegionDetector {
        RegionDetector(probes: [.cloudflareTrace], fetch: { _ in
            entered.raise()
            await gate.wait()
            return Data("loc=\(answer)\n".utf8)
        }, store: FixedStore(region: stored.map { region($0) }))
    }

    private func startProbe(_ detector: RegionDetector, entered: Flag) async -> Task<Void, Never> {
        let task = Task { _ = await detector.refresh() }
        while !entered.isRaised { await Task.yield() } // the probe is in flight
        return Task { await task.value }
    }

    @Test func regionWaitIsCappedAndUsesTheStoredRegionThenReEvaluates() async throws {
        let gate = Gate(), entered = Flag()
        let detector = hangingDetector(stored: "RU", answer: "SG", gate: gate, entered: entered)
        let probe = await startProbe(detector, entered: entered)
        let script = Script(["regional.example": .status(200), "global.example": .status(200)])
        let resolver = RegionalEndpointResolver(detector: detector, config: fullConfig, regionWait: 1, sleep: { _ in })

        // Probe still hanging: the wait elapses at once (fake sleep), the stored RU region builds the chain.
        #expect(try await resolver.send(script.attempt).host == "regional.example")

        // Probe settles on SG; the next request looks again and goes global.
        await gate.open()
        await probe.value
        script.clearCalls()
        #expect(try await resolver.send(script.attempt).host == "global.example")
        #expect(script.hosts == ["global.example"])
    }

    @Test func regionWaitWithNoStoredRegionBuildsTheGlobalFirstChain() async throws {
        let gate = Gate(), entered = Flag()
        let detector = hangingDetector(stored: nil, answer: "RU", gate: gate, entered: entered)
        let probe = await startProbe(detector, entered: entered)
        let script = Script(["regional.example": .status(200), "global.example": .status(200)])
        let resolver = RegionalEndpointResolver(detector: detector, config: fullConfig, regionWait: 1, sleep: { _ in })

        #expect(try await resolver.send(script.attempt).host == "global.example")

        await gate.open()
        await probe.value
        // RU settled: the regional host leads the chain again (global is not quarantined, it answered).
        script.clearCalls()
        #expect(try await resolver.send(script.attempt).host == "regional.example")
    }

    @Test func theWaitIsPassedToTheSleep() async throws {
        let gate = Gate(), entered = Flag()
        let detector = hangingDetector(stored: "RU", answer: "RU", gate: gate, entered: entered)
        let probe = await startProbe(detector, entered: entered)
        let waits = Mutex<[TimeInterval]>([])
        let resolver = RegionalEndpointResolver(detector: detector, config: fullConfig, regionWait: 0.25,
                                                sleep: { seconds in waits.withLock { $0.append(seconds) } })
        _ = try await resolver.send(Script(["regional.example": .status(200)]).attempt)
        #expect(waits.withLock { $0 } == [0.25])
        await gate.open()
        await probe.value
    }

    @Test func aSettledRegionWithinTheWaitIsUsed() async throws {
        let detector = RegionDetector(fetch: { _ in throw URLError(.notConnectedToInternet) },
                                      store: FixedStore(region: region("RU")))
        let resolver = RegionalEndpointResolver(detector: detector, config: fullConfig,
                                                sleep: { _ in try await Task.sleep(for: .seconds(30)) })
        let script = Script(["regional.example": .status(200)])
        #expect(try await resolver.send(script.attempt).host == "regional.example")
    }
}
