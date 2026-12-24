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
| `BackupFolder` | Backup destination: default location (app Documents / iCloud container) or a user-picked folder via security-scoped bookmark, atomic write, list, prune by retention, destination health with an explicit policy for a folder that stopped resolving. No UI |
| `AppLock` | PIN + Face ID / Touch ID app lock: Keychain PIN hash and wrong-PIN throttle, biometric unlock with PIN fallback, device-passcode recovery, re-lock grace period, privacy cover, `@Observable` lock state, styled PIN pad and a root modifier whose window covers sheets |
| `RateHub` | Client for the owner's rate-hub service: `POST /v1/rates` and `/v1/rates/daily` (fiat and crypto) over an injectable transport, strict `Decimal` parsing (a zero / negative / NaN price is "no rate"), API-key header injection, `Retry-After` handling, host choice through `RegionalEndpoints`' `HostSelector` with a finsumo-parity `FailoverPolicy` preset. No UI, no hostnames, no key |
| `LanguagePicker` | Compact flag and language-code menu backed by app-provided language options and selection binding |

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
      - package: SharedIOS
        product: BackupFolder
      - package: SharedIOS
        product: AppLock
      - package: SharedIOS
        product: LanguagePicker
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

The revision has no Info.plist key. Run `scripts/generate-git-revision.sh` from the resolved package checkout as a
pre-build script (no copy in the app, so the version pinned in `Package.resolved` is the one that runs); it writes
`public let <Symbol> = "<short sha>[-dirty]"`. Changes to any `*.xcstrings` (Xcode rewrites them on open) never
make the revision `-dirty`.

```yaml
preBuildScripts:
  - name: "Generate Build Version"
    outputFiles:
      - $(SRCROOT)/MyApp/Generated/Version.swift
    script: |
      #!/bin/sh
      # Run shared-ios's script from the resolved package checkout (no copy in the app).
      SCRIPT="${BUILD_DIR%/Build/*}/SourcePackages/checkouts/shared-ios/scripts/generate-git-revision.sh"
      [ -f "$SCRIPT" ] || { echo "error: $SCRIPT not found; resolve the shared-ios package first"; exit 1; }
      /bin/sh "$SCRIPT" "${SRCROOT}/MyApp/Generated/Version.swift" myAppGitRevision "${SRCROOT}"
    basedOnDependencyAnalysis: false
```

- Needs `ENABLE_USER_SCRIPT_SANDBOXING: NO` (the phase reads the checkout and runs git).
- Works with Xcode's default DerivedData, `xcodebuild -derivedDataPath` and archives (`BUILD_DIR` always contains
  `/Build/`), but not with `-clonedSourcePackagesDirPath`.
- Git-ignore the `Generated/` directory so the generated file never makes the tree "dirty".
- Pin `from: 0.10.1` or later (the release that ships this behavior).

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
  `copy.noResults`. Search is case- and diacritic-insensitive over the offset (`+3`, `gmt+3`, `-5`), the localized name
  and cities, the English name and cities, the IANA identifier (`europe/moscow`, `buenos_aires`) and hidden abbreviation
  aliases (`est`, `cet`; never displayed). `locale` is optional: when omitted the view uses the SwiftUI environment
  locale (`\.locale`), so an in-app language set with `.environment(\.locale, ...)` drives names, cities and search.
- `TimeZoneDirectory(locale:now:catalog:nameResolver:)`: the tested core. `row(for:)`, `rows(including:matching:)`.
  Both `locale` and `now` are injected; nothing reads the device locale, time zone or clock.
- `TimeZoneOffsetFormatter.gmt(seconds:)` / `.utc(seconds:)`: `GMT+3`, `UTC+5:30`, `UTC-2:30`, `GMT+0`.
- `TimeZoneCatalog.entries`: 45 curated zones (`UTC` is its own zone, no cities): 30 world zones plus the Russian zones and Minsk, Baku, Bishkek, Chisinau. A row lists up to four cities, each with an en, es and ru name; a city goes on the row of its real IANA zone (Kemerovo with Krasnoyarsk, Saint Petersburg and Kazan with Moscow).

Rules worth knowing:

- Selection is an IANA identifier; the package stores nothing (no `UserDefaults`).
- City names are curated in `TimeZoneCatalog` (Foundation has none): English, Spanish (`es`) and Russian (`ru`), any other
  language falls back to English; `TimeZoneEntry.cities(for:)` picks by the locale's language code.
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
| `BackupFolder` | `backupfolder` |
| `AppLock` | `applock` |
| `RateHub` | `ratehub` |
| `LanguagePicker` | `languagepicker` |

The current version of a module is its latest `<prefix>-*` tag (command above).

## LanguagePicker

The app owns language codes, flags, endonyms, persistence, and translated accessibility copy. The package only presents
the supplied choices and writes the selected code through the binding:

```swift
import LanguagePicker

LanguagePicker(
    selection: $languageCode,
    options: [
        .init(code: "en", flagEmoji: "🇬🇧", endonym: "English"),
        .init(code: "ru", flagEmoji: "🇷🇺", endonym: "Русский"),
    ],
    accessibilityLabel: String(localized: "App language")
)
```

The menu trigger shows the selected flag and uppercase code; each menu row shows the flag and endonym. `code` is also
the binding value, so the app should use the same code format in its options and stored selection.

## Development

