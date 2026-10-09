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

| `RegionalEndpoints` | Generic path selector (API hosts, proxy servers) with built-in region detection and an app-defined `FailoverPolicy`, plus the regional / global / reserve host chain. Builds on `RegionDetection` and `L7Proxy`. No UI, no hostnames |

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
  `routes(url:)`, `apply(to:)` (routes only in-scope requests), `redirectDelegate(for:)`, `makeSession(configuration:)`.
- `L7Proxy.originHeader` (`X-L7-Proxy`, set by the proxy on its own error responses); `L7Proxy` is `Hashable` and
  `description` redacts the token. Failover among several proxies: `RegionalEndpoints` (`ProxySelector`).
- `L7RedirectDelegate`: re-routes an upstream 3xx `Location` through the proxy and keeps the target/token headers on a
  relative redirect; a redirect of a direct request passes through untouched, so it is safe as a session-wide delegate.

## RegionalEndpoints

One reusable path selector for any use: API hosts, live proxy servers, mirrors. It answers two questions: "is this
path alive" and "which path to use". All paths lead to one backend with one database, so there is no retry,
idempotency or business logic inside. **The app defines everything else** in a `FailoverPolicy`: which errors and
statuses mean "path dead", the timeouts and the quarantine. The package ships no hostnames and no status lists.

```swift
import RegionDetection
import RegionalEndpoints

let config = RegionalHostConfig(
    regional: ["RU": URL(string: "https://api-ru.example.com")!],   // per ISO country code, optional
    global: URL(string: "https://api.example.com")!,                // optional
    reserve: URL(string: "https://api-reserve.example.com")!        // optional
)

// The app's own rules (here: throttling and server errors mean "this host is down"; 403/404 are business answers).
let policy = FailoverPolicy(
    response: { ($0.statusCode == 429 || (500...599).contains($0.statusCode)) ? .dead : .alive },
    attemptTimeout: 3, lastAttemptTimeout: 10, quarantine: 300
)

// Region detection built in: candidates follow the SETTLED region (waits at most `regionWait`, default 1 s).
let selector = HostSelector<URL>(
    policy: policy,
    probe: { base, timeout in await myHealthCheck(base, timeout: timeout) },   // optional: .alive / .dead
    detector: detector,
    regionWait: 1,                                                             // nil = wait for the settled region
    candidates: { region in RegionalHosts.chain(region: region, config: config, mode: storedMode, overrides: storedOverrides) }
)
let response = try await selector.send { base, timeout in
    // returns a HostResponse (HTTPURLResponse conforms); the timeout MUST be applied to the request
    try await myHTTPGet(base.appendingPathComponent("v1/thing"), timeout: timeout)
}
Task { await selector.probeAll() }   // at launch: quarantines dead hosts before the first request
await selector.reset()               // after a re-detect (VPN toggled) or a mode / override change
```

- `HostSelector<Host: Hashable & Sendable>` (actor). Two initializers: `(policy:probe:candidates:now:onFailure:)` with
  `candidates: () async -> [Host]` (any use, no region), and `(policy:probe:detector:regionWait:candidates:sleep:now:onFailure:)`
  with `candidates: (DetectedRegion?) -> [Host]`. Candidates are read on every call, so a changed mode, override or
  region applies to the next one. The quarantine key is `Host` itself (for `URL` the full URL; give `URL` hosts a
  host-only form, as `RegionalHosts` chains already are).
- `send(_:)`: walks the non-quarantined candidates in order and asks the policy about each attempt. When every
  candidate is quarantined the quarantines are cleared and the full list is used once. One request per path per
  call. All dead: the last response is returned (the caller still honours its `Retry-After`), else the last error is
  thrown (no candidates: `URLError(.cannotFindHost)`). Task cancellation is rethrown and never changes state.
- Per-attempt timeout: the attempt MUST apply the timeout it is given (`URLRequest.timeoutInterval`); the selector
  does not cancel it. `attemptTimeout` (default 3 s) for a path with a fallback after it, `lastAttemptTimeout`
  (default 10 s) for the last candidate.
- `FailoverPolicy(response:error:attemptTimeout:lastAttemptTimeout:quarantine:)`: `response` and `error` return a
  `PathVerdict`. `.alive`: make the path active, lift its quarantine, return the result (a thrown error with this
  verdict is rethrown). `.dead`: quarantine it for `quarantine` (default 5 min) and try the next. `.inconclusive`:
  return the result or rethrow the error to the caller, no state change. Defaults: every response `.alive`, every
  error `FailoverPolicy.unreachable`.
