import Foundation

/// Resolves and caches the public-IP country.
///
/// - Probes run in order; the first that yields a country wins.
/// - Concurrent `refresh()` callers share ONE in-flight probe (no race between a
///   launch probe and a manual refresh, no older answer overwriting a newer one).
/// - A failed refresh keeps the last known country but reports `errorDescription`
///   and never touches `checkedAt` or the persisted value.
public actor RegionDetector {
    public typealias Fetch = @Sendable (URL) async throws -> Data

    /// What `refreshOnLaunch()` does.
    public enum LaunchPolicy: Sendable, Equatable {
        /// Always probe (a VPN may have changed since the last launch).
        case everyLaunch
        /// Probe only when nothing is cached.
        case whenMissing
        /// Probe when nothing is cached or the cached answer is at least this many seconds old.
        case whenStale(TimeInterval)
    }

    /// Short on purpose: a blocked or slow probe must never hold anything up for long.
    public static let defaultTimeout: TimeInterval = 5

    /// The last known region (starts from the store). Includes `errorDescription`
    /// after a failed refresh.
    public private(set) var current: DetectedRegion?

    private let probes: [RegionProbe]
    private let fetch: Fetch
    private let store: any RegionStore
    private let now: @Sendable () -> Date
    private let launchPolicy: LaunchPolicy
    private var inFlight: Task<DetectedRegion, Never>?
    private nonisolated let hub = UpdatesHub<DetectedRegion>()

    public init(
        probes: [RegionProbe] = RegionProbe.defaults,
        fetch: @escaping Fetch = RegionDetector.urlSessionFetch(),
        store: any RegionStore = UserDefaultsRegionStore(),
        launchPolicy: LaunchPolicy = .everyLaunch,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.probes = probes
        self.fetch = fetch
        self.store = store
        self.launchPolicy = launchPolicy
        self.now = now
        self.current = store.load()
    }

    /// Plain HTTPS GET, 200 only.
    public static func urlSessionFetch(session: URLSession = .shared, timeout: TimeInterval = defaultTimeout) -> Fetch {
        { url in
            var request = URLRequest(url: url)
            request.timeoutInterval = timeout
            let (data, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            return data
        }
    }

    /// Every finished refresh (successful or failed), for every subscriber.
    public nonisolated var updates: AsyncStream<DetectedRegion> { hub.makeStream() }

    /// Probes the network and stores the answer. Joins a probe already in flight.
    @discardableResult
    public func refresh() async -> DetectedRegion {
        if let inFlight { return await inFlight.value }
        let probes = probes, fetch = fetch
        let task = Task { () -> DetectedRegion in
            let outcome = await Self.probe(probes, fetch: fetch)
            return self.finish(outcome)
        }
        inFlight = task
        return await task.value
    }

    /// Only when nothing is known yet.
    @discardableResult
    public func refreshIfMissing() async -> DetectedRegion {
        if let current, current.countryCode != nil { return current }
        return await refresh()
    }

    /// The launch probe, per the `launchPolicy` given at init.
    @discardableResult
    public func refreshOnLaunch() async -> DetectedRegion {
        switch launchPolicy {
        case .everyLaunch:
            return await refresh()
        case .whenMissing:
            return await refreshIfMissing()
        case .whenStale(let ttl):
            if let current, !current.isStale(ttl: ttl, now: now()) { return current }
            return await refresh()
        }
    }

    /// The region once any in-flight probe has finished (bounded by the probe
    /// timeouts), unlike `current`, which may still be the pre-probe value.
    /// Request code that picks a host by region should read this, so requests
    /// started during the launch probe do not use a stale answer.
    public func settledRegion() async -> DetectedRegion? {
        if let inFlight { return await inFlight.value }
        return current
    }

    // MARK: - Internals

    private enum Outcome: Sendable {
        case success(code: String, source: String)
        case failure(String)
    }

    private static func probe(_ probes: [RegionProbe], fetch: Fetch) async -> Outcome {
        var failures: [String] = []
        for probe in probes {
            do {
                let data = try await fetch(probe.url)
                if let code = DetectedRegion.normalizedCode(probe.parse(data)) {
                    return .success(code: code, source: probe.name)
                }
                failures.append("\(probe.name): unrecognised response")
            } catch {
                failures.append("\(probe.name): \(error.localizedDescription)")
            }
        }
        let detail = failures.isEmpty ? "no probes configured" : failures.joined(separator: "; ")
        return .failure("Could not detect region (\(detail))")
    }

    private func finish(_ outcome: Outcome) -> DetectedRegion {
        let region: DetectedRegion
        switch outcome {
        case .success(let code, let source):
            region = DetectedRegion(countryCode: code, checkedAt: now(), source: source)
            store.save(region)
        case .failure(let message):
            region = DetectedRegion(
                countryCode: current?.countryCode,
                checkedAt: current?.checkedAt ?? .distantPast,
                source: current?.source,
                errorDescription: message
            )
        }
        current = region
        inFlight = nil
        hub.yield(region)
        return region
    }
}
