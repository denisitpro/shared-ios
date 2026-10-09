# shared-ios

Private Swift package (`SharedIOS`) with building blocks shared by the owner's iOS apps.
No third-party dependencies. Swift 6 language mode, strict concurrency. iOS 26+
(macOS 26 is declared only so `swift test` runs on the Mac).

| Product | What it is |
|---|---|
| `RegionDetection` | Public-IP country detector + "Auto-detected region" footer view |
| `BuildInfo` | `Finsumo 1.8.0 (build 836) · 3c973eb-dirty` version string + tap-to-copy footer view |
| `TimeZonePicker` | Settings row (`UTC+3`) + searchable time-zone picker, selection is an IANA identifier binding |
| `L7Proxy` | Client for the header-routed L7 reverse proxy (`lux-l7`): request routing, scope, redirect delegate. No UI |

| `RegionalEndpoints` | Region-based API host chain (regional / global / reserve) with failover and quarantine. Builds on `RegionDetection`. No UI, no hostnames |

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
      - package: SharedIOS
        product: TimeZonePicker
      - package: SharedIOS
        product: L7Proxy
      - package: SharedIOS
        product: RegionalEndpoints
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
  `onSecretTap` after `secretTapCount` taps (default 7); optional `textColor` (default `.secondary`) for apps with their own palette.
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

## TimeZonePicker

```swift
import TimeZonePicker

// The host owns the NavigationStack, the storage and the footnote.
@AppStorage("timeZoneID") private var timeZoneID = "UTC"   // any IANA identifier String Binding works

Section {
    TimeZoneSettingRow(
        selection: $timeZoneID,
        copy: .init(title: String(localized: "Time zone"),
                    picker: .init(title: String(localized: "Time Zone"), noResults: String(localized: "No results"))),
        identifiers: .init(row: "settings-timezone", picker: .init(list: "timezone-list", rowPrefix: "timezone-row")),
        locale: Locale(identifier: "ru"),   // default `.current`; drives localized zone names
        tint: .accentColor
    )
} footer: {
    // NOT part of the component: each app writes its own footnote.
    Text("Calculations always use UTC. [Learn more](https://example.com/utc)")
}
```

- `TimeZoneSettingRow(selection:copy:identifiers:locale:now:tint:)`: title, the zone's generic name (wraps) on the left,
  `UTC±N` in the tint colour (never wraps) and a chevron on the right. Tapping pushes `TimeZonePickerView`.
- `TimeZonePickerView(selection:copy:identifiers:locale:now:tint:)`: `.searchable` list sorted by the current,
  DST-aware offset (ties by name). Columns: tabular `GMT±N`, zone name, ` — cities` in secondary colour, checkmark.
  The selected row is scrolled into view on open; tapping a row sets `selection` and pops. Empty search shows
  `copy.noResults`. Search is case- and diacritic-insensitive over the offset (`+3`, `gmt+3`, `-5`), name, cities and
  hidden abbreviation aliases (`est`, `cet`; never displayed).
- `TimeZoneDirectory(locale:now:catalog:nameResolver:)`: the tested core. `row(for:)`, `rows(including:matching:)`.
  Both `locale` and `now` are injected; nothing reads the device locale, time zone or clock.
- `TimeZoneOffsetFormatter.gmt(seconds:)` / `.utc(seconds:)`: `GMT+3`, `UTC+5:30`, `UTC-2:30`, `GMT+0`.
- `TimeZoneCatalog.entries`: 30 curated zones (`UTC` is its own zone, no cities).

Rules worth knowing:

- Selection is an IANA identifier; the package stores nothing (no `UserDefaults`).
- Zone names use `TimeZone.localizedName(for: .generic, locale:)`, so a ru/es app gets localized names. When Foundation
  returns nil or a raw `GMT+03:00`-style string, the curated English name is used (identifier tail for zones outside the catalog).
- A selection that is not in the catalog (e.g. `Asia/Novosibirsk`) still renders correctly (generic name + offset) and
  appears as one extra row in the picker.
- The settings row is a `NavigationLink`, so it must sit inside a `NavigationStack`; in a `Form`/`List` the system
  draws the chevron.
- UTC aliases (`UTC`, `GMT`, `Etc/UTC`, `Zulu`, ...) are always named "UTC" with no cities. A non-catalog selection
  shows its identifier tail as its city (`Ho Chi Minh`, `Novosibirsk`), so it never looks like a duplicate catalog row.

## Versioning

Every release gets the package semver tag `X.Y.Z` (the only one SwiftPM resolves) plus a `<module>-X.Y.Z` tag
for each module that changed in it, on the same commit. A module's latest tag is the last package version where
it changed:

