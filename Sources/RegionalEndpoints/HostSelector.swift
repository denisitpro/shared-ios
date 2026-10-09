import Foundation
import RegionDetection
import Synchronization

/// Answers one question: which path is alive. A path is any `Hashable` thing the app can send through: an API
/// base URL, a live proxy server, a mirror.
///
/// All paths lead to the same backend, so the selector knows nothing about retries, idempotency or the meaning of
/// a response. The app's ``FailoverPolicy`` decides what "dead" is, plus the timeouts and the quarantine period.
///
/// 1. `send(_:)` walks the non-quarantined candidates in order; the policy's verdict on each attempt is
///    `.alive` (make active, lift quarantine, return), `.dead` (quarantine, next) or `.inconclusive` (return,
///    nothing changes).
/// 2. When every candidate is quarantined the quarantines are cleared and the full list is used once, so a total
///    outage never leaves the app pinned to nothing.
/// 3. Latency is bounded: the attempt receives the timeout it must apply (`attemptTimeout`, or
///    `lastAttemptTimeout` for the last candidate). The selector never cancels an attempt itself.
public actor HostSelector<Host: Hashable & Sendable> {
    /// Health check of one path with the timeout to apply; e.g. GET `/health`.
    public typealias Probe = @Sendable (Host, TimeInterval) async -> PathVerdict

    private let policy: FailoverPolicy
    private let probe: Probe?
    private let candidatesProvider: @Sendable () async -> [Host]
    private let now: @Sendable () -> Date
    private let onFailure: @Sendable (Host, any Error) -> Void
    private var quarantinedUntil: [Host: Date] = [:]
    private var epoch = 0

    /// The path that last answered alive; `nil` after a total failure or a ``reset()``.
    public private(set) var active: Host?

    /// - Parameter candidates: read on every call, so a changed mode, override or region applies to the next one.
    /// - Parameter onFailure: called for each thrown error (logging hook), cancellation excluded.
    public init(
        policy: FailoverPolicy = FailoverPolicy(),
        probe: Probe? = nil,
        candidates: @escaping @Sendable () async -> [Host],
        now: @escaping @Sendable () -> Date = { Date() },
        onFailure: @escaping @Sendable (Host, any Error) -> Void = { _, _ in }
    ) {
        self.policy = policy
        self.probe = probe
        self.candidatesProvider = candidates
        self.now = now
        self.onFailure = onFailure
    }

    /// Region detection built in: candidates follow the SETTLED region (a call started while the launch probe runs
    /// waits for it instead of using the pre-probe value), but waits at most `regionWait`. When the probes have not
    /// finished by then, candidates are built from the last stored region (`detector.current`) or from no region,
    /// and the next call looks again. `nil` waits for the settled region without a cap.
    /// - Parameter sleep: injectable for tests; the default is `Task.sleep`.
    public init(
        policy: FailoverPolicy = FailoverPolicy(),
        probe: Probe? = nil,
        detector: RegionDetector,
        regionWait: TimeInterval? = 1,
        candidates: @escaping @Sendable (DetectedRegion?) -> [Host],
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
        now: @escaping @Sendable () -> Date = { Date() },
        onFailure: @escaping @Sendable (Host, any Error) -> Void = { _, _ in }
    ) {
        self.init(
            policy: policy, probe: probe,
            candidates: { candidates(await boundedRegion(detector, wait: regionWait, sleep: sleep)) },
            now: now, onFailure: onFailure
        )
    }

    /// Walks the candidates through `attempt`, which MUST apply the timeout it is given
    /// (`URLRequest.timeoutInterval`): the selector passes it and moves on when the policy says `.dead`.
    ///
    /// All dead: the last response is returned (the caller still honours its `Retry-After`), else the last error is
    /// thrown (no candidates: `URLError(.cannotFindHost)`). A thrown error the policy calls `.inconclusive` or
    /// `.alive` is rethrown at once. Task cancellation is rethrown and changes no state. A ``reset()`` during the
    /// walk drops the walk's verdicts.
    public func send<R: HostResponse>(
        _ attempt: @Sendable (Host, TimeInterval) async throws -> R
    ) async throws -> R {
        let startEpoch = epoch
        let list = await candidatesProvider()
        var candidates = list.filter { !isQuarantined($0) }
        if candidates.isEmpty {
            if startEpoch == epoch { quarantinedUntil.removeAll() }
            candidates = list
        }
        var lastResponse: R?
        var lastError: (any Error)?
        for (index, host) in candidates.enumerated() {
            let isLast = index == candidates.count - 1
            do {
                let response = try await attempt(host, isLast ? policy.lastAttemptTimeout : policy.attemptTimeout)
                let verdict = policy.response(response)
                if startEpoch == epoch { apply(verdict, to: host) }
                if verdict == .dead {
                    lastResponse = response
                    continue
                }
                return response
            } catch {
                if Task.isCancelled || error is CancellationError { throw error }
                onFailure(host, error)
                let verdict = policy.error(error)
                if startEpoch == epoch { apply(verdict, to: host) }
                guard verdict == .dead else { throw error }
                lastError = error
            }
        }
        if startEpoch == epoch { active = nil }
        if let lastResponse { return lastResponse }
        throw lastError ?? URLError(.cannotFindHost)
    }

    /// The path to use right now: the first non-quarantined candidate; when all are quarantined, the first
    /// candidate (nothing is cleared). `nil` without candidates.
    public func pick() async -> Host? {
        let list = await candidatesProvider()
        return list.first { !isQuarantined($0) } ?? list.first
    }

    /// Records an outcome the app observed outside `send` (e.g. a streaming connection that dropped).
    public func report(_ host: Host, _ verdict: PathVerdict) {
        apply(verdict, to: host)
    }

    /// Probes every candidate in parallel with the configured probe (each gets `attemptTimeout`): a dead one is
    /// quarantined, an alive one has its quarantine lifted. No-op without a probe. It never blocks `send`; the
    /// caller decides whether to await it (`Task { await selector.probeAll() }` to fire and forget).
    public func probeAll() async {
        guard let probe else { return }
        let startEpoch = epoch
        let list = await candidatesProvider()
        let timeout = policy.attemptTimeout
        let results = await withTaskGroup(of: (Host, PathVerdict).self) { group in
            for host in list { group.addTask { (host, await probe(host, timeout)) } }
            var collected: [(Host, PathVerdict)] = []
            for await result in group { collected.append(result) }
            return collected
        }
        if Task.isCancelled || startEpoch != epoch { return }
        for (host, verdict) in results { apply(verdict, to: host) }
    }

    /// Forgets every quarantine and the active path: after a re-detect (VPN toggled) or a mode / override change,
    /// old verdicts no longer apply. Verdicts of attempts started before the reset are ignored.
    public func reset() {
        quarantinedUntil.removeAll()
        active = nil
        epoch += 1
    }

    public func isQuarantined(_ host: Host) -> Bool {
        quarantinedUntil[host].map { now() < $0 } ?? false
    }

    private func apply(_ verdict: PathVerdict, to host: Host) {
        switch verdict {
        case .alive:
            active = host
            quarantinedUntil.removeValue(forKey: host)
        case .dead:
            quarantinedUntil[host] = now().addingTimeInterval(policy.quarantine)
            if active == host { active = nil }
        case .inconclusive:
            break
        }
    }
}

/// The settled region, or the last known one when the probes outlast `wait` (`nil` wait: no cap).
private func boundedRegion(
    _ detector: RegionDetector, wait: TimeInterval?, sleep: @escaping @Sendable (TimeInterval) async throws -> Void
) async -> DetectedRegion? {
    guard let wait else { return await detector.settledRegion() }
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
