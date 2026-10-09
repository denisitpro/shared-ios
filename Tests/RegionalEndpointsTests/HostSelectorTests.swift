import Foundation
import Synchronization
import Testing
import RegionDetection
@testable import RegionalEndpoints

struct StubResponse: HostResponse, Equatable {
    let statusCode: Int
    let host: String
}

final class Clock: Sendable {
    private let value = Mutex(Date(timeIntervalSince1970: 1_000_000))
    var now: @Sendable () -> Date { { [self] in value.withLock { $0 } } }
    func advance(_ seconds: TimeInterval) { value.withLock { $0 = $0.addingTimeInterval(seconds) } }
}

/// Scripted attempts on a fake clock: per-host status, a dead host that "burns" the timeout it was given and then
/// times out (like a host dropping packets), or a fixed error. Records every call with its timeout.
final class TimedScript: Sendable {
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

    convenience init(_ replies: [String: Reply]) { self.init(Clock(), replies) }

    init(_ clock: Clock, _ replies: [String: Reply]) {
        self.clock = clock
        self.start = clock.now()
        self.replies = Mutex(replies)
    }

    var calls: [Call] { log.withLock { $0 } }
    var hosts: [String] { calls.map(\.host) }
    var elapsed: TimeInterval { clock.now().timeIntervalSince(start) }
    func set(_ host: String, _ reply: Reply) { replies.withLock { $0[host] = reply } }
    func clearCalls() { log.withLock { $0.removeAll() } }

