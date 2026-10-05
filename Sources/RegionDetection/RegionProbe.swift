import Foundation

/// One HTTPS endpoint that can tell the device its public-IP country.
/// Apps may pass their own list to `RegionDetector`.
public struct RegionProbe: Sendable {
    /// Reported as `DetectedRegion.source`.
    public let name: String
    public let url: URL
    /// Extracts a country code from the response body; `nil` = not a country.
    public let parse: @Sendable (Data) -> String?

    public init(name: String, url: URL, parse: @escaping @Sendable (Data) -> String?) {
        self.name = name
        self.url = url
        self.parse = parse
    }

    /// Cloudflare's `/cdn-cgi/trace` (`loc=XX`). `XX` (unknown) and `T1` (Tor)
    /// are rejected.
    public static let cloudflareTrace = RegionProbe(
        name: "cloudflare",
        url: URL(string: "https://cloudflare.com/cdn-cgi/trace")!,
        parse: { parseCloudflareTrace(String(decoding: $0, as: UTF8.self)) }
    )

    /// `https://api.country.is/` JSON (`{"ip":"…","country":"SG"}`) — the
    /// fallback for networks where Cloudflare is blocked. HTTPS, so no ATS exception.
    public static let countryIs = RegionProbe(
        name: "country.is",
        url: URL(string: "https://api.country.is/")!,
        parse: parseCountryIs
    )

    public static let defaults: [RegionProbe] = [.cloudflareTrace, .countryIs]

    public static func parseCloudflareTrace(_ text: String) -> String? {
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1)
            guard parts.count == 2, parts[0] == "loc" else { continue }
            guard let code = DetectedRegion.normalizedCode(String(parts[1])), code != "XX", code != "T1" else { return nil }
            return code
        }
        return nil
    }

    public static func parseCountryIs(_ data: Data) -> String? {
        struct Payload: Decodable { let country: String? }
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data) else { return nil }
        return DetectedRegion.normalizedCode(payload.country)
    }
}
