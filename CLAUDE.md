# CLAUDE.md

Shared iOS Swift package (`SharedIOS`) for the owner's apps. Private repo `denisitpro/shared-ios`.

- Swift 6 language mode, strict concurrency. No third-party dependencies. iOS 26 + macOS 26 (macOS only for `swift test`).
- One `Package.swift`; one library product per module (`RegionDetection`, `BuildInfo`), each with its own
  Swift Testing test target (`import Testing`). A new module ships with tests.
- Network and system access is injectable (closures/protocols); tests never touch the network.
- App-specific things (hosts, copy strings, colours, accessibility ids) stay in the app and are injected.
- Releases are semver git tags (`X.Y.Z`); apps pin with `from:`. The owner tags.
- Apps adopt the package in their own repos and PRs, never from here.
- Verify: `swift build && swift test`, plus `xcodebuild -scheme <module> -destination 'generic/platform=iOS Simulator' build` for the views.
- Branches `<issue-number>-<short-description>`; Conventional Commits; PRs are merged by the owner.
