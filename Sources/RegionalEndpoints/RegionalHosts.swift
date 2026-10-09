import Foundation
import RegionDetection

/// Which slot of the chain a host fills.
public enum RegionalHostRole: String, CaseIterable, Sendable, Hashable {
    /// Host close to (or reachable from) one country; only in the chain for that country.
    case regional
    /// The default host, tried first outside regions that have a regional host.
    case global
    /// Last resort, always at the tail of the chain.
    case reserve
}

/// The app's hosts. The package ships none: every URL comes from the app.
/// Any part may be absent; an absent host simply drops out of the chain.
public struct RegionalHostConfig: Sendable, Equatable {
    /// Regional host per ISO 3166-1 alpha-2 country code (keys are normalized to uppercase).
    public let regional: [String: URL]
    public let global: URL?
    public let reserve: URL?

    public init(regional: [String: URL] = [:], global: URL? = nil, reserve: URL? = nil) {
        var normalized: [String: URL] = [:]
        for (code, url) in regional {
            if let key = DetectedRegion.normalizedCode(code) { normalized[key] = url }
        }
        self.regional = normalized
        self.global = global
        self.reserve = reserve
    }

    /// The regional host for `region`'s country; `nil` when the region is unknown or has none.
    public func regionalHost(for region: DetectedRegion?) -> URL? {
        DetectedRegion.normalizedCode(region?.countryCode).flatMap { regional[$0] }
    }
}

/// Which host the Developer section pins first; the rest of the automatic chain
/// still follows as failover.
public enum RegionalHostMode: String, CaseIterable, Sendable {
    case auto, regional, global, reserve

    /// The role tried before the automatic chain; `nil` for `.auto`.
    public var pinnedRole: RegionalHostRole? {
        switch self {
        case .auto: nil
        case .regional: .regional
        case .global: .global
        case .reserve: .reserve
        }
    }
}

/// Per-role host overrides (the Developer section): an override replaces the
/// configured host of its role. A role without an override keeps the config's.
public struct RegionalHostOverrides: Sendable, Equatable {
    public var hosts: [RegionalHostRole: URL]

    public init(hosts: [RegionalHostRole: URL] = [:]) {
        self.hosts = hosts
    }
}

public enum RegionalHosts {
    /// Roles tried for `region`, in order. A country with a regional host in the
    /// config gets `[regional, global, reserve]`;
    /// any other country, or an undetected region, gets `[global, reserve]`.
    public static func orderedRoles(
        for region: DetectedRegion?,
        config: RegionalHostConfig
    ) -> [RegionalHostRole] {
        config.regionalHost(for: region) != nil ? [.regional, .global, .reserve] : [.global, .reserve]
    }

    /// The host in effect for `role`: the override, else the configured one.
    /// `nil` when neither exists.
    public static func host(
        for role: RegionalHostRole,
        region: DetectedRegion?,
        config: RegionalHostConfig,
        overrides: RegionalHostOverrides = .init()
    ) -> URL? {
        if let override = overrides.hosts[role] { return override }
        switch role {
        case .regional: return config.regionalHost(for: region)
        case .global: return config.global
        case .reserve: return config.reserve
        }
    }

    /// Automatic chain for `region`, overrides applied, absent hosts dropped,
    /// de-duplicated by host and port.
    public static func orderedHosts(
        for region: DetectedRegion?,
        config: RegionalHostConfig,
        overrides: RegionalHostOverrides = .init()
    ) -> [URL] {
        deduplicated(
            orderedRoles(for: region, config: config)
                .compactMap { host(for: $0, region: region, config: config, overrides: overrides) }
        )
    }

    /// The full chain for `mode`: the pinned role's host first (if it exists,
    /// even outside its automatic position), then the automatic order,
    /// de-duplicated by host and port.
    public static func chain(
        region: DetectedRegion?,
        config: RegionalHostConfig,
        mode: RegionalHostMode = .auto,
        overrides: RegionalHostOverrides = .init()
    ) -> [URL] {
        var urls: [URL] = []
        if let pinned = mode.pinnedRole,
           let url = host(for: pinned, region: region, config: config, overrides: overrides) {
            urls.append(url)
        }
        urls.append(contentsOf: orderedHosts(for: region, config: config, overrides: overrides))
        return deduplicated(urls)
    }

    /// One host's identity: lowercased host plus port when given.
    public static func hostKey(_ url: URL) -> String {
        guard let host = url.host?.lowercased() else { return url.absoluteString }
        return url.port.map { "\(host):\($0)" } ?? host
    }

    /// Rate-hub-compatible rule (the resolver default): "this host is the wrong
    /// place right now" for deploy placeholders and WAF answers (403/404),
    /// throttling (429) and server errors (5xx).
    public static func shouldFailover(statusCode: Int) -> Bool {
        switch statusCode {
        case 403, 404, 429: true
        case 500...599: true
        default: false
        }
    }

    /// Rule for an app API where 403 and 404 are legitimate business answers:
    /// only throttling (429) and server errors (5xx) fail over.
    public static func shouldFailoverOnServerError(statusCode: Int) -> Bool {
        statusCode == 429 || (500...599).contains(statusCode)
    }

    /// Default error rule: only "this host cannot be reached" fails over (and
    /// quarantines): timeout, refused connection, DNS failure, dropped or
    /// insecure connection, garbage response. Everything else (no internet,
    /// cancellation, non-URL errors) says nothing about the host, so it is
    /// rethrown at once: an offline phone must not quarantine every host.
    public static func shouldFailover(error: Error) -> Bool {
        guard let code = (error as? URLError)?.code else { return false }
        switch code {
        case .timedOut, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed,
             .networkConnectionLost, .secureConnectionFailed, .badServerResponse:
            return true
        default:
            return false
        }
    }

    private static func deduplicated(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        return urls.filter { seen.insert(hostKey($0)).inserted }
    }
}
