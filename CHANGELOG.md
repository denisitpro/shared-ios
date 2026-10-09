# Changelog

Append-only, newest first. One section per release tag. Module versions: see the Versioning section of
`README.md`. Entries are not written into this file by in-flight PRs: each PR adds
`changelog.d/<issue-number>.md`, and `scripts/changelog-assemble.sh` (`make changelog VERSION=x.y.z`), run when a
version is cut, folds every pending fragment into a new section here and deletes them. See
[`changelog.d/README.md`](./changelog.d/README.md).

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
