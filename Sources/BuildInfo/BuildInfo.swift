import Foundation

/// Version facts of the running app: name, marketing version, build number and
/// git revision, shown as `Finsumo 1.8.0 (build 836) · 3c973eb-dirty`.
///
/// Version and build come from `CFBundleShortVersionString` / `CFBundleVersion`
/// (the truth about the installed artifact). The git revision has no Info.plist
/// key; the app generates it with `scripts/generate-git-revision.sh`.
public struct BuildInfo: Sendable, Equatable {
    public var appName: String
    public var marketingVersion: String
    public var buildNumber: String
    public var gitRevision: String

    public init(appName: String, marketingVersion: String, buildNumber: String, gitRevision: String) {
        self.appName = appName
        self.marketingVersion = marketingVersion
        self.buildNumber = buildNumber
        self.gitRevision = gitRevision
    }

    /// Reads the two Info.plist keys from `bundle`; a missing key shows as `?`.
    public init(appName: String, bundle: Bundle = .main, gitRevision: String) {
        self.init(appName: appName, infoDictionary: bundle.infoDictionary, gitRevision: gitRevision)
    }

    public init(appName: String, infoDictionary: [String: Any]?, gitRevision: String) {
        self.init(
            appName: appName,
            marketingVersion: infoDictionary?["CFBundleShortVersionString"] as? String ?? "?",
            buildNumber: infoDictionary?["CFBundleVersion"] as? String ?? "?",
            gitRevision: gitRevision
        )
    }

    /// `"<name> <version> (build <build>) · <revision>"`.
    public var displayString: String {
        Self.format(appName: appName, version: marketingVersion, build: buildNumber, revision: gitRevision)
    }

    /// Pure formatter, kept separate so the format is testable without a bundle.
    public static func format(appName: String, version: String, build: String, revision: String) -> String {
        "\(appName) \(version) (build \(build)) · \(revision)"
    }
}
