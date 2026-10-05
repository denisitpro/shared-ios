import Foundation

/// Where the last successful detection is persisted between launches.
public protocol RegionStore: Sendable {
    /// The stored region, or `nil` when absent or invalid.
    func load() -> DetectedRegion?
    func save(_ region: DetectedRegion)
}

/// `UserDefaults`-backed store. The value is validated on load: a corrupt or
/// hand-edited entry (code that is not two ASCII letters) reads as "missing".
public struct UserDefaultsRegionStore: RegionStore {
    private let suiteName: String?
    private let key: String

    /// - Parameter suiteName: `nil` = `.standard`.
    public init(suiteName: String? = nil, key: String = "regionDetection.lastDetected") {
        self.suiteName = suiteName
        self.key = key
    }

    private var defaults: UserDefaults { suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard }

    public func load() -> DetectedRegion? {
        guard let data = defaults.data(forKey: key),
              var region = try? JSONDecoder().decode(DetectedRegion.self, from: data),
              let code = DetectedRegion.normalizedCode(region.countryCode) else { return nil }
        region.countryCode = code
        region.errorDescription = nil
        return region
    }

    /// Only a region with a valid country code is stored.
    public func save(_ region: DetectedRegion) {
        guard DetectedRegion.normalizedCode(region.countryCode) != nil,
              let data = try? JSONEncoder().encode(region) else { return }
        defaults.set(data, forKey: key)
    }
}
