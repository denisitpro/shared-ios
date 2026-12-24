// swift-tools-version: 6.2
import PackageDescription

// Shared iOS building blocks for the owner's apps. No third-party dependencies.
// macOS is declared only so `swift test` can run on the Mac; the products are
// meant for iOS apps.
let package = Package(
    name: "SharedIOS",
    platforms: [.iOS("26.0"), .macOS("26.0")],
    products: [
        .library(name: "RegionDetection", targets: ["RegionDetection"]),
        .library(name: "BuildInfo", targets: ["BuildInfo"]),
        .library(name: "TimeZonePicker", targets: ["TimeZonePicker"]),
        .library(name: "L7Proxy", targets: ["L7Proxy"]),
        .library(name: "RegionalEndpoints", targets: ["RegionalEndpoints"]),
        .library(name: "BackupFolder", targets: ["BackupFolder"]),
        .library(name: "AppLock", targets: ["AppLock"]),
        .library(name: "RateHub", targets: ["RateHub"]),
        .library(name: "LanguagePicker", targets: ["LanguagePicker"]),
    ],
    targets: [
        .target(name: "TestSupport", path: "Tests/TestSupport"),
        .testTarget(name: "TestSupportTests", dependencies: ["TestSupport"], path: "Tests/TestSupportTests"),
        .target(name: "RegionDetection"),
        .testTarget(name: "RegionDetectionTests", dependencies: ["RegionDetection", "TestSupport"]),
        .target(name: "BuildInfo"),
        .testTarget(name: "BuildInfoTests", dependencies: ["BuildInfo"]),
        .target(name: "TimeZonePicker"),
        .testTarget(name: "TimeZonePickerTests", dependencies: ["TimeZonePicker"]),
        .target(name: "L7Proxy"),
        .testTarget(name: "L7ProxyTests", dependencies: ["L7Proxy"]),
        .target(name: "RegionalEndpoints", dependencies: ["RegionDetection", "L7Proxy"]),
        .testTarget(name: "RegionalEndpointsTests", dependencies: ["RegionalEndpoints", "RegionDetection", "L7Proxy"]),
        .target(name: "BackupFolder"),
        .testTarget(name: "BackupFolderTests", dependencies: ["BackupFolder", "TestSupport"]),
        .target(name: "AppLock"),
        .testTarget(name: "AppLockTests", dependencies: ["AppLock", "TestSupport"]),
        .target(name: "RateHub", dependencies: ["RegionalEndpoints"]),
        .testTarget(name: "RateHubTests", dependencies: ["RateHub", "RegionalEndpoints"]),
        .target(name: "LanguagePicker"),
        .testTarget(name: "LanguagePickerTests", dependencies: ["LanguagePicker"]),
    ],
    swiftLanguageModes: [.v6]
)
