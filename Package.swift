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
    ],
    targets: [
        .target(name: "RegionDetection"),
        .testTarget(name: "RegionDetectionTests", dependencies: ["RegionDetection"]),
        .target(name: "BuildInfo"),
        .testTarget(name: "BuildInfoTests", dependencies: ["BuildInfo"]),
    ],
    swiftLanguageModes: [.v6]
)
