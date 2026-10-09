import Foundation
import RegionDetection
import Synchronization

/// An attempt's answer, reduced to what failover needs.
public protocol RegionalEndpointResponse: Sendable {
    var statusCode: Int { get }
}

extension HTTPURLResponse: RegionalEndpointResponse {}

/// Walks the host chain, sticking to what works.
///
/// 1. Try the non-quarantined hosts in chain order.
/// 2. A host-unreachable error (`shouldFailoverOnError`, default `RegionalHosts.shouldFailover(error:)`) or a
///    failover status (`shouldFailover`, default `RegionalHosts.shouldFailover(statusCode:)`) quarantines that
///    host for `quarantineDuration` and moves on. Any other error (offline, cancelled, ...) is rethrown at once:
///    it says nothing about the host, so nothing is quarantined and no further host is tried.
/// 3. When every host is quarantined, the quarantines are cleared and the chain
///    restarts from its head, so a total outage never leaves the app pinned to
///    a dead reserve.
///
/// Latency is bounded: the attempt closure of `send(_:)` receives the timeout it must apply
/// (`failoverAttemptTimeout` for a host that still has a fallback after it, `finalAttemptTimeout` for the last
/// candidate), so a dead host costs at most one short timeout, once per quarantine period.
///
/// One request per host per call. If every host fails with an HTTP status the
/// last such response is returned (the caller still honours its `Retry-After`);
/// if none answered at all the last transport error is thrown.
public actor RegionalEndpointResolver {
    public static let defaultQuarantineDuration: TimeInterval = 5 * 60
    /// Timeout for a host that still has a fallback after it.
    public static let defaultFailoverAttemptTimeout: TimeInterval = 3
    /// Timeout for the last candidate (nothing left to fall back to).
    public static let defaultFinalAttemptTimeout: TimeInterval = 10
    /// How long the detector-based chain waits for the region probes.
    public static let defaultRegionWait: TimeInterval = 1

    private let chainProvider: @Sendable () async -> [URL]
    private let now: @Sendable () -> Date
    private let quarantineDuration: TimeInterval
    private let failoverAttemptTimeout: TimeInterval
    private let finalAttemptTimeout: TimeInterval
    private let shouldFailover: @Sendable (Int) -> Bool
    private let shouldFailoverOnError: @Sendable (Error) -> Bool
    private let onFailure: @Sendable (URL, Error) -> Void
    private var quarantinedUntil: [String: Date] = [:]
    /// The host that last answered; `nil` after a total failure or a reset.
    public private(set) var activeBaseURL: URL?

    /// - Parameter chain: read on every `send`, so a changed mode, override or
    ///   region applies to the next request.
    /// - Parameter onFailure: called for each transport error (logging hook).
    public init(
        chain: @escaping @Sendable () async -> [URL],
        quarantineDuration: TimeInterval = RegionalEndpointResolver.defaultQuarantineDuration,
        failoverAttemptTimeout: TimeInterval = RegionalEndpointResolver.defaultFailoverAttemptTimeout,
        finalAttemptTimeout: TimeInterval = RegionalEndpointResolver.defaultFinalAttemptTimeout,
        shouldFailover: @escaping @Sendable (Int) -> Bool = RegionalHosts.shouldFailover(statusCode:),
        shouldFailoverOnError: @escaping @Sendable (Error) -> Bool = RegionalHosts.shouldFailover(error:),
        now: @escaping @Sendable () -> Date = { Date() },
        onFailure: @escaping @Sendable (URL, Error) -> Void = { _, _ in }
    ) {
        self.chainProvider = chain
        self.quarantineDuration = quarantineDuration
        self.failoverAttemptTimeout = failoverAttemptTimeout
        self.finalAttemptTimeout = finalAttemptTimeout
        self.shouldFailover = shouldFailover
        self.shouldFailoverOnError = shouldFailoverOnError
        self.now = now
        self.onFailure = onFailure
    }

    /// The chain follows the SETTLED region (a request started while the launch
    /// probe runs waits for it instead of routing by the pre-probe value), but
    /// waits at most `regionWait`: if the probes have not finished by then the
    /// chain is built from the last stored region (`detector.current`, loaded from
    /// the `RegionStore`) or, with none, from no region (global first), and the next
    /// request looks again. `mode` and `overrides` are read per call.
    /// - Parameter sleep: injectable for tests; the default is `Task.sleep`.
    public init(
        detector: RegionDetector,
        config: RegionalHostConfig,
        mode: @escaping @Sendable () -> RegionalHostMode = { .auto },
        overrides: @escaping @Sendable () -> RegionalHostOverrides = { .init() },
        regionWait: TimeInterval = RegionalEndpointResolver.defaultRegionWait,
        quarantineDuration: TimeInterval = RegionalEndpointResolver.defaultQuarantineDuration,
        failoverAttemptTimeout: TimeInterval = RegionalEndpointResolver.defaultFailoverAttemptTimeout,
        finalAttemptTimeout: TimeInterval = RegionalEndpointResolver.defaultFinalAttemptTimeout,
        shouldFailover: @escaping @Sendable (Int) -> Bool = RegionalHosts.shouldFailover(statusCode:),
        shouldFailoverOnError: @escaping @Sendable (Error) -> Bool = RegionalHosts.shouldFailover(error:),
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
        onFailure: @escaping @Sendable (URL, Error) -> Void = { _, _ in }
    ) {
        self.init(
            chain: {
                let region = await RegionalEndpointResolver.boundedRegion(detector, wait: regionWait, sleep: sleep)
                return RegionalHosts.chain(region: region, config: config, mode: mode(), overrides: overrides())
            },
            quarantineDuration: quarantineDuration,
            failoverAttemptTimeout: failoverAttemptTimeout, finalAttemptTimeout: finalAttemptTimeout,
            shouldFailover: shouldFailover, shouldFailoverOnError: shouldFailoverOnError,
            now: now, onFailure: onFailure
        )
    }

    /// The settled region, or the last known one when the probes outlast `wait`.
    private static func boundedRegion(
        _ detector: RegionDetector, wait: TimeInterval, sleep: @escaping @Sendable (TimeInterval) async throws -> Void
    ) async -> DetectedRegion? {
        enum Outcome: Sendable { case settled(DetectedRegion?), timedOut }
        let outcome: Outcome = await withCheckedContinuation { continuation in
            // Unstructured on purpose: a task group would wait for the very probes it is meant to cut short.
            let resolved = Mutex(false)
            @Sendable func finish(_ value: Outcome) {
                let first = resolved.withLock { done -> Bool in
                    defer { done = true }
                    return !done
                }
                if first { continuation.resume(returning: value) }
            }
            Task { finish(.settled(await detector.settledRegion())) }
            Task {
                try? await sleep(wait)
                finish(.timedOut)
            }
        }
        switch outcome {
        case .settled(let region): return region
        case .timedOut: return await detector.current
        }
    }

    /// The attempt must apply the timeout it is given (`URLRequest.timeoutInterval`): the resolver passes it and
    /// moves on when the attempt throws a host-unreachable error, it does not cancel the attempt itself.
    public func send<Response: RegionalEndpointResponse>(
        _ attempt: @Sendable (URL, TimeInterval) async throws -> Response
    ) async throws -> Response {
        let chain = await chainProvider()
        var candidates = chain.filter { !isQuarantined($0) }
        if candidates.isEmpty {
            quarantinedUntil.removeAll()
            candidates = chain
        }
        var lastResponse: Response?
        var lastError: Error?
        for (index, base) in candidates.enumerated() {
            let isLast = index == candidates.count - 1
            do {
                let response = try await attempt(base, isLast ? finalAttemptTimeout : failoverAttemptTimeout)
                if shouldFailover(response.statusCode) {
                    noteFailure(base)
                    lastResponse = response
                    continue
                }
                noteSuccess(base)
                return response
            } catch {
                if Task.isCancelled { throw error }
                onFailure(base, error)
                guard shouldFailoverOnError(error) else { throw error }
                noteFailure(base)
                lastError = error
            }
        }
        activeBaseURL = nil
        if let lastResponse { return lastResponse }
        throw lastError ?? URLError(.cannotFindHost)
    }

    /// For attempts that manage their own timeout: the same walk, ignoring the per-attempt timeout.
    public func send<Response: RegionalEndpointResponse>(
        _ attempt: @Sendable (URL) async throws -> Response
    ) async throws -> Response {
        try await send { base, _ in try await attempt(base) }
    }

    /// Probes every chain host in parallel (each `check` gets the failover timeout; e.g. GET /health) and
    /// quarantines the ones that do not answer, so the first real request skips them. A host that answers has its
    /// quarantine lifted. It never blocks `send` (the actor is free while the probes run); the caller decides
    /// whether to `await` it (`Task { await resolver.warmUp { ... } }` to fire and forget).
    public func warmUp(check: @escaping @Sendable (URL, TimeInterval) async -> Bool) async {
        let chain = await chainProvider()
        let timeout = failoverAttemptTimeout
        let results = await withTaskGroup(of: (URL, Bool).self) { group in
            for base in chain { group.addTask { (base, await check(base, timeout)) } }
            var collected: [(URL, Bool)] = []
            for await result in group { collected.append(result) }
            return collected
        }
        if Task.isCancelled { return }
        for (base, alive) in results {
            if alive {
                quarantinedUntil.removeValue(forKey: RegionalHosts.hostKey(base))
            } else {
                noteFailure(base)
            }
        }
    }

    /// Forget every quarantine: after a re-detect (VPN toggled) or a host mode /
    /// override change, old verdicts about hosts no longer apply.
    public func resetQuarantine() {
        quarantinedUntil.removeAll()
        activeBaseURL = nil
    }

    public func isQuarantined(_ base: URL) -> Bool {
        quarantinedUntil[RegionalHosts.hostKey(base)].map { now() < $0 } ?? false
    }

    private func noteFailure(_ base: URL) {
        let key = RegionalHosts.hostKey(base)
        quarantinedUntil[key] = now().addingTimeInterval(quarantineDuration)
        if activeBaseURL.map(RegionalHosts.hostKey) == key { activeBaseURL = nil }
    }

    private func noteSuccess(_ base: URL) {
        activeBaseURL = base
        quarantinedUntil.removeValue(forKey: RegionalHosts.hostKey(base))
    }
}