```sh
swift build
swift test
xcodebuild -scheme LanguagePicker -destination 'generic/platform=iOS Simulator' build   # iOS compile check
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
statuses mean "path dead", the timeouts and the quarantine. The package ships no hostnames.

**Apps with their own backend use the standard rule set** (#33) and supply only a recognizer for their backend's
answers:

```swift
let policy = FailoverPolicy.standard(
    recognizer: .errorEnvelope(healthKeys: ["status", "version"]),   // {"error":{"code":…}}, health {"status":"ok",…}
    attemptTimeout: 4, lastAttemptTimeout: 30, quarantine: 24 * 60 * 60
)
```

| Answer | Verdict |
|---|---|
| Any `URLError` except phone-side (cancelled, offline, data/roaming off, call active): TLS and certificate trust, DNS, refused, timeout, dropped, unparsable | dead |
| Phone-side `URLError`, non-URL error | inconclusive (quarantines nothing) |
| Health probe (`HostResponse.isHealthProbe`): 2xx that `isHealthy` accepts | alive; anything else dead |
| The backend's own answer (`isOwnAnswer`), any status | alive |
| 204 or 304 (no body to recognise), a 2xx with an `image/*` content type | alive |
| Anything else, at any status (a 200 block page, a redirect, a plain or HTML error) | dead |

The response type passes `body` (and `isHealthProbe` for the health call); both default to `nil`/`false`, so
existing `HostResponse` conformers compile unchanged. `errorEnvelope` recognises the error envelope at any status
and any JSON body on a 2xx. A custom `BackendRecognizer(isOwnAnswer:isHealthy:)` covers other shapes (e.g. "any JSON
content type is ours"); it must accept the backend's successes, not only its errors. When every host ends up
quarantined the selector clears them and walks the whole chain again.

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

## BackupFolder

Where an app's backups go and how they are kept: the app's default location (its Documents, or its iCloud
container when iCloud Drive is on) or a folder the user picked in the system picker (security-scoped
bookmark), an atomic write into an optional subfolder, listing, pruning by retention, and a status of the
destination. Foundation only, no UI; iOS and macOS. The app keeps file names, backup format, retention numbers,
copy strings, accessibility ids and the folder picker.

```swift
import BackupFolder

// Once, e.g. in a global: the store is Sendable and every method is nonisolated, so a background
// task (the auto backup) can call it directly.
let backupFolder = BackupFolderStore(
    configuration: BackupFolderConfiguration(
        keyPrefix: "",                                   // reproduces the app's existing key names, see below
        defaultLocations: [.iCloud, .appDocuments],      // [] = a folder must be chosen first
        defaultSubpath: ["backup", "myapp"],
        customFolderSubpath: ["backup", "myapp"],        // appended under the pick unless it already ends so
        unavailableFolderPolicy: .fallBackToDefaultLocation   // REQUIRED, see "A folder that stopped resolving"
    )
)

try backupFolder.chooseFolder(urlFromPicker)             // the picker result; mints the bookmark under scoped access
let result = try await backupFolder.write(zip, fileName: "myapp-20261016-101500.zip",
                                          subfolder: "auto", recordAsLastBackup: false)
try await backupFolder.prune(subfolder: "auto",
                             policy: RetentionPolicy(maxAgeDays: 7, minimumKept: 1),
                             parseDate: { name in myDate(fromBackupName: name) })   // nil = not ours, never touched
let files = try await backupFolder.list(subfolder: "auto", parseDate: myDateParser)

switch await backupFolder.status() {                     // or cachedStatus() in a SwiftUI body: never blocks
case .ready(let d):                          show(d.displayPath, d.kind, d.isInsideApp)
case .noDestination:                         showChooseFolder()
case .unavailable(let reason, let fallback): showWarning(reason.message, writingTo: fallback?.displayPath)
}
if let failure = backupFolder.lastFailure() { showBanner(failure.message) }   // set by every failed write
```

### API

| Symbol | Notes |
|---|---|
| `BackupFolderStore(configuration:persistence:bookmarking:iCloudContainerIdentifier:ubiquityLookup:documentsDirectory:now:)` | `Sendable` final class. `persistence` defaults to `UserDefaultsBackupPersistence()`; the rest are test seams |
| `BackupFolderConfiguration(keyPrefix:defaultLocations:defaultSubpath:customFolderSubpath:appFolderName:unavailableFolderPolicy:overrideRoot:appContainerRoots:)` | `defaultLocations` and `unavailableFolderPolicy` have no default: the app decides. `overrideRoot` redirects everything (UI tests) |
| `hasCustomFolder`, `chooseFolder(_:) throws`, `clearCustomFolder()` | bookmark lifecycle |
| `status() async -> BackupFolderStatus`, `cachedStatus()` | `.noDestination` / `.ready(Destination)` / `.unavailable(UnavailableReason, fallback: Destination?)` |
| `write(_:fileName:subfolder:recordAsLastBackup:) async throws -> WriteResult` | atomic; `WriteResult.destination`, `.fileURL`, `.usedFallback`, `.fallbackReason` |
| `list(subfolder:parseDate:) async throws -> [BackupFile]` | newest first; `[]` for a folder that does not exist yet, throws when the destination is unavailable |
| `prune(subfolder:policy:parseDate:now:calendar:) async throws -> [URL]` | deleted files; only names `parseDate` recognizes are touched |
| `withDestination(subfolder:create:_:) async throws -> T` | body runs with access started, always stopped after; for restore reads |
| `lastBackup()`, `recordLastBackup(_:)`, `lastFailure()` | persisted status records |
| `RetentionPolicy(maxAgeDays:maxCount:minimumKept:)` | `expired(from:now:calendar:)` is pure. The age boundary day is purged; the `minimumKept` newest are never deleted |
| `BackupFolderDisplay.path(for:appContainer:appFolderName:)`, `.isInside(_:of:)` | `iCloud Drive › backup › app` style breadcrumbs |
| `BackupFolderStore.Keys(prefix:)` | persisted key names: `<prefix>backupFolderBookmark`, `...backupFolderLastBackup`, `...backupFolderLastFailure` |
| `BackupFolderPersistence`, `SecurityScopedBookmarking` | seams; system implementations are `UserDefaultsBackupPersistence` and `SystemSecurityScopedBookmarking` |

Security-scoped access is started and stopped inside each call; nothing hands a started scope to the caller.
The iCloud container lookup (daemon IPC, forbidden on the main thread) runs once on a detached utility task and
is cached (`invalidateICloudCache()` after the user signs in). Bookmarks: iOS uses default options minted while
the picked URL's scope is active (a `.minimalBookmark` later resolves to an unwritable URL, sigma-tracker#428);
macOS uses `.withSecurityScope` (the sandbox needs the app-scope bookmarks entitlement).

### A folder that stopped resolving (finsumo#575)

A picked folder can stop working: bookmark no longer resolves, folder deleted, folder moved to the Trash,
folder not writable. The module never lets that pass silently:

- `status()` / `cachedStatus()` return `.unavailable(reason, fallback:)` for the Settings row.
- Every failed `write` stores a `BackupFailure` (`lastFailure()`), cleared by the next success or a new pick, so a
  banner can show "backups stopped" although the auto backup that failed has no UI.
- What `write` does is the app's explicit choice in `unavailableFolderPolicy`:
  `.fail` throws `BackupFolderError.unavailable(reason)` and writes nowhere else (no folder, no backup: pass-sumo's
  rule, sigma-tracker's behaviour); `.fallBackToDefaultLocation` writes into the first working default
  location and returns `usedFallback == true` with the reason, while `status()` keeps saying `.unavailable`, so the
  file lands somewhere findable but the problem stays visible. With no `defaultLocations` it behaves as `.fail`.
- `list` and `prune` follow the same policy and throw instead of answering `[]`, so "no backups" is never confused
  with "no folder".

### Migrating the apps

Apps adopt in their own repos and PRs. Keys: with the right `keyPrefix` the bookmark keeps its existing key and
survives the migration.

**finsumo** (`finsumo/Core/BackupFolder.swift`; the branch `572-auto-backup-off-main` calls it off the main actor,
which the Sendable store supports): keep only the `-uiTestBackupDir` argument parsing and pass its folder as
`overrideRoot`; delete the rest of the file. Configuration: `keyPrefix: ""` (`backupFolderBookmark` is unchanged),
`defaultLocations: [.iCloud, .appDocuments]`, `defaultSubpath` and `customFolderSubpath` both `["backup", "finsumo"]`,
policy `.fallBackToDefaultLocation` (the fix direction of #575; `.fail` would keep SafetyBackup refusing restores).

| Today | Module |
|---|---|
| `BackupFolder.write(data:fileName:subfolder:recordAsLastBackup:defaults:)` | `store.write(_:fileName:subfolder:recordAsLastBackup:)`; the `defaults:` parameter disappears (the store owns its persistence), which removes the `UserDefaults` sending workaround in `AutoBackup.runIfNeeded` |
| `AutoBackup.pruneOldBackups(in: dest.url, ...)` | `store.prune(subfolder: "auto", policy: RetentionPolicy(maxAgeDays: 7), parseDate: ...)`; `AutoBackup.backupDate(from:)` stays in the app as the parser |
| `BackupFolder.lastBackup()` | `store.lastBackup()` |
| `hasCustomFolder`, `adoptPickedFolder(_:)` / `setCustomFolder(_:)`, `clearCustomFolder()` | `hasCustomFolder`, `chooseFolder(_:)`, `clearCustomFolder()` |
| `customFolderStatus()`: `.none` / `.unreachable` / `.insideApp` / `.configured` | `hasCustomFolder == false` / `.unavailable` / `.ready(d)` with `d.isInsideApp` / `.ready(d)` with `d.kind == .custom && !d.isInsideApp`; `isConfigured()` is the last one |
| `resolveForDisplay()` (Settings render) | `cachedStatus()` |
| `resolveForWriting` + `endAccess`, `resolveCustomBookmark` | gone: `write` / `withDestination` |
| `humanPath(for:)`, `isInside(_:of:)` | `BackupFolderDisplay.path(for:appContainer:appFolderName:)`, `.isInside(_:of:)` |
| `BackupFolder.Destination`, `DestinationKind` | `Destination`, `Destination.Kind` |

Display labels: `Destination.displayPath` is built from `BackupFolderConfiguration.labels` (`DisplayLabels(localRoot:iCloudRoot:unknownRoot:separator:)`),
and `BackupFolderDisplay.path(for:...labels:)` takes the same. The English defaults (`On My iPhone`, `iCloud Drive`,
`…`, ` › `) reproduce finsumo's current strings exactly. Each app passes its own localized labels (pass-sumo on macOS
passes its "On This Mac" wording instead of `On My iPhone`); the module contains no other user-visible copy except
`UnavailableReason.message` and `BackupFolderError.errorDescription`, which are English fallbacks: apps map the
`UnavailableReason` cases to their own localized text.

Behaviour changes: an unreachable picked folder is no longer a silent daily failure: it falls back, and it shows
in `status()` and `lastFailure()` (show them in Backup settings); a write failure into a picked folder follows the
policy instead of always going to the local folder; the "Last backup" row moves from three keys
(`lastBackupAt`, `lastBackupFileName`, `lastBackupDisplayPath`) to one JSON key: carry the old row over once with
`recordLastBackup(_:)` and delete the old keys; new bookmarks are minted with default options under scoped access
instead of `.minimalBookmark` (existing bookmarks keep resolving and are re-minted when stale); a picked folder
in the Trash now counts as unavailable.

**sigma-tracker** (`Core/Backup/BackupFolderStore.swift`): delete it. Configuration:
`keyPrefix: "app.sigma9.SigmaTracker."` (reproduces `app.sigma9.SigmaTracker.backupFolderBookmark`),
`defaultLocations: []` (a folder must be chosen first, as today), `customFolderSubpath: []`, policy `.fail`.
`DebugBackupOptions.folderURL` becomes `overrideRoot`.

| Today | Module |
|---|---|
| `hasFolder()` | `hasCustomFolder` |
| `hasUsableFolder()` | `status()` / `cachedStatus()` is `.ready` |
| `setFolder(_:)` / `clearFolder()` | `chooseFolder(_:)` / `clearCustomFolder()` (same bookmark options and scoped-access ordering as today) |
| `resolve()` + `endAccess` (`BackupWriter`, `AutoBackup`) | `write(_:fileName:subfolder:)` / `withDestination` |
| `displayPath()` / `displayName()` / `readablePath(for:)` | `.ready(d)`: `d.displayPath` / `d.root.lastPathComponent` / `BackupFolderDisplay.path(for:)` |
| `AutoBackup.prune(in:...)` | `store.prune(subfolder:policy:parseDate:)` with `parseDate: { AutoBackup.backupDate(fromAutomaticName: $0) }` |

Behaviour changes: a failed write now leaves a persisted `lastFailure()` the nudge or Settings can show; a failing
stale-bookmark refresh no longer throws out of `resolve` (the old bookmark is kept and used); the Trash check is
new; the fallback label for unrecognised paths shows the last four components instead of three.

**pass-sumo** (`Model/BackupFolderStore.swift`, `Model/BookmarkScopeOptions.swift`; `UI/BackupFolderPicker.swift`
stays: it is the only `NSOpenPanel` picker and the other apps use the iOS document picker, so there is no shared
picker). Configuration: `keyPrefix: ""` (`backupFolderBookmark` unchanged), `defaultLocations: []`, policy `.fail`.

| Today | Module |
|---|---|
| `SecurityScopedBookmarking`, `SystemSecurityScopedBookmarking` | same names and requirements in the module (`BookmarkScopeOptions` is built in: `.withSecurityScope` on macOS, none on iOS) |
| `Status` `.notChosen` / `.chosen(url)` / `.unavailable` | `.noDestination` / `.ready(d)` (`d.root` is the URL) / `.unavailable(reason, fallback: nil)` |
| `choose(_:)`, `turnOff()` | `chooseFolder(_:)`, `clearCustomFolder()` |
| `isInTrash(_:)`, trash check in `status()` | built in (`.inTrash`) |
| `scoped(_:_:)` | `withDestination` (async) |
| `declinedKey`, `repromptKey`, `needsPrompt`, `decline()` | stay in the app: "asked and declined" is app UX, the module only knows the folder |

Gap: the module API is `async` (the iCloud lookup is async), while `VaultBackupPolicy.root` / `scoped` are
synchronous closures: pass-sumo either makes those async or keeps a thin sync layer over its own use of
`SecurityScopedBookmarking` for now. Behaviour change: `.withoutUI` is now also passed when resolving on macOS.

## AppLock

PIN + Face ID / Touch ID app lock, unified from finsumo's and sigma-tracker's implementations. A 4-digit PIN always
unlocks; biometry is an optional shortcut; the device passcode is the recovery path. Nothing leaves the device. The
package ships the logic, a styled `PINPadView` and the root `.appLock` modifier; each app keeps its own lock-screen
composition (which `step` shows what), Settings section and sheets, built from these (the two apps' screens differ too
much in layout and copy for one shared screen, while the pad itself is the same widget with different styling).

```swift
import AppLock

let lock = AppLockController(
    configuration: AppLockConfiguration(
        keys: .init(enabled: "appLockEnabled", biometryEnabled: "appLockBiometryEnabled", gracePeriod: "appLockGracePeriod"),
        reasons: .init(unlock: { String(localized: "Unlock MyApp") },
                       enableBiometry: { String(localized: "Turn on Face ID for MyApp") },
                       recovery: { String(localized: "Reset your MyApp PIN") }),
        defaultGracePeriod: 300,                 // seconds in the background before a re-lock
        throttle: .escalating,                   // or .capped, or PINThrottlePolicy(freeFailures:delays:)
        launchOffer: nil,                        // or .init(answeredKey:hasUserData:)
        legacyThrottle: nil                      // or .init(failedAttemptsKey:pausedUntilKey:), a one-time import
    ),
    store: KeychainAppLockStore(service: "com.example.myapp.applock"),   // the app's existing service name
    authenticator: LocalAuthenticator(fallbackTitle: { String(localized: "Enter PIN") })
)

// Root view: forwards scenePhase, runs the automatic prompt, covers content AND presented sheets.
RootView()
    .appLock(lock) {
        MyLockScreen(controller: lock)            // switch over lock.step; paints its own opaque background
            .environment(\.locale, appLocale)     // the window layer has no parent environment
    }
```

Lock screen per `step`:

| `step` | Show | Calls |
|---|---|---|
| `.unlocked` while `isCovering` | privacy cover (app-switcher snapshot) | none |
| `.biometric` | lock state or the PIN pad | automatic (`.appLock` runs `runAutomaticPrompt()`); `submitPIN` also works |
| `.pin` | `PINPadView` with `biometry`, `pinPauseRemaining`, `feedback` | `submitPIN(_:)`, `attemptBiometrics()`, `forgotPIN()` |
| `.recovery` | "Confirm it's you"; a retry button when `recoveryFailed` | automatic device-owner check; `retryRecovery()` |
| `.newPIN` | `PINPadView`, title by `newPINStep` (create / confirm) | `submitNewPIN(_:)` |
| `.setupOffer` | PIN setup + biometry switch + "Not now" | `completeSetup(pin:useBiometry:)`, `skipSetupOffer()` |

API:

- `@MainActor @Observable AppLockController(configuration:store:authenticator:defaults:uptime:now:)`.
  State: `isEnabled`, `isBiometryEnabled`, `gracePeriod`, `step`, `isLocked`, `isCovering`, `isPrivacyCovered`,
  `isAuthenticating`, `isSceneActive`, `shouldAutoPrompt`, `recoveryFailed`, `feedback`
  (`.incorrect(attemptsBeforePause:)`, `.mismatch`, `.saveFailed`, `.keychainUnavailable`), `newPINStep`, `biometry`
  (usable now), `availableBiometry` (device), `canRecoverWithDeviceOwner`, `pinPauseRemaining()`.
  Lifecycle: `sceneChanged(_:)` with `AppLockScenePhase(scenePhase)`; `.appLock` calls it, so do not call it as well.
  Unlock: `runAutomaticPrompt()`, `attemptBiometrics()`, `submitPIN(_:) -> PINCheck?`, `forgotPIN() -> Bool`,
  `retryRecovery()`, `submitNewPIN(_:) -> PINSetupFlow.Outcome?`.
  Settings: `enableLock(pin:)` (lock off only), `completeSetup(pin:useBiometry:)`, `skipSetupOffer()`,
  `authorize(pin:) -> PINAuthorization` (`.authorized(AppLockProof)` / `.denied(PINCheck)`),
  `authorizeWithBiometrics() -> AppLockProof?`, `changePIN(to:proof:)`, `disableLock(proof:)`,
  `enableBiometry() -> Bool` (needs one successful biometric check), `disableBiometry()`, `setGracePeriod(_:)`.
- `PINCheck`: `.accepted`, `.wrong(attemptsBeforePause:)`, `.paused(remaining:)`, `.unavailable` (the Keychain could
  not answer; not counted), `.notSet` (no usable PIN; starts recovery, never unlocks).
- `AppLockProof`: issued by `authorize` / `authorizeWithBiometrics`, accepted only by the same controller for
  `AppLockController.proofLifetime` (120 s). `changePIN` / `disableLock` throw `AppLockError.proofRequired` without one.
- `AppLockStoring` (`loadPIN`, `savePIN`, `deletePIN`, `loadThrottle`, `saveThrottle`);
  `KeychainAppLockStore(service:pinAccount:throttleAccount:client:)` (`KeychainClient.live` by default, injectable for
  tests); `InMemoryAppLockStore(pin:)` for tests, previews and UI-test launches.
- `BiometricAuthenticating` (`@MainActor`): `availableBiometry()`, `authenticateWithBiometrics(reason:)`,
  `canAuthenticateDeviceOwner()`, `authenticateDeviceOwner(reason:)`. `LocalAuthenticator(fallbackTitle:)` creates a new
  `LAContext` per call. `BiometryKind`: `.faceID`, `.touchID`, `.opticID`, `systemImage`.
- `AppLockPIN.length` (4), `AppLockPIN.isValid(_:)`; `PINSetupFlow` (create -> confirm, `submit(_:)`); `PINRecord`
  (`init?(data:)`, `data`, `matches(_:)`, `needsUpgrade`); `PINHasher.makeRecord(pin:)`.
- `PINThrottlePolicy(freeFailures:delays:)`: `.escalating` 30 s, 1 min, 5 min, 15 min, then 1 h; `.capped` 30 s,
  1 min, then 5 min. Four wrong PINs are free, the 5th starts the first pause. `PINThrottleState` (Codable, in the
  Keychain). `MonotonicClock.uptime()`.
- `AppLockGracePeriod`: `immediately`, 1, 5, 10, 15 min, 1 h; raw value = seconds, the persisted Int.
- `PINPadView(title:subtitle:message:pauseRemaining:pauseMessage:biometry:onBiometry:forgotPIN:onForgotPIN:style:identifiers:labels:onComplete:)`:
  every text is a `Text` built at the app's call site, so the app's string extraction sees it; `Style` (header icon,
  fonts, colours, key size / border / spacing, `submitDelay`), `Identifiers` (title, dots, message, `keyPrefix` ->
  `"<prefix>-<digit>"`, biometry, delete, forgotPIN), `Labels` (VoiceOver). `AppLockCountdown.minutesSeconds(_:)`
  -> `m:ss`, rounded up.
- `View.appLock(_:coversPresentedViews:lockScreen:)`: an in-hierarchy overlay (covers from the first frame) plus, on
  iOS, a window at `.alert + 1` that also covers sheets and full-screen covers (the keyboard is dismissed first). This
  rules out a sheet staying above the lock (finsumo #578) by construction; deferring a quick-add sheet while locked
  (finsumo #569) remains the app's choice.

Rules (each the stronger of the two former implementations):

- **Storage.** Only a salted PBKDF2-HMAC-SHA256 hash (100,000 iterations), as finsumo's 49-byte record
  `[0x01][salt 16][hash 32]`, in a Keychain item with `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, never
  synchronizable. Writes update in place, so a failed write keeps the old PIN. sigma-tracker's salted SHA-256 JSON
  record is still read and is rewritten as PBKDF2 after the first successful PIN unlock.
- **Throttle** in the Keychain next to the PIN, measured on monotonic uptime: a relaunch, deleted preferences or a
  changed system date neither reset nor skip a pause; a reboot can make the owner wait one pause again. A correct PIN,
  a biometric success or a device-passcode recovery resets it. Settings' current-PIN checks count too. A refused
  throttle write keeps counting in memory.
- **Never locked out, never silently unlocked.** Lock on without a usable PIN (backup restored onto a new device, the
  item gone or unreadable) -> `.recovery`: device-owner check, then a new PIN; a device with no owner authentication
  goes straight to the new PIN. A Keychain that cannot answer right now is not "no PIN", and entries are not counted.
  Lock off with a PIN item left over (Keychain items outlive an app deletion) -> the item is deleted at launch.
- **Biometry** never dead-ends (any failure or cancel -> PIN pad), prompts only while `.active`, and can be switched
  off while the PIN stays; turning it on needs one successful check. Unset = on.
- **Re-lock** after `.background` for at least `gracePeriod` (inclusive; 0 = always), on uptime, so moving the date
  back cannot skip it. `.inactive` alone never re-locks; the first background stamp wins; a return while already
  locked keeps the current step. Privacy cover while not `.active`, lock on only. A disabled lock never locks or covers.
- **Weakening the lock needs a proof**: changing the PIN and turning the lock off require the current PIN or biometrics
  within the last 120 s.

### Migration (each app adopts it in its own repo)

Stored PINs keep working in both apps with no step for the user: pass the app's existing Keychain service and
preference keys. Nobody is locked out, and no lock is silently lost on update.

| | finsumo | sigma-tracker |
|---|---|---|
| Keychain | `KeychainAppLockStore(service: "com.sumoapps.finsumo.applock")` (`pin`; adds a `throttle` item) | `KeychainAppLockStore(service: "app.sigma9.SigmaTracker.applock")` (`pin`, `throttle`) |
| Stored PIN | same record format, used as is | salted SHA-256 JSON read, rewritten as PBKDF2 on the first PIN unlock (an older build reading it back sees an unreadable record: its lock stays on and "Forgot PIN?" resets it) |
| Throttle | `UserDefaults` -> Keychain: `legacyThrottle: .init(failedAttemptsKey: "appLockFailedPINAttempts", pausedUntilKey: "appLockPINPausedUntil")` imports it once (a running pause is capped at its delay); `throttle: .capped` keeps the 5-minute ceiling | same Keychain item and fields, keeps counting; `throttle: .escalating` (default) |
| Keys | `enabled: "appLockEnabled"` (keep reading it, write it only through the controller); new `biometryEnabled` / `gracePeriod` keys | `app.sigma9.SigmaTracker.appLockEnabled`, `.appLockBiometryEnabled`, `.appLockGracePeriod` (Int seconds, same), offer `.appLockOfferAnswered` |
| Grace period | `defaultGracePeriod: 600` (was `Period.foregroundResetThreshold` on the wall clock; now uptime, so the period snap-back and the lock no longer share a clock) | `defaultGracePeriod: 300`; Settings picker over `AppLockGracePeriod` (titles stay in the app; leave out `.tenMinutes` to keep the old list) |
| Launch offer | none | `launchOffer: .init(answeredKey: …, hasUserData: { AppLockDataProbe.hasUserData(in: …) })`; the SwiftData probe stays in the app |
| Replaced code | `Core/AppLock.swift` (`BiometricAuthenticating`, `BiometryKind`, `DeviceBiometricAuthenticator`, `AppLockController`); `Core/AppLockPIN.swift` (all of it); `Design/PINPadView.swift` -> package `PINPadView` with a finsumo `Style` (Theme colours, `keySize: 76`, `keyBorder: Theme.border`, header `lock.fill`, `submitDelay: .milliseconds(150)`) and `pin-*` identifiers; `RootView`'s ZStack overlay and `handleScenePhaseChange` -> `.appLock(lock) { AppLockOverlay(...) }` | `Core/AppLock/AppLockController.swift` (keep `shared` and the Debug seams as a factory), `AppLockStore.swift`, `PINPolicy.swift`, `BiometricAuthenticator.swift` (keep the Debug `NoBiometryAuthenticator`), `AppLockGracePeriod.swift`; `Features/AppLock/PINPadView.swift` -> package `PINPadView` with a sigma `Style` and `applock-key` / `applock-biometry` / `applock-forgot` identifiers; `AppLockHostModifier` + `AppLockWindow` -> `.appLock` |
| Stays in the app | `AppLockOverlay` (now a switch over `step`), `AppLockPINSheet` (on `PINSetupFlow`, `authorize`, `changePIN(to:proof:)`), the Settings toggle, `-uiTestAppLock` (store `PINHasher.makeRecord(pin: "1234").data` through the package store), the #569 quick-add deferral | `AppLockScreen`, `PINOfferView`, `PINSetupView` (on `PINSetupFlow`), `AppLockSettingsSection`, `AppLockDataProbe`, localized error texts for `AppLockError` |
| Renames | `phase` -> `step` (`.enterPIN` -> `.pin`, `.createPIN` -> `.recovery` then `.newPIN`), `authFailed` -> `recoveryFailed`, `retry()` -> `retryRecovery()`, `pinFeedback` -> `feedback`, `verifyCurrentPIN` / `verifyWithBiometrics` -> `authorize(pin:)` / `authorizeWithBiometrics()`, `disableLock()` -> `disableLock(proof:)` | `screen` -> `step` (`.setupPIN` -> `.setupOffer`), `unlock(pin:)` -> `submitPIN(_:)`, `verify(pin:)` -> `authorize(pin:)`, `PINResult.throttled(until:)` -> `PINCheck.paused(remaining:)`, `lockedUntil` -> `pinPauseRemaining()`, `completeRecovery(newPIN:)` -> `submitNewPIN(_:)` twice, `setBiometry(false)` -> `disableBiometry()`, `skipSetup()` -> `skipSetupOffer()`, `AppLockStoreError` -> `AppLockError` |
| Behaviour changes | Settings' current-PIN check counts toward the throttle; turning the lock off needs the PIN or biometrics; the lock covers open sheets; an optional "Forgot PIN?" (device passcode) and biometry switch become available (biometry stays on with no UI for it); clock changes cannot skip a pause or a re-lock | lock on + PIN missing -> device-owner check and a new PIN (was: lock silently off, offer again); PIN vanishing mid-session -> recovery (was: accepted); unreadable record -> recovery prompt (was: "Keychain unavailable" until "Forgot PIN?"); biometric success resets the wrong-PIN count; PBKDF2 instead of SHA-256; re-lock on uptime; a biometric proof can stand in for the current PIN in Settings (only while biometry is on) |

## RateHub

Client for the owner's rate-hub service, unified from finsumo's `Core/RateHub*.swift` and sigma-tracker's
`Core/Prices/RateHub/*`: current rates (`POST /v1/rates`) and daily history for fiat and crypto
(`POST /v1/rates/daily`) over an injectable transport. Host choice and failover are `RegionalEndpoints`' `HostSelector<URL>`
with an app-supplied `FailoverPolicy`; the module depends only on `RegionalEndpoints` (and so on `RegionDetection` /
`L7Proxy`). No UI, no third-party dependencies. The package ships **no hostname, no API key and no uid table**: hosts
come from the app (or `RegionalHosts`), the key value is supplied at runtime, and which assets to ask for is the
app's business. sigma-tracker's rate-hub calls are hand-written `URLRequest`s (no generated OpenAPI client), so there is
nothing generated to replace.

```swift
import RateHub
import RegionalEndpoints

let selector = HostSelector<URL>(
    policy: .rateHub(),                          // finsumo's behaviour, see below
    detector: detector, regionWait: nil,         // wait for the settled region
    candidates: { region in RegionalHosts.chain(region: region, config: hostConfig, mode: mode, overrides: overrides) }
)
let client = RateHubClient(
    selector: selector,
    transport: URLSessionRateHubTransport(session: appSession),   // own delegate / trust policy, or a test stub
    auth: .apiKey { RateHubKeyStore.current() },                  // the app's runtime key, read per request
    onEvent: { log($0) }                                          // optional logging hook
)

let quotes = await client.quotes(uids: [200000001], assetClass: .crypto)   // rates + pending + failure
let price: Decimal? = quotes.rates[200000001]?.usablePrice()
let days = await client.dailyRates(uids: [200000001], days: ["2025-01-15"], assetClass: .crypto,
                                   finality: finality)                      // outcomes + failure
```

### API

| Type | Role |
|---|---|
| `RateHubClient(selector:transport:auth:retry:sleep:jitter:onEvent:)` | `quotes(uids:vs:include:source:assetClass:) -> RateHubQuoteResult`, `dailyRates(uids:days:quote:assetClass:finality:) -> RateHubDailyResult`; the low-level `post(path:body:)` (body built per host) and `get(path:)` return a `RateHubReply` (`response` + the `host` that answered), no retries |
| `RateHubTransport` / `RateHubHTTPRequest` / `RateHubHTTPResponse` | the injectable seam; the response is a `HostResponse` (`statusCode`, case-insensitive headers, `retryAfter`). `URLSessionRateHubTransport(session:)` is the only shipped one |
| `RateHubAuth` | `.apiKey { key }` adds `X-API-Key` (blank key: no header, rate-hub answers 401); `RateHubAuth(headers:)` for another scheme; `.none` |
| `FailoverPolicy.rateHub(attemptTimeout:lastAttemptTimeout:quarantine:strictErrors:)` | the preset reproducing finsumo (table below) |
| `RateHubRate`, `RateHubRatesResponse`, `RateHubRatesRequest` | one item / response / body of `/v1/rates`: `usablePrice(quote:)`, `asOfInstant`, `fetchedAtInstant`, `contradicts(_:)`, optional `change` / `market` / `sparkline` / `sourceCode` / `sources` |
| `RateHubDailyItem`, `RateHubDailyResponse`, `RateHubDailyRequest` | `/v1/rates/daily`; `outcome(quote:assetClass:)` is `.rate(Decimal)`, `.noRate` (`out_of_range` / `unsupported`, final), `.retryLater(seconds:)` (`pending`) or `nil` (unknown status, `stale`, bad price, other asset class) |
| `RateHubStatus` | `ok`, `stale`, `pending`, `unsupported`, `outOfRange`, `unknown(String)` (never a decode failure) |
| `RateHubDailyFinality` | app-owned memory set of final `(uid, day)` pairs; pass none for fiat ("after today UTC" is final only until that day arrives) |
| `RateHubFailure` | `.http(status:retryAfter:error:)` (the server's `Retry-After` and the parsed `RateHubErrorBody`), `.undecodable`, `.transport(String)`, `.cancelled`; `isAuthRejected` (401), `retryAfter` |
| `RateHubRetryPolicy` | 3 attempts, exponential back-off with jitter, `maxDelay` 10 s; a server wait above `maxDelay` is NOT slept, the failure carries it |
| `RateHubDecimal`, `RateHubTimestamp` | strict decimal-string and RFC 3339 parsing |
| `RateHub` | `batches(_:)`, `dailyChunks(uids:days:)`, `dayString(utcDay:)`, limits (100 assets, 3 `vs`, 1000 daily pairs) |

Rules enforced: money is `Decimal`, never `Double`, parsed from the server's decimal STRING (`83.64182091` round-trips
exactly; a JSON number is dropped); a zero, negative, NaN or malformed price is "no rate" (finsumo#574); unknown JSON
fields are ignored and one malformed item never drops the response; a `stale` quote is usable; an item whose `type`
contradicts the asked class (`fiat` for crypto or the reverse) is dropped; 429/503 `Retry-After` and per-item
`retry_after` are honoured with back-off, never in a tight loop; batches of at most 100 assets, daily grids of at most
1000 pairs. A failed batch never throws: `failure` names the last failure and `rates` / `outcomes` keep what did arrive.

### The finsumo-parity `FailoverPolicy` (finsumo#545)

`FailoverPolicy.rateHub()` defaults, taken from finsumo's `RateHubEndpointResolver` / `RateHubHTTP.shouldFailover`:

| Setting | Value |
|---|---|
| `response` | 403, 404, 429 and 500...599 are `.dead`; everything else (401 included: a wrong key is not a host failure) is `.alive` |
| `error` | every error is `.dead` except `URLError.cancelled` (`.inconclusive`): an offline phone quarantines every host, as today. `strictErrors: false` switches to `FailoverPolicy.unreachable`, which keeps "offline" inconclusive (#545, decision 1) |
| `quarantine` | 300 s |
| `attemptTimeout` / `lastAttemptTimeout` | 6 s / 6 s (flat; the client hands the selector's per-attempt timeout to the transport) |
| All quarantined | the selector clears the quarantines and walks the full list once (same as today) |
| All dead | the last response is returned (the client honours its `Retry-After`), else the last error is thrown |

Candidates are host-only URLs (`https://host`), so the quarantine key is the host. `RegionalHosts.chain(region:config:mode:overrides:)`
builds finsumo's `RateHubHosts.chain` (regional host only for RU, pinned mode first, de-duplicated).

### Endpoints covered, and what stays app-only

| Endpoint | finsumo | sigma-tracker | In the module |
|---|---|---|---|
| `POST /v1/rates` | yes (`vs: usd`) | yes (`vs: usd`; fiat pairs with up to 3 `vs`; `include` change / sparkline / market) | yes |
| `POST /v1/rates/daily` | yes (crypto, fiat matrix) | no | yes (the issue asks for it; finsumo is the only consumer today) |
| `GET /v1/assets`, `POST /v1/assets/lookup`, `/v1/top`, `/v1/categories` | no (static uid table) | yes (fiat catalogue walk, contract lookup, coin search and registration, categories) | no: only sigma-tracker uses them, they stay there and can run through `client.post` / `client.get` |
| `GET /healthz`, `/v1/meta` | `/healthz` probe | `/v1/meta` probe | through `client.get(path:)` |

### Migration (each app adopts it in its own repo)

| | finsumo | sigma-tracker |
|---|---|---|
| Replaced code | `Core/RateHubClient.swift`: `RateHubStatus`, `RateHubRate`, `RateHubRatesRequest/Response`, `RateHubDecimal`, `RateHubTimestamp`, `RateHubRetryPolicy`, `RateHubHTTPResponse`, `RateHubTransport`, `URLSessionRateHubTransport`, `RateHubClient`, `RateHub.batches`; `Core/RateHubDaily.swift`: `RateHubDailyRequest/Item/Response/Outcome/Key`, `RateHubDailyFinality`, `RateHub.dailyChunks/dayString/dailyPath/maxDailyPairs`, `RateHubClient.dailyRates/fetchDaily`; `Core/RateHubRegion.swift`: `RateHubHTTP.shouldFailover` and the whole `RateHubEndpointResolver` actor (this subsumes finsumo#545), `RateHubHosts.chain/orderedHosts` -> `RegionalHosts` | `RateHubHosts.chain/orderedHosts/orderedRoles/hostKey` -> `RegionalHosts` (`RateHubHostMode` -> `RegionalHostMode`, `RateHubRole` -> `RegionalHostRole`; the server-given regional exceptions of #1160 map onto `RegionalHostConfig.regional`); `RateHubHTTP.shouldFailover` and `RateHubEndpointResolver.perform/noteFailure/noteSuccess/isQuarantined` -> `HostSelector` + `FailoverPolicy.rateHub`; `RateHubPriceSource.makeRatesRequest` and the private `Rate` / `Change` / `Market` decoding -> `RateHubRatesRequest` / `RateHubRatesResponse` / `RateHubRate`; `RateHubFiatRateSource.makeRatesRequest/decode` -> `client.quotes(uids: [baseUID], vs: quotes)`; `RateHubHTTP.ErrorBody` -> `RateHubErrorBody`; `RateHubAuth.headerName` -> `RateHubAuth.apiKey`; `HostActivityLog` calls -> `onEvent` |
| Stays in the app | `RateHubUIDs` (code <-> uid), `firstDailyDay`, `RateHubSource` and the `RateHubError` mapping, `CurrentRateQuote` and the `as_of` -> local-day rule (`observationDay`), `RateSnapshot`, `RateHubRegion.detector` + `RateHubRegionStore`, `RateHubHostMode`, `RateHubOverrides`, the API key value, `RateHubSession` (trust toggles: hand its session to `URLSessionRateHubTransport`), `RateLog`, `RateHubRegionModel` UI, the rate-hub on/off toggle | the API key (`RateHubAuth.builtInKey` and the override logic never move into the package), `RateHubConfig`, `RateHubTrustPolicy` / `RateHubSession`, `RateHubUID` / `RateHubBoundUID` / `RateHubDynamicHosts` (per-host dynamic uids: build each host's body inside `client.post(path:body:)`), `RatesBatch`, the `pending` follow-up on the issuing host, the `/v1/assets` pause (`RateHubAllHostsUnavailable`), `RateHubFiatCatalog`, `RateHubContractLookup`, `CoinSearchSource`, `CoinCatalog`, categories, the `PriceSeries` mapping, `FiatRateStore` |
| Wiring | `HostSelector(policy: .rateHub(), detector: RateHubRegion.detector, regionWait: nil, candidates: { RegionalHosts.chain(...) })`; `resetQuarantine()` -> `selector.reset()`, `activeBaseURL` -> `selector.active`, the `/healthz` walk -> `client.get(path: "healthz")`; `RateHubDailyFinality.shared` -> an app-held instance passed to `dailyRates` (none for fiat) | `HostSelector(policy: .rateHub(attemptTimeout: 15, lastAttemptTimeout: 15), detector:, candidates:)` (15 s is today's request timeout; `/v1/meta` probes used 6 s); `resolve` / `probeHost` -> `client.get(path: "v1/meta")` or `selector.probeAll()` with a probe; a config change clears quarantine -> `selector.reset()` |
| Behaviour changes | none with the defaults: same statuses, quarantine, wrap-around, 6 s timeout and retry budget. Failures are returned (`RateHubQuoteResult.failure`) instead of only logged, and a `Retry-After` above 10 s is surfaced instead of dropped silently. `contradicts(kind:)` takes `RateHubAssetClass` (`AssetKind.fiat` -> `.fiat`, else `.crypto`). Decide offline handling (`strictErrors`, #545 point 1) | no immediate second full pass after every host failed (the next call clears the quarantines instead); with every host on 503 the app sees the last host's `Retry-After` (was the largest across hosts): keep the largest in the app if it matters; 401 is `RateHubFailure.isAuthRejected` (the app keeps `keyRejection` and its "API key rejected" text); `Decimal` parsing is strict (a malformed or non-positive price is dropped; `Decimal(string:)` no longer reads a prefix); the single `pending` retry on the issuing host stays app code on `post`, while `quotes(uids:)` retries generically |
