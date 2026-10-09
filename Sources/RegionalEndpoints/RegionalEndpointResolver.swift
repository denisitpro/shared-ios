import Foundation
import RegionDetection

/// An attempt's answer, reduced to what failover needs.
public protocol RegionalEndpointResponse: Sendable {
    var statusCode: Int { get }
}

extension HTTPURLResponse: RegionalEndpointResponse {}

/// Walks the host chain, sticking to what works.
///
/// 1. Try the non-quarantined hosts in chain order.
/// 2. A transport error or a failover status (`shouldFailover`, default `RegionalHosts.shouldFailover`)
///    quarantines that host for `quarantineDuration` and moves on.
/// 3. When every host is quarantined, the quarantines are cleared and the chain
///    restarts from its head, so a total outage never leaves the app pinned to
///    a dead reserve.
///
/// One request per host per call. If every host fails with an HTTP status the
/// last such response is returned (the caller still honours its `Retry-After`);
/// if none answered at all the last transport error is thrown.
public actor RegionalEndpointResolver {
    public static let defaultQuarantineDuration: TimeInterval = 5 * 60

    private let chainProvider: @Sendable () async -> [URL]
    private let now: @Sendable () -> Date
    private let quarantineDuration: TimeInterval
    private let shouldFailover: @Sendable (Int) -> Bool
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
        shouldFailover: @escaping @Sendable (Int) -> Bool = RegionalHosts.shouldFailover(statusCode:),
        now: @escaping @Sendable () -> Date = { Date() },
        onFailure: @escaping @Sendable (URL, Error) -> Void = { _, _ in }
    ) {
        self.chainProvider = chain
        self.quarantineDuration = quarantineDuration
        self.shouldFailover = shouldFailover
        self.now = now
        self.onFailure = onFailure
    }

    /// The chain follows the SETTLED region (a request started while the launch
    /// probe runs waits for it instead of routing by the pre-probe value);
    /// `mode` and `overrides` are read per call.
    public init(
        detector: RegionDetector,
        config: RegionalHostConfig,
        mode: @escaping @Sendable () -> RegionalHostMode = { .auto },
        overrides: @escaping @Sendable () -> RegionalHostOverrides = { .init() },
        quarantineDuration: TimeInterval = RegionalEndpointResolver.defaultQuarantineDuration,
        shouldFailover: @escaping @Sendable (Int) -> Bool = RegionalHosts.shouldFailover(statusCode:),
        now: @escaping @Sendable () -> Date = { Date() },
        onFailure: @escaping @Sendable (URL, Error) -> Void = { _, _ in }
    ) {
        self.init(
            chain: {
                RegionalHosts.chain(region: await detector.settledRegion(), config: config,
                                    mode: mode(), overrides: overrides())
            },
            quarantineDuration: quarantineDuration, shouldFailover: shouldFailover, now: now, onFailure: onFailure
        )
    }

    public func send<Response: RegionalEndpointResponse>(
        _ attempt: @Sendable (URL) async throws -> Response
    ) async throws -> Response {
        let chain = await chainProvider()
        var candidates = chain.filter { !isQuarantined($0) }
        if candidates.isEmpty {
            quarantinedUntil.removeAll()
            candidates = chain
        }
        var lastResponse: Response?
        var lastError: Error?
        for base in candidates {
            do {
                let response = try await attempt(base)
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
                noteFailure(base)
                lastError = error
            }
        }
        activeBaseURL = nil
        if let lastResponse { return lastResponse }
        throw lastError ?? URLError(.cannotFindHost)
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