```sh
git tag -l 'buildinfo-*' --sort=-v:refname | head -1
```

| Module | Tag prefix |
|---|---|
| `TimeZonePicker` | `timezone` |
| `RegionDetection` | `region` |
| `BuildInfo` | `buildinfo` |
| `L7Proxy` | `l7proxy` |
| `RegionalEndpoints` | `regional` |

The current version of a module is its latest `<prefix>-*` tag (command above).

## Development

```sh
swift build
swift test
xcodebuild -scheme RegionDetection -destination 'generic/platform=iOS Simulator' build   # iOS compile check
```

## L7Proxy

Routes HTTP requests through the `lux-l7` header-mode proxy (protocol: `lux-l7` `docs/reference/protocol.md`):
the request goes to the proxy base with the same method, path, query and body, and the real upstream is named in
`X-L7-Target-Host`, `X-L7-Target-Scheme` and `X-L7-Proxy-Token`. No UI; no network in tests.

```swift
import L7Proxy

// The token comes from the app (never stored in this package).
let proxy = L7Proxy(baseURL: L7Proxy.defaultBaseURL, token: appBuiltInToken)!   // nil = invalid base URL
let routing = L7Routing(proxy: proxy, scope: .endpoints([customRPC]))           // or .allRequests

let session = routing.makeSession()                       // redirects of proxied requests stay on the proxy
let (data, _) = try await session.data(for: routing.apply(to: URLRequest(url: customRPC)))

// Or per task: routing.redirectDelegate(for: routedRequest) -> URLSessionTaskDelegate? (nil for a direct request)
```

- `L7Proxy(baseURL:token:)`: failable. The base must be `https`, host-only (path empty or `/`, no query or fragment);
  `baseURL` defaults to `L7Proxy.defaultBaseURL` (`https://lum-l7.sky-1.org`).
  **Token rule:** `token` is kept only when the base host equals the default host; for any other (user-supplied) base it is
  dropped, so the app's built-in token never reaches a third-party host. `route(_:)` rewrites the URL (path and query
  byte-for-byte), sets the three `X-L7-*` headers (token only when non-empty) and `cachePolicy = .reloadIgnoringLocalCacheData`.
- `L7Routing(proxy:scope:)`: `Scope.allRequests` (default) or `.endpoints(Set<URL>)` (exact original URL).
  `routes(url:)`, `apply(to:)` (routes only in-scope requests), `redirectDelegate(for:)`, `makeSession(configuration:)`,
  `shouldFailOverHTTP(statusCode:wasRouted:)` (proxied: any non-2xx fails over; direct: 5xx or 429).
- `L7RedirectDelegate`: re-routes an upstream 3xx `Location` through the proxy and keeps the target/token headers on a
  relative redirect; a redirect of a direct request passes through untouched, so it is safe as a session-wide delegate.

## RegionalEndpoints

Region-based API routing shared by the apps: which hosts to try, in what order, and what to do when one fails.
The package ships no hostnames; the app supplies them. Any host may be absent and simply drops out of the chain.

```swift
import RegionDetection
import RegionalEndpoints

let config = RegionalHostConfig(
    regional: ["RU": URL(string: "https://api-ru.example.com")!],   // per ISO country code, optional
    global: URL(string: "https://api.example.com")!,                // optional
    reserve: URL(string: "https://api-reserve.example.com")!        // optional
)

// Pure chain: RU -> [regional, global, reserve]; any other / undetected region -> [global, reserve].
let urls = RegionalHosts.chain(region: await detector.settledRegion(), config: config)

// Resolver: reads the SETTLED region, the dev host mode and the dev overrides on every call.
let resolver = RegionalEndpointResolver(
    detector: detector,
    config: config,
    mode: { storedMode },            // RegionalHostMode: .auto / .regional / .global / .reserve (dev pin)
    overrides: { storedOverrides },  // RegionalHostOverrides(hosts: [.global: devURL]) (dev section)
    shouldFailover: RegionalHosts.shouldFailoverOnServerError(statusCode:)   // app API; omit for rate-hub's 403/404 rule
)
let response = try await resolver.send { base, timeout in
    // returns a RegionalEndpointResponse; the timeout MUST be applied to the request
    try await myHTTPGet(base.appendingPathComponent("v1/thing"), timeout: timeout)
}
Task { await resolver.warmUp { base, timeout in await myHealthCheck(base, timeout: timeout) } }   // at launch
await resolver.resetQuarantine()   // after a re-detect (VPN toggled) or a mode / override change
```

