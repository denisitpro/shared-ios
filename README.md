# shared-ios

Private Swift package (`SharedIOS`) with building blocks shared by the owner's iOS apps.
No third-party dependencies. Swift 6 language mode, strict concurrency. iOS 26+
(macOS 26 is declared only so `swift test` runs on the Mac).

| Product | What it is |
|---|---|
| `RegionDetection` | Public-IP country detector + "Auto-detected region" footer view |
| `BuildInfo` | `Finsumo 1.8.0 (build 836) · 3c973eb-dirty` version string + tap-to-copy footer view |

## Adopting in an xcodegen app

The repo is private: Xcode (and CI) need GitHub access to `denisitpro/shared-ios` over SSH.

```yaml
# project.yml
packages:
  SharedIOS:
    url: git@github.com:denisitpro/shared-ios.git
    from: 0.1.0   # a semver tag of this repo

targets:
  MyApp:
    dependencies:
      - package: SharedIOS
        product: RegionDetection
      - package: SharedIOS
        product: BuildInfo
```

Then `xcodegen generate`. Versions are git tags (`0.1.0`, `0.2.0`, ...); apps pin with `from:`.

## RegionDetection

```swift
import RegionDetection

// Wire once (app-specific hosts and the RU host-order rule stay in the app).
let detector = RegionDetector(launchPolicy: .everyLaunch)   // or .whenMissing / .whenStale(ttl)
let model = RegionDetectionModel(detector: detector) { old, new in
    // country changed (VPN toggled): drop stale host-health verdicts here
}

// Launch:
Task { await model.detectOnLaunch() }

// Request code that picks a host by region: wait for an in-flight probe.
let region = await detector.settledRegion()     // not `current`, which may be pre-probe

// UI:
RegionFooter(
    model: model,
    copy: .init(
        regionText: { "Auto-detected region: \($0 ?? "n/a")" },
        redetectLabel: "Detect region again",
        detectingLabel: "Detecting region",
        failureText: "Couldn't refresh"
    ),
    identifiers: .init(label: "home-rate-region", redetectButton: "home-rate-region-redetect")
)
```

API:

- `DetectedRegion` (`Sendable`, `Codable`): `countryCode`, `checkedAt` (last *successful* detection), `source`,
  `errorDescription`, `localizedName(in:)`, `isStale(ttl:now:)`.
- `RegionProbe`: `.cloudflareTrace`, `.countryIs`, `RegionProbe.defaults`; apps may pass their own list
  (`name`, `url`, `parse`).
- `RegionStore` protocol, `UserDefaultsRegionStore(suiteName:key:)` (validates the 2-letter code on load).
- `actor RegionDetector(probes:fetch:store:launchPolicy:now:)`: `current`, `refresh()` (concurrent callers share one
  probe), `refreshIfMissing()`, `refreshOnLaunch()`, `settledRegion()`, `updates: AsyncStream<DetectedRegion>`.
  `fetch` is injectable (`RegionDetector.urlSessionFetch(session:timeout:)` by default), so tests never hit the network.
- `@MainActor @Observable RegionDetectionModel`: `region`, `isDetecting`, `lastError`, `load()`, `detectOnLaunch()`,
  `redetect()`, `countryName(in:)`. Callbacks: `onRegionChange(old, new)` only when the country changed;
  `onRedetectFinished(region)` after every `redetect()` (success or failure, same country included; not for launch),
  e.g. to reset host quarantine and health-check.
- `RegionFooter`: `Copy.regionText` is `@MainActor` (not `@Sendable`); wording, colours and accessibility identifiers come from the app.

A failed refresh keeps the last known country, sets `errorDescription` / `lastError`, and never advances `checkedAt`.

## BuildInfo

```swift
import BuildInfo

let info = BuildInfo(appName: "Finsumo", gitRevision: finsumoGitRevision)   // reads Info.plist keys
info.displayString   // "Finsumo 1.8.0 (build 836) · 3c973eb-dirty"

VersionFooter(info: info, copiedText: "Copied", accessibilityIdentifier: "more-version") {
    // called after 7 taps (secretTapCount) — e.g. enable developer mode
}
```

- `BuildInfo`: `appName`, `marketingVersion`, `buildNumber`, `gitRevision`, `init(appName:bundle:gitRevision:)`,
  `displayString`, pure `BuildInfo.format(appName:version:build:revision:)`.
- `VersionFooter`: centered secondary caption; tap copies the line and shows `copiedText` for 1.5 s;
  `onSecretTap` after `secretTapCount` taps (default 7).
- `TapCounter`: the tap-counting logic, usable on its own.

### Git revision (pre-build script)

The revision has no Info.plist key. Copy `scripts/generate-git-revision.sh` into the app repo and run it as a
pre-build script; it writes `public let <Symbol> = "<short sha>[-dirty]"`:

```yaml
preBuildScripts:
  - name: "Generate Build Version"
    script: |
      #!/bin/sh
      "${SRCROOT}/scripts/generate-git-revision.sh" "${SRCROOT}/MyApp/Generated/Version.swift" myAppGitRevision
    outputFiles:
      - $(SRCROOT)/MyApp/Generated/Version.swift
    basedOnDependencyAnalysis: false
```

Git-ignore the `Generated/` directory so the generated file never makes the tree "dirty".
(A script file inside the package is not run by SwiftPM; each app keeps its own copy.)

## Development

```sh
swift build
swift test
xcodebuild -scheme RegionDetection -destination 'generic/platform=iOS Simulator' build   # iOS compile check
```