    var attempt: @Sendable (String, TimeInterval) async throws -> StubResponse {
        { [self] host, timeout in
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

struct OtherError: Error {}

private struct FixedStore: RegionStore {
    let region: DetectedRegion?
    func load() -> DetectedRegion? { region }
    func save(_ region: DetectedRegion) {}
}

final class Flag: Sendable {
    private let value = Mutex(false)
    func raise() { value.withLock { $0 = true } }
    var isRaised: Bool { value.withLock { $0 } }
}

/// Holds a fake probe or attempt open until `open()`.
actor Gate {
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

/// The notixy configuration: 429 and 5xx are dead, every other answer (403/404 included) is a business answer.
private let notixyPolicy = FailoverPolicy(
    response: { ($0.statusCode == 429 || (500...599).contains($0.statusCode)) ? .dead : .alive },
    attemptTimeout: 3, lastAttemptTimeout: 10
)

private let chain3 = ["regional.example", "global.example", "reserve.example"]

private func hostNames(_ region: DetectedRegion?, mode: RegionalHostMode = .auto) -> [String] {
    RegionalHosts.chain(region: region, config: fullConfig, mode: mode).compactMap(\.host)
}

struct HostSelectorTests {
    private func selector(_ clock: Clock, policy: FailoverPolicy = notixyPolicy,
                          chain: [String] = chain3) -> HostSelector<String> {
        HostSelector(policy: policy, candidates: { chain }, now: clock.now)
    }

    // MARK: Walk

    @Test func firstHealthyHostWinsAndBecomesActive() async throws {
        let script = TimedScript(["regional.example": .status(200)])
        let selector = selector(Clock())
        let response = try await selector.send(script.attempt)
        #expect(response.host == "regional.example")
        #expect(script.hosts == ["regional.example"])
        #expect(await selector.active == "regional.example")
    }

    @Test func deadVerdictQuarantinesAndMovesToTheNextHost() async throws {
        let script = TimedScript(["regional.example": .status(503), "global.example": .status(200)])
        let selector = selector(Clock())
        let response = try await selector.send(script.attempt)
        #expect(response.host == "global.example")
        #expect(script.hosts == ["regional.example", "global.example"])
        #expect(await selector.isQuarantined("regional.example"))
        #expect(await selector.active == "global.example")
    }

    @Test func transportErrorFailsOverAndIsReported() async throws {
        let reported = Mutex<[String]>([])
        let script = TimedScript(["regional.example": .error(URLError(.cannotConnectToHost)),
                                  "global.example": .status(200)])
        let selector = HostSelector<String>(candidates: { chain3 }, onFailure: { host, _ in
            reported.withLock { $0.append(host) }
        })
        _ = try await selector.send(script.attempt)
        #expect(reported.withLock { $0 } == ["regional.example"])
        #expect(await selector.isQuarantined("regional.example"))
    }

    @Test(arguments: [429, 500, 502])
    func appDefinedDeadStatusesQuarantine(_ code: Int) async throws {
        let script = TimedScript(["regional.example": .status(code), "global.example": .status(200)])
        let selector = selector(Clock())
        _ = try await selector.send(script.attempt)
        #expect(await selector.isQuarantined("regional.example"))
    }

    @Test(arguments: [401, 403, 404])
    func aliveStatusesAreReturnedWithoutFailover(_ code: Int) async throws {
        let script = TimedScript(["regional.example": .status(code), "global.example": .status(200)])
        let selector = selector(Clock())
        let response = try await selector.send(script.attempt)
        #expect(response.statusCode == code)
        #expect(script.hosts == ["regional.example"])
        #expect(!(await selector.isQuarantined("regional.example")))
        #expect(await selector.active == "regional.example")
    }

    @Test func theDefaultPolicyTreatsEveryResponseAsAlive() async throws {
        let script = TimedScript(["regional.example": .status(503), "global.example": .status(200)])
        let selector = HostSelector<String>(candidates: { chain3 })
        #expect(try await selector.send(script.attempt).statusCode == 503)
        #expect(script.hosts == ["regional.example"])
    }

    @Test func inconclusiveResponseIsReturnedAndChangesNothing() async throws {
        let policy = FailoverPolicy(response: { $0.statusCode == 407 ? .inconclusive : .alive })
        let script = TimedScript(["regional.example": .status(407), "global.example": .status(200)])
        let selector = selector(Clock(), policy: policy)
        #expect(try await selector.send(script.attempt).statusCode == 407)
        #expect(!(await selector.isQuarantined("regional.example")))
        #expect(await selector.active == nil)
    }

    @Test func inconclusiveResponseDoesNotLiftAQuarantine() async throws {
        let policy = FailoverPolicy(response: { $0.statusCode == 407 ? .inconclusive : .dead })
        let clock = Clock()
        let script = TimedScript(clock, ["regional.example": .status(500), "global.example": .status(407)])
        let selector = selector(clock, policy: policy)
        _ = try await selector.send(script.attempt)
        #expect(await selector.isQuarantined("regional.example"))
        #expect(await selector.active == nil)
    }

    // MARK: Quarantine

    @Test func quarantinedHostIsSkippedOnTheNextCall() async throws {
        let script = TimedScript(["regional.example": .status(500), "global.example": .status(200)])
        let selector = selector(Clock())
        _ = try await selector.send(script.attempt)
        script.clearCalls()
        _ = try await selector.send(script.attempt)
        #expect(script.hosts == ["global.example"])
    }

    @Test func quarantineExpiresAfterTheDefaultFiveMinutes() async throws {
        let clock = Clock()
        let script = TimedScript(clock, ["regional.example": .status(500), "global.example": .status(200)])
        let selector = selector(clock)
        _ = try await selector.send(script.attempt)

        clock.advance(300 - 1)
        #expect(await selector.isQuarantined("regional.example"))
        clock.advance(2)
        #expect(!(await selector.isQuarantined("regional.example")))

        script.set("regional.example", .status(200))
        script.clearCalls()
        #expect(try await selector.send(script.attempt).host == "regional.example")
        #expect(script.hosts == ["regional.example"])
    }

    @Test func quarantineDurationComesFromThePolicy() async throws {
        let clock = Clock()
        var policy = notixyPolicy
        policy.quarantine = 10
        let script = TimedScript(clock, ["global.example": .status(500), "reserve.example": .status(200)])
        let selector = selector(clock, policy: policy, chain: ["global.example", "reserve.example"])
        _ = try await selector.send(script.attempt)
        clock.advance(11)
        #expect(!(await selector.isQuarantined("global.example")))
    }

    @Test func successClearsAHostsQuarantine() async throws {
        let script = TimedScript(["regional.example": .status(500), "global.example": .status(200)])
        let selector = selector(Clock())
        _ = try await selector.send(script.attempt)
        script.set("global.example", .status(500))
        script.set("reserve.example", .status(500))
        script.set("regional.example", .status(200))
        _ = try await selector.send(script.attempt) // global and reserve quarantined; all three now
        script.clearCalls()
        #expect(try await selector.send(script.attempt).host == "regional.example")
        #expect(!(await selector.isQuarantined("regional.example")))
    }

    @Test func allQuarantinedClearsAndRestartsFromTheHead() async throws {
        let script = TimedScript(["regional.example": .status(500), "global.example": .status(500),
                                  "reserve.example": .status(500)])
        let selector = selector(Clock())
        let first = try await selector.send(script.attempt)
        #expect(first.statusCode == 500)
        #expect(first.host == "reserve.example") // last dead response wins
        #expect(await selector.active == nil)

        script.set("regional.example", .status(200))
        script.clearCalls()
        let second = try await selector.send(script.attempt)
        #expect(second.host == "regional.example")
        #expect(script.hosts == ["regional.example"]) // restarted from the head
    }

    // MARK: Timeouts

    @Test func deadFirstHostCostsAtMostTheAttemptTimeout() async throws {
        let clock = Clock()
        let script = TimedScript(clock, ["regional.example": .dead, "global.example": .status(200)])
        #expect(try await selector(clock).send(script.attempt).host == "global.example")
        #expect(script.elapsed == 3)
    }

    @Test func hostsWithAFallbackGetTheAttemptTimeoutAndTheLastGetsTheLastOne() async throws {
        let clock = Clock()
        let script = TimedScript(clock, ["regional.example": .dead, "global.example": .dead,
                                         "reserve.example": .status(200)])
        _ = try await selector(clock).send(script.attempt)
        #expect(script.calls == [
            .init(host: "regional.example", timeout: 3),
            .init(host: "global.example", timeout: 3),
            .init(host: "reserve.example", timeout: 10),
        ])
        #expect(script.elapsed == 6)
    }

    @Test func aSingleCandidateGetsTheLastAttemptTimeout() async throws {
        let clock = Clock()
        let script = TimedScript(clock, ["global.example": .status(200)])
        _ = try await selector(clock, chain: ["global.example"]).send(script.attempt)
        #expect(script.calls == [.init(host: "global.example", timeout: 10)])
    }

    @Test func timeoutsComeFromThePolicy() async throws {
        let clock = Clock()
        let policy = FailoverPolicy(attemptTimeout: 1.5, lastAttemptTimeout: 20)
        let script = TimedScript(clock, ["regional.example": .dead, "global.example": .status(200)])
        _ = try await selector(clock, policy: policy, chain: ["regional.example", "global.example"])
            .send(script.attempt)
        #expect(script.calls == [.init(host: "regional.example", timeout: 1.5),
                                 .init(host: "global.example", timeout: 20)])
    }

