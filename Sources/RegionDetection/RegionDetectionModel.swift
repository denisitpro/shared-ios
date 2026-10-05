import Foundation
import Observation

/// Main-actor state for UI over a `RegionDetector`.
@MainActor @Observable
public final class RegionDetectionModel {
    public private(set) var region: DetectedRegion?
    /// `true` while any detection started through this model is running.
    public var isDetecting: Bool { activeRuns > 0 }
    /// The last refresh's failure, `nil` after a success. A failed ↻ is therefore
    /// never indistinguishable from a successful one.
    public private(set) var lastError: String?

    private var activeRuns = 0
    private let detector: RegionDetector
    private let onRegionChange: (@MainActor (_ old: String?, _ new: String?) async -> Void)?
    private let onRedetectFinished: (@MainActor (DetectedRegion) async -> Void)?

    /// - Parameter onRegionChange: called when a refresh changed the country
    ///   (e.g. to drop host-health verdicts after a VPN toggle).
    /// - Parameter onRedetectFinished: called after EVERY `redetect()` (the ↻ button),
    ///   success or failure, even when the country is unchanged (VPN swapped within
    ///   one country). On failure the region carries `errorDescription`.
    ///   Not called for `detectOnLaunch()`.
    public init(
        detector: RegionDetector,
        onRegionChange: (@MainActor (_ old: String?, _ new: String?) async -> Void)? = nil,
        onRedetectFinished: (@MainActor (DetectedRegion) async -> Void)? = nil
    ) {
        self.detector = detector
        self.onRegionChange = onRegionChange
        self.onRedetectFinished = onRedetectFinished
    }

    /// Cheap: reads the detector's current value; never probes.
    public func load() async {
        apply(await detector.current)
    }

    /// Once per launch, honouring the detector's launch policy.
    public func detectOnLaunch() async {
        await run { await $0.refreshOnLaunch() }
    }

    /// The "detect again" button. Joins a probe already running instead of
    /// starting a second one.
    public func redetect() async {
        let result = await run { await $0.refresh() }
        await onRedetectFinished?(result)
    }

    public func countryName(in locale: Locale) -> String? {
        region?.localizedName(in: locale)
    }

    @discardableResult
    private func run(_ operation: (RegionDetector) async -> DetectedRegion) async -> DetectedRegion {
        activeRuns += 1
        defer { activeRuns -= 1 }
        let before = region?.countryCode
        let result = await operation(detector)
        apply(result)
        if before != result.countryCode, let onRegionChange {
            await onRegionChange(before, result.countryCode)
        }
        return result
    }

    private func apply(_ detected: DetectedRegion?) {
        region = detected
        lastError = detected?.errorDescription
    }
}