- `FailoverPolicy.unreachable(_:)`: `.dead` for host-unreachable `URLError`s (`.timedOut`, `.cannotConnectToHost`,
  `.cannotFindHost`, `.dnsLookupFailed`, `.networkConnectionLost`, `.secureConnectionFailed`, `.badServerResponse`);
  `.inconclusive` for everything else (`.notConnectedToInternet`, `.cancelled`, `CancellationError`, non-URL errors),
  so an offline phone does not poison the list.
- `HostResponse`: `statusCode` and `value(forHTTPHeaderField:)` (default `nil`); `HTTPURLResponse` conforms with its
  real header lookup, an app wraps its own response type.
- `active` (the path that last answered `.alive`), `pick()` (first non-quarantined candidate; all quarantined: the
  head of the list, nothing cleared), `report(_:_:)` (apply a verdict the app observed outside `send`),
  `probeAll()` (configured probe on every candidate in parallel with `attemptTimeout`; no-op without a probe; never
  blocks `send`), `reset()`, `isQuarantined(_:)`.
- `reset()` bumps an epoch: verdicts from `send` / `probeAll` calls started before the reset are ignored, so a stale
  attempt cannot re-quarantine a path after the app declared the old verdicts void.

Live proxy servers:

```swift
let selector = ProxySelector(                       // typealias for HostSelector<L7Proxy>
    policy: .l7Proxy,
    probe: ProxySelector.healthzProbe(session: session),   // GET /healthz on the proxy, 2xx = alive
    candidates: { [proxyA, proxyB] }
)
```

- `FailoverPolicy.l7Proxy` is the only preset (proxy semantics belong to `L7Proxy`): a transport error is judged by
  `unreachable`; a proxy-generated answer (`X-L7-Proxy: 1`) with 429 / 502 / 504 is `.dead`, with 401 / 403 / 407
  `.inconclusive`; everything else (an upstream's own errors carry no marker) is `.alive`.
- `L7Proxy` is `Hashable` and its `description` redacts the token.

Host chain (pure, tested, unchanged):

- `RegionalHostRole`: `.regional`, `.global`, `.reserve`.
- `RegionalHostConfig(regional:global:reserve:)`: country codes are normalized to uppercase; `regionalHost(for:)`.
- `RegionalHostMode`: `.auto` (default) or a role pinned first (the rest of the chain still follows as failover);
  `pinnedRole`. A pinned role whose host does not exist (e.g. `.regional` outside a regional country) just drops out.
- `RegionalHostOverrides(hosts:)`: per-role URL replacing the configured host; also adds a role the config lacks.
- `RegionalHosts.chain(region:config:mode:overrides:)`, `orderedHosts`, `orderedRoles`, `host(for:...)`: RU ->
  `[regional, global, reserve]`; any other or undetected region -> `[global, reserve]`; de-duplicated by lowercased
  host plus port. `hostKey(_:)`.

Latency budget (default timeouts, list regional / global / reserve):

| Situation | Extra wait before the live host answers |
|---|---|
| First request after launch, regional host dead | one `attemptTimeout` per dead host before the live one (3 s for one, 6 s for two) |
| Same, after `probeAll` finished or after the first request (quarantine, 5 min) | none |
| Region probes still running | at most `regionWait` (1 s) |
| Phone offline | none: the error is rethrown at once, nothing is quarantined |
| Last candidate dead | `lastAttemptTimeout` (10 s), then the error |

Migrating from `RegionalEndpointResolver` (removed in this breaking release): `RegionalHosts.shouldFailover*` and
`L7Routing.shouldFailOverHTTP` are gone too; the status lists live in each app's `FailoverPolicy`.

| Before | After |
|---|---|
| `RegionalEndpointResolver(detector:config:mode:overrides:regionWait:...)` | `HostSelector<URL>(policy:detector:regionWait:candidates:)` with `candidates` calling `RegionalHosts.chain` |
| `shouldFailover: RegionalHosts.shouldFailoverOnServerError(statusCode:)` | `FailoverPolicy(response: { 429 or 5xx ? .dead : .alive })` |
| `failoverAttemptTimeout` / `finalAttemptTimeout` / `quarantineDuration` | `attemptTimeout` / `lastAttemptTimeout` / `quarantine` on the policy |
| `RegionalEndpointResponse` | `HostResponse` |
| `activeBaseURL`, `resetQuarantine()`, `warmUp(check:)` | `active`, `reset()`, `probeAll()` (probe passed at init, returns `PathVerdict`) |
