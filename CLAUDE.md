# CLAUDE.md

Guidance for Claude Code (and any contributor) working in this repository.

## Project

Shared iOS Swift package (`SharedIOS`) for the owner's apps. Private repo
`denisitpro/shared-ios`. See `README.md` for the API and how apps adopt it.

- **Stack**: Swift 6 language mode, strict concurrency. No third-party
  dependencies. iOS 26 + macOS 26 (macOS only so `swift test` runs on the Mac).
- One `Package.swift`; one library product per module (`RegionDetection`,
  `BuildInfo`, `TimeZonePicker`, `L7Proxy`, `RegionalEndpoints`, `BackupFolder`, `AppLock`, `RateHub`), each with its own Swift Testing test target (`import Testing`).
  A new module ships with tests.
- Network and system access is injectable (closures/protocols); tests never
  touch the network.
- App-specific things (hosts, copy strings, colours, accessibility ids, Keychain
  service names, preference keys) stay in the app and are injected.
- **No real infra hostnames in this repo.** Sources, Tests, README, CHANGELOG,
  issue bodies, PR bodies and commit messages use placeholders only
  (`example.com`, `example.org`, `proxy.example.net`). Live API / proxy / region
  hosts belong in the apps. A live incident write-up redacts the hostname; do
  not paste any production host "for context". Existing
  `L7Proxy.defaultBaseURL` is grandfathered until a deliberate issue removes it;
  do not add more defaults or examples that name real hosts.
- Apps adopt the package in their own repos and PRs, never from here.
- Releases are semver git tags: every release gets the package tag `X.Y.Z`
  (SwiftPM resolves only this; apps pin with `from:`) plus one `<module>-X.Y.Z`
  tag for each module that changed in that release, on the same commit. Module
  prefixes: `timezone` (TimeZonePicker), `region` (RegionDetection), `buildinfo`
  (BuildInfo), `l7proxy` (L7Proxy), `regional` (RegionalEndpoints), `backupfolder` (BackupFolder), `applock` (AppLock), `ratehub` (RateHub). A module's latest `<module>-*` tag is the last package version
  where it changed. Tags are created only on the owner's explicit go for that
  release; never move or delete a tag.

## Build & test

```sh
swift build && swift test
# iOS compile check for the SwiftUI views:
xcodebuild -scheme <module> -destination 'generic/platform=iOS Simulator' build
```

Run the suite once per finished batch of work, not after every edit. Capture
output to a file (`> run.log 2>&1`) and watch progress; a run with no finished
test for a few minutes is a hang — kill it and name the test. Never make a
failing test green by loosening it; find out why it fails.

A test that needs `UserDefaults` leases a suite with `TestDefaults.make()` (`Tests/TestSupport`) and never names
one with a UUID: each unique written domain leaves a handle in cfprefsd and an orphan plist, and on a device about
250 of them break every UI run until a reboot (#37).

## Changelog

Every PR that changes the product adds ONE new file, `changelog.d/<issue-number>.md` (see
`changelog.d/README.md`), in that same PR; never edit `CHANGELOG.md` directly and never wait for the tag. When
the owner cuts a release, `make changelog VERSION=x.y.z` (`scripts/changelog-assemble.sh`) folds the pending
fragments into `CHANGELOG.md` and deletes them. Same mechanism as finsumo (owner standard for all stacks).

## GitHub conventions

- **Issues**: every nontrivial change starts from a GitHub issue
  (`gh issue create`: what / why / done-when). Labels: `bug`, `feature`,
  `idea`, `documentation`.
- **Branches**: `<issue-number>-<short-kebab-description>` (e.g.
  `4-claude-rules`); no `feat/`-style prefix, no slashes.
- **Commits**: Conventional Commits — `type(scope): description`
  (`feat`/`fix`/`docs`/`refactor`/`test`). Multi-line body explains WHY.
  Reference issues (`Closes #N` / `Refs #N`).
- **PRs**: the assistant opens its PRs itself and merges them itself
  (`gh pr merge --merge --delete-branch` once work is done, `swift build && swift test` green,
  and `mergeStateStatus` CLEAN), without asking and without waiting for the
  owner — standing permission from the owner 2026-10-06, same as in finsumo.
  Never push straight to `main`. If a tool permission check denies
  `gh pr merge`, do not work around it: report the open PR.
- Every commit message body and PR description ends with a final attribution
  line: `[AI - <model-id>]` (e.g. `[AI - claude-sonnet-5-5]`), placed before the
  harness trailer block.

## House rules

- Chat with the owner in Russian; all code, comments, docs, commit messages and
  PR text in English.
- Per-project Claude memory lives in `claude-memory/` (indexed by
  `MEMORY.md`) and is committed in the same PR as the work it belongs to.
- Keep docs minimal: `README.md` owns the API and adoption steps; if a docs
  directory is ever needed, start it with a `docs/README.md` index and record
  important decisions there in the same PR as the change.