- `RegionalHostRole`: `.regional`, `.global`, `.reserve`.
- `RegionalHostConfig(regional:global:reserve:)`: country codes are normalized to uppercase; `regionalHost(for:)`.
- `RegionalHostMode`: `.auto` (default) or a role pinned first (the rest of the chain still follows as failover);
  `pinnedRole`. A pinned role whose host does not exist (e.g. `.regional` outside a regional country) just drops out.
- `RegionalHostOverrides(hosts:)`: per-role URL replacing the configured host; also adds a role the config lacks.
- `RegionalHosts.chain(region:config:mode:overrides:)`, `orderedHosts`, `orderedRoles`, `host(for:...)`: pure and
  tested; the chain is de-duplicated by lowercased host plus port. `hostKey(_:)`.
- `RegionalHosts.shouldFailover(statusCode:)`: 403, 404, 429 and 5xx (rate-hub-compatible; the resolver default).
  `RegionalHosts.shouldFailoverOnServerError(statusCode:)`: 429 and 5xx only. Use it for an app API where 403 / 404
  are legitimate business answers (e.g. `not_subscribed`): failing over on them would hit every host and
  quarantine a healthy one. Pass it as `shouldFailover:` to either resolver initializer; any `@Sendable (Int) -> Bool`
  works. Statuses that do not fail over are returned to the caller.
- `actor RegionalEndpointResolver(chain:quarantineDuration:failoverAttemptTimeout:finalAttemptTimeout:shouldFailover:shouldFailoverOnError:now:onFailure:)`
  or `(detector:config:mode:overrides:regionWait:...)`: `send(_:)` walks the non-quarantined hosts in order; a
  host-unreachable error or failover status quarantines that host for `quarantineDuration` (default 5 min) and moves
  on; when every host is quarantined the quarantines are cleared and the chain restarts from its head. One request
  per host per call: if every host answered with a failover status the last response is returned, if none answered
  the last transport error is thrown (an empty chain throws `URLError(.cannotFindHost)`). `activeBaseURL` is the
  host that last answered; `isQuarantined(_:)`, `resetQuarantine()`.
- Per-attempt timeout: `send { base, timeout in ... }` hands the attempt the timeout it MUST apply
  (`URLRequest.timeoutInterval`; the resolver does not cancel the attempt itself). A host that still has a fallback
  after it gets `failoverAttemptTimeout` (default 3 s), the last candidate gets `finalAttemptTimeout` (default 10 s).
  The one-argument `send { base in ... }` stays and applies no timeout of its own.
- Error classification: `shouldFailoverOnError` (default `RegionalHosts.shouldFailover(error:)`) fails over and
  quarantines only on host-unreachable `URLError`s (`.timedOut`, `.cannotConnectToHost`, `.cannotFindHost`,
  `.dnsLookupFailed`, `.networkConnectionLost`, `.secureConnectionFailed`, `.badServerResponse`). Anything else
  (`.notConnectedToInternet`, `.cancelled`, `CancellationError`, non-URL errors) is rethrown immediately: nothing
  is quarantined and no further host is tried, so an offline phone does not poison the chain.
- `warmUp(check:)`: probes every chain host in parallel (`check(url, failoverTimeout) -> Bool`, e.g. a GET `/health`)
  and quarantines the ones that fail; a host that answers has its quarantine lifted. It does not block `send`; the
  app decides whether to await it (`Task { await resolver.warmUp { ... } }` at launch).
- `regionWait` (detector initializer, default 1 s): how long a request waits for the region probes (each up to 5 s).
  When they are not done in time the chain is built from the last stored region (`RegionStore`), or from no region
  (global first) when none is stored, and the next request looks again.

Latency budget (default timeouts, chain regional / global / reserve):

| Situation | Extra wait before the live host answers |
|---|---|
| First request after launch, regional host dead | one failover timeout per dead host before the live one (3 s for one, 6 s for two) |
| Same, after `warmUp` finished or after the first request (quarantine, 5 min) | none |
| Region probes still running | at most `regionWait` (1 s) |
| Phone offline | none: the error is rethrown at once, nothing is quarantined |
| Last candidate dead | `finalAttemptTimeout` (10 s), then the error |

For an app API use `shouldFailover: RegionalHosts.shouldFailoverOnServerError(statusCode:)` with the default
timeouts, apply the timeout given to the attempt, and call `warmUp` at launch.

- `RegionalEndpointResponse`: `statusCode`; `HTTPURLResponse` conforms, an app wraps its own response type.
