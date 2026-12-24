# Changelog

Append-only, newest first. One section per release tag. Module versions: see the Versioning section of
`README.md`. Entries are not written into this file by in-flight PRs: each PR adds
`changelog.d/<issue-number>.md`, and `scripts/changelog-assemble.sh` (`make changelog VERSION=x.y.z`), run when a
version is cut, folds every pending fragment into a new section here and deletes them. See
[`changelog.d/README.md`](./changelog.d/README.md).

## 0.11.1 — 2026-12-24

- #48 — RegionalEndpoints: `FailoverPolicy.standard` calls an unrecognised 2xx or 3xx (a 200 block page, plain text, an empty 200, a redirect) a dead host and moves to the next one; it used to call them alive. 204, 304 and a 2xx `image/*` answer stay alive without the recognizer. `BackendRecognizer.errorEnvelope` also recognises any JSON body on a 2xx. No signature changes; a custom recognizer that accepts only errors must now accept the backend's successes too.

## 0.11.0 — 2026-12-18

- #53 — Add a reusable compact SwiftUI language picker with app-provided options and selection binding.

## 0.10.1 — 2026-10-27

- #42 — BuildInfo: `scripts/generate-git-revision.sh` ignores every `*.xcstrings` in the dirty check (Xcode also rewrites `InfoPlist.xcstrings`, which used to stamp a build `-dirty`); README now documents running the script from the resolved package checkout instead of copying it into the app (denisitpro/notixy-ios#211, shared-ios#42). Regression test `GitRevisionScriptTests`.

## 0.10.0 — 2026-10-21

- #38 — TimeZonePicker: zone names, cities and search follow the UI language (en, es, ru; other languages fall back to English cities). `TimeZoneEntry` gains `localizedCities` and `cities(for:)` (defaulted, source compatible); the catalog carries es and ru city names; search also matches the English name, English cities and the IANA identifier in any language; the Central European row lists Madrid. `TimeZonePickerView` and `TimeZoneSettingRow` take `locale: Locale? = nil` and, when nil, use the SwiftUI environment locale (`\.locale`) instead of `Locale.current`, so an in-app language applies. (sender-ios#160, shared-ios#38). The catalog grows from 30 to 45 zones: all Russian time zones (Kaliningrad, Moscow, Samara, Yekaterinburg, Omsk, Novosibirsk, Krasnoyarsk, Irkutsk, Yakutsk, Vladivostok, Magadan, Kamchatka) with major Russian cities, plus Minsk, Baku, Bishkek and Chisinau.

## 0.9.1 — 2026-10-19

- #33 — RegionalEndpoints: `FailoverPolicy.standard(recognizer:)`, one failover rule set for apps with their own backend (TLS/certificate and every other host-side transport error, foreign 4xx/5xx and a non-healthy `/health` all move to the next host; the backend's own error answer never does); `HostResponse` gains `body` and `isHealthProbe` with defaults; `unreachable` now calls every URL error dead except phone-side ones (offline, cancelled, data or roaming off, call active), which changes `l7Proxy`, `ProxySelector.healthzProbe` and `rateHub(strictErrors: false)` the same way.

## 0.9.0 — 2026-10-16

- #23 — `scripts/generate-git-revision.sh` no longer marks a build `-dirty` when the only change is `Localizable.xcstrings`, which Xcode.app rewrites whenever it indexes a project.

- #25 — `BackupFolder` module: user-chosen backup folder (security-scoped bookmark) or default location (app Documents / iCloud container), atomic write into a subfolder, list, prune by retention, destination status and a required explicit policy for a folder that stopped resolving (finsumo#575). Replaces the copies in finsumo, sigma-tracker and pass-sumo.

- #26 — New `AppLock` product: PIN + Face ID / Touch ID app lock unified from finsumo and sigma-tracker. PBKDF2 PIN hash and wrong-PIN throttle in a `WhenUnlockedThisDeviceOnly` Keychain item (both apps' stored PINs keep working; sigma-tracker's SHA-256 record is upgraded on the next PIN unlock), biometric unlock with PIN fallback, device-passcode recovery, re-lock grace period and throttle on the monotonic clock, privacy cover, proof-gated PIN change and disable, a styled `PINPadView`, and an `.appLock` root modifier whose window also covers sheets.

- #29 — New `RateHub` product: one client for the rate-hub service, unified from finsumo's and sigma-tracker's own copies. `POST /v1/rates` and `POST /v1/rates/daily` (fiat and crypto) over an injectable transport, strict `Decimal` parsing (a zero, negative or NaN price is "no rate"; `83.64182091` round-trips exactly), API-key header injection from an app-supplied provider, `Retry-After` / 429 / 503 surfaced to the caller with exponential back-off, per-item `pending` retries, batching (100 assets, 1000 daily pairs) and host choice through `RegionalEndpoints`' `HostSelector`. `FailoverPolicy.rateHub()` reproduces finsumo's resolver exactly (403/404/429/5xx dead, 300 s quarantine, flat 6 s), so finsumo#545 is subsumed. No hostname, key or uid table in the package; catalogue, contract lookup and search stay in sigma-tracker.

## 0.8.0 — 2026-10-09

- #19 — `RegionalEndpoints`: generic `HostSelector` with app-defined failover policy (PR #20).

  Breaking:
  - `RegionalEndpoints`: `RegionalEndpointResolver` is removed; use `HostSelector` with an app-defined
    `FailoverPolicy` (migration table in the README).
  - `RegionalEndpoints`: `RegionalEndpointResponse` is replaced by `HostResponse`.
  - `RegionalEndpoints`: `RegionalHosts.shouldFailover(statusCode:)`, `shouldFailoverOnServerError(statusCode:)` and
    `shouldFailover(error:)` are removed; status lists belong to each app, the error rule is
    `FailoverPolicy.unreachable`.
  - `RegionalEndpoints` now depends on `L7Proxy`.
  - `L7Proxy`: `L7Routing.shouldFailOverHTTP(statusCode:wasRouted:)` is removed.

  Added:
  - `RegionalEndpoints`: `HostSelector<Host>`, a generic path selector (API hosts, proxy servers, anything) with
    built-in region detection, `send` / `pick` / `report` / `probeAll` / `reset` / `isQuarantined`, and an epoch so
    verdicts from before a `reset()` are ignored.
  - `RegionalEndpoints`: `FailoverPolicy` (app-defined `response` / `error` verdicts, `attemptTimeout`,
    `lastAttemptTimeout`, `quarantine`), `PathVerdict`, `FailoverPolicy.unreachable(_:)`, `HostResponse` with header
    lookup (`HTTPURLResponse` conforms).
  - `RegionalEndpoints`: `FailoverPolicy.l7Proxy` preset, `ProxySelector` (`HostSelector<L7Proxy>`) and
    `ProxySelector.healthzProbe(session:)`.
  - `L7Proxy`: `L7Proxy` is `Hashable`, its `description` redacts the token, and `L7Proxy.originHeader` names
    `X-L7-Proxy`.