    @Test func quarantinedHostIsSkippedOnTheSecondRequestWithNoDelay() async throws {
        let clock = Clock()
        let script = TimedScript(clock, ["regional.example": .dead, "global.example": .status(200)])
        let selector = selector(clock)
        _ = try await selector.send(script.attempt)
        let before = script.elapsed
        #expect(try await selector.send(script.attempt).host == "global.example")
        #expect(script.elapsed == before)
    }

    // MARK: Error verdicts

    @Test(arguments: [URLError.Code.notConnectedToInternet, .cancelled])
    func offlineOrCancelledIsRethrownAtOnceWithNoQuarantine(_ code: URLError.Code) async throws {
        let script = TimedScript(["regional.example": .error(URLError(code)), "global.example": .status(200)])
        let selector = selector(Clock())
        await #expect(throws: URLError.self) { try await selector.send(script.attempt) }
        #expect(script.hosts == ["regional.example"])
        for host in chain3 { #expect(!(await selector.isQuarantined(host))) }
    }

    @Test func nonURLErrorsAreRethrownAtOnceWithNoQuarantine() async throws {
        for error in [OtherError() as any Error & Sendable, CancellationError()] {
            let script = TimedScript(["regional.example": .error(error), "global.example": .status(200)])
            let selector = selector(Clock())
            await #expect(throws: (any Error).self) { try await selector.send(script.attempt) }
            #expect(script.hosts == ["regional.example"])
            #expect(!(await selector.isQuarantined("regional.example")))
        }
    }

    @Test(arguments: [URLError.Code.timedOut, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed,
                      .networkConnectionLost, .secureConnectionFailed, .badServerResponse])
    func unreachableErrorsFailOverAndQuarantine(_ code: URLError.Code) async throws {
        let script = TimedScript(["regional.example": .error(URLError(code)), "global.example": .status(200)])
        let selector = selector(Clock())
        #expect(try await selector.send(script.attempt).host == "global.example")
        #expect(await selector.isQuarantined("regional.example"))
    }

    @Test func errorVerdictIsAppDefined() async throws {
        let policy = FailoverPolicy(error: { $0 is OtherError ? .dead : .inconclusive })
        let script = TimedScript(["regional.example": .error(OtherError()), "global.example": .status(200)])
        let selector = selector(Clock(), policy: policy)
        #expect(try await selector.send(script.attempt).host == "global.example")
        #expect(await selector.isQuarantined("regional.example"))
    }

    // MARK: Total failure

    @Test func allTransportErrorsThrowTheLastError() async throws {
        let script = TimedScript([:])
        let selector = selector(Clock())
        await #expect(throws: URLError.self) { try await selector.send(script.attempt) }
        #expect(script.hosts == chain3)
        #expect(await selector.active == nil)
    }

    @Test func emptyCandidatesThrowCannotFindHost() async throws {
        let selector = selector(Clock(), chain: [])
        let script = TimedScript([:])
        await #expect(throws: URLError.self) { try await selector.send(script.attempt) }
        #expect(script.hosts.isEmpty)
    }

    @Test func mixedFailureReturnsTheLastDeadResponseOverAnError() async throws {
        let script = TimedScript(["regional.example": .status(429), "global.example": .dead, "reserve.example": .dead])
        #expect(try await selector(Clock()).send(script.attempt).statusCode == 429)
    }

    @Test func candidatesAreReadOnEveryCall() async throws {
        let current = Mutex<[String]>(["global.example"])
        let selector = HostSelector<String>(candidates: { current.withLock { $0 } })
        let script = TimedScript(["global.example": .status(200), "reserve.example": .status(200)])
        _ = try await selector.send(script.attempt)
        current.withLock { $0 = ["reserve.example"] }
        #expect(try await selector.send(script.attempt).host == "reserve.example")
    }

    // MARK: Cancellation

    @Test func taskCancellationIsRethrownWithNoStateChange() async throws {
        let gate = Gate(), entered = Flag()
        let selector = selector(Clock())
        let task = Task {
            try await selector.send { (host: String, _: TimeInterval) -> StubResponse in
                entered.raise()
                await gate.wait()
                throw URLError(.timedOut) // would be "dead" if the task were not cancelled
            }
        }
        while !entered.isRaised { await Task.yield() }
        task.cancel()
        await gate.open()
        await #expect(throws: URLError.self) { try await task.value }
        for host in chain3 { #expect(!(await selector.isQuarantined(host))) }
        #expect(await selector.active == nil)
    }

    // MARK: pick / report / probe

    @Test func pickReturnsTheFirstNonQuarantinedCandidate() async throws {
        let selector = selector(Clock())
        #expect(await selector.pick() == "regional.example")
        await selector.report("regional.example", .dead)
        #expect(await selector.pick() == "global.example")
        await selector.report("global.example", .dead)
        await selector.report("reserve.example", .dead)
        #expect(await selector.pick() == "regional.example") // all quarantined: head of the list, nothing cleared
        #expect(await selector.isQuarantined("global.example"))
    }

    @Test func pickWithoutCandidatesIsNil() async {
        #expect(await selector(Clock(), chain: []).pick() == nil)
    }

    @Test func reportAppliesVerdicts() async {
        let selector = selector(Clock())
        await selector.report("global.example", .dead)
        #expect(await selector.isQuarantined("global.example"))
        await selector.report("global.example", .inconclusive)
        #expect(await selector.isQuarantined("global.example"))
        await selector.report("global.example", .alive)
        #expect(!(await selector.isQuarantined("global.example")))
        #expect(await selector.active == "global.example")
        await selector.report("global.example", .dead)
        #expect(await selector.active == nil)
    }

    @Test func probeAllQuarantinesDeadHostsAndSkipsThemOnTheFirstRequest() async throws {
        let clock = Clock()
        let probed = Mutex<[TimedScript.Call]>([])
        let selector = HostSelector<String>(
            policy: notixyPolicy,
            probe: { host, timeout in
                probed.withLock { $0.append(.init(host: host, timeout: timeout)) }
                return host == "regional.example" ? .dead : .alive
            },
            candidates: { chain3 }, now: clock.now
        )
        await selector.probeAll()
        #expect(Set(probed.withLock { $0.map(\.host) }) == Set(chain3))
        #expect(probed.withLock { $0.allSatisfy { $0.timeout == 3 } }) // the attempt timeout
        #expect(await selector.isQuarantined("regional.example"))
        #expect(!(await selector.isQuarantined("global.example")))

        let script = TimedScript(clock, ["regional.example": .dead, "global.example": .status(200)])
        #expect(try await selector.send(script.attempt).host == "global.example")
        #expect(script.hosts == ["global.example"])
        #expect(script.elapsed == 0)
    }

    @Test func probeAllLiftsTheQuarantineOfAHostThatAnswers() async throws {
        let script = TimedScript(["regional.example": .status(500), "global.example": .status(200)])
        let selector = HostSelector<String>(policy: notixyPolicy, probe: { _, _ in .alive }, candidates: { chain3 })
        _ = try await selector.send(script.attempt)
        #expect(await selector.isQuarantined("regional.example"))
        await selector.probeAll()
        #expect(!(await selector.isQuarantined("regional.example")))
    }

    @Test func probeAllIsANoOpWithoutAProbe() async {
        let selector = selector(Clock())
        await selector.report("global.example", .dead)
        await selector.probeAll()
        #expect(await selector.isQuarantined("global.example"))
        #expect(await selector.active == nil)
    }

    @Test func requestsAreNotBlockedWhileProbeAllRuns() async throws {
        let gate = Gate()
        let selector = HostSelector<String>(probe: { _, _ in await gate.wait(); return .alive }, candidates: { chain3 })
        let warm = Task { await selector.probeAll() }
        let script = TimedScript(["regional.example": .status(200)])
        #expect(try await selector.send(script.attempt).host == "regional.example")
        await gate.open()
        await warm.value
    }

    // MARK: reset and epoch

    @Test func resetForgetsVerdictsAndTheActiveHost() async throws {
        let script = TimedScript(["regional.example": .status(500), "global.example": .status(200)])
        let selector = selector(Clock())
        _ = try await selector.send(script.attempt)
        await selector.reset()
        #expect(!(await selector.isQuarantined("regional.example")))
        #expect(await selector.active == nil)
        script.clearCalls()
        _ = try await selector.send(script.attempt)
        #expect(script.hosts.first == "regional.example")
    }

    @Test func aDeadVerdictFromBeforeAResetIsIgnored() async throws {
        let selector = selector(Clock())
        let response = try await selector.send { (host: String, _: TimeInterval) -> StubResponse in
            await selector.reset() // e.g. the VPN toggled while this attempt was in flight
            return StubResponse(statusCode: host == "regional.example" ? 500 : 200, host: host)
        }
        #expect(response.host == "global.example")
        #expect(!(await selector.isQuarantined("regional.example")))
        #expect(await selector.active == nil) // the alive verdict of the stale walk is ignored too
    }

    @Test func aWalkStartedAfterTheResetCountsAgain() async throws {
        let selector = selector(Clock())
        await selector.reset()
        _ = try await selector.send(TimedScript(["regional.example": .status(500), "global.example": .status(200)]).attempt)
        #expect(await selector.isQuarantined("regional.example"))
        #expect(await selector.active == "global.example")
    }

    @Test func aProbeStartedBeforeAResetIsIgnored() async throws {
        let gate = Gate(), entered = Flag()
        let selector = HostSelector<String>(probe: { host, _ in
            entered.raise()
            await gate.wait()
            return .dead
        }, candidates: { ["global.example"] })
        let task = Task { await selector.probeAll() }
        while !entered.isRaised { await Task.yield() }
        await selector.reset()
        await gate.open()
        await task.value
        #expect(!(await selector.isQuarantined("global.example")))
    }

    // MARK: Detector-backed candidates

    @Test func detectorBackedSelectorRoutesBySettledRegionAndLiveMode() async throws {
        let detector = RegionDetector(fetch: { _ in throw URLError(.notConnectedToInternet) },
                                      store: FixedStore(region: region("RU")))
        let mode = Mutex(RegionalHostMode.auto)
        let script = TimedScript(["regional.example": .status(200), "reserve.example": .status(200)])
        let selector = HostSelector<String>(detector: detector, candidates: { region in
            RegionalHosts.chain(region: region, config: fullConfig, mode: mode.withLock { $0 }).compactMap(\.host)
        })
        #expect(try await selector.send(script.attempt).host == "regional.example")
        mode.withLock { $0 = .reserve }
        #expect(try await selector.send(script.attempt).host == "reserve.example")
    }

    @Test func detectorBackedSelectorUsesTheGlobalChainForOtherCountries() async throws {
        let detector = RegionDetector(fetch: { _ in throw URLError(.notConnectedToInternet) },
                                      store: FixedStore(region: region("SG")))
        let script = TimedScript(["global.example": .status(200)])
        let selector = HostSelector<String>(detector: detector, candidates: { hostNames($0) })
        #expect(try await selector.send(script.attempt).host == "global.example")
        #expect(script.hosts == ["global.example"])
    }

    // MARK: Region wait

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

    @Test func boundedRegionWaitUsesTheStoredRegionThenReEvaluates() async throws {
        let gate = Gate(), entered = Flag()
        let detector = hangingDetector(stored: "RU", answer: "SG", gate: gate, entered: entered)
        let probe = await startProbe(detector, entered: entered)
        let script = TimedScript(["regional.example": .status(200), "global.example": .status(200)])
        let selector = HostSelector<String>(detector: detector, regionWait: 1, candidates: { hostNames($0) },
                                            sleep: { _ in })

        // Probe still hanging: the fake sleep elapses at once, the stored RU region builds the list.
        #expect(try await selector.send(script.attempt).host == "regional.example")

        await gate.open()
        await probe.value
        script.clearCalls()
        #expect(try await selector.send(script.attempt).host == "global.example")
        #expect(script.hosts == ["global.example"])
    }

    @Test func boundedRegionWaitWithNoStoredRegionBuildsTheGlobalFirstList() async throws {
        let gate = Gate(), entered = Flag()
        let detector = hangingDetector(stored: nil, answer: "RU", gate: gate, entered: entered)
        let probe = await startProbe(detector, entered: entered)
        let script = TimedScript(["regional.example": .status(200), "global.example": .status(200)])
        let selector = HostSelector<String>(detector: detector, regionWait: 1, candidates: { hostNames($0) },
                                            sleep: { _ in })
        #expect(try await selector.send(script.attempt).host == "global.example")

        await gate.open()
        await probe.value
        script.clearCalls()
        #expect(try await selector.send(script.attempt).host == "regional.example")
    }

    @Test func theWaitIsPassedToTheSleep() async throws {
        let gate = Gate(), entered = Flag()
        let detector = hangingDetector(stored: "RU", answer: "RU", gate: gate, entered: entered)
        let probe = await startProbe(detector, entered: entered)
        let waits = Mutex<[TimeInterval]>([])
        let selector = HostSelector<String>(detector: detector, regionWait: 0.25, candidates: { hostNames($0) },
                                            sleep: { seconds in waits.withLock { $0.append(seconds) } })
        _ = try await selector.send(TimedScript(["regional.example": .status(200)]).attempt)
        #expect(waits.withLock { $0 } == [0.25])
        await gate.open()
        await probe.value
    }

    @Test func theDefaultRegionWaitIsOneSecond() async throws {
        let gate = Gate(), entered = Flag()
        let detector = hangingDetector(stored: "RU", answer: "RU", gate: gate, entered: entered)
        let probe = await startProbe(detector, entered: entered)
        let waits = Mutex<[TimeInterval]>([])
        let selector = HostSelector<String>(detector: detector, candidates: { hostNames($0) },
                                            sleep: { seconds in waits.withLock { $0.append(seconds) } })
        _ = try await selector.send(TimedScript(["regional.example": .status(200)]).attempt)
        #expect(waits.withLock { $0 } == [1])
        await gate.open()
        await probe.value
    }

    @Test func nilRegionWaitWaitsForTheSettledRegionWithoutACap() async throws {
        let gate = Gate(), entered = Flag()
        let detector = hangingDetector(stored: "RU", answer: "SG", gate: gate, entered: entered)
        let probe = await startProbe(detector, entered: entered)
        let slept = Flag()
        let script = TimedScript(["regional.example": .status(200), "global.example": .status(200)])
        let selector = HostSelector<String>(detector: detector, regionWait: nil, candidates: { hostNames($0) },
                                            sleep: { _ in slept.raise() })
        let send = Task { try await selector.send(script.attempt) }
        for _ in 0..<200 { await Task.yield() }
        #expect(script.hosts.isEmpty) // still waiting for the probe: no cap, no stored-region fallback
        await gate.open()
        await probe.value
        // Settled on SG, not the stored RU: the unbounded wait used the settled region.
        #expect(try await send.value.host == "global.example")
        #expect(!slept.isRaised)
    }

    @Test func aSettledRegionWithinTheWaitIsUsed() async throws {
        let detector = RegionDetector(fetch: { _ in throw URLError(.notConnectedToInternet) },
                                      store: FixedStore(region: region("RU")))
        let selector = HostSelector<String>(detector: detector, candidates: { hostNames($0) },
                                            sleep: { _ in try await Task.sleep(for: .seconds(30)) })
        #expect(try await selector.send(TimedScript(["regional.example": .status(200)]).attempt).host
                == "regional.example")
    }

    // MARK: Parity with the old RegionalEndpointResolver walk (notixy configuration)

    @Test func notixyConfigurationReproducesTheOldWalkOrder() async throws {
        // Old: shouldFailoverOnServerError (429, 5xx), failover 3 s, final 10 s, regionWait 1, default error rule.
        let detector = RegionDetector(fetch: { _ in throw URLError(.notConnectedToInternet) },
                                      store: FixedStore(region: region("RU")))
        let clock = Clock()
        let script = TimedScript(clock, ["regional.example": .status(503), "global.example": .error(URLError(.timedOut)),
                                         "reserve.example": .status(404)])
        let selector = HostSelector<String>(
            policy: notixyPolicy, detector: detector, regionWait: 1,
            candidates: { hostNames($0) }, now: clock.now
        )
        let response = try await selector.send(script.attempt)
        #expect(script.calls == [.init(host: "regional.example", timeout: 3), .init(host: "global.example", timeout: 3),
                                 .init(host: "reserve.example", timeout: 10)])
        #expect(response.statusCode == 404) // a business answer is returned, not failed over
        #expect(await selector.active == "reserve.example")
        for host in ["regional.example", "global.example"] { #expect(await selector.isQuarantined(host)) }
        #expect(!(await selector.isQuarantined("reserve.example")))

        script.clearCalls()
        _ = try await selector.send(script.attempt)
        #expect(script.hosts == ["reserve.example"]) // quarantined hosts skipped
    }
}
