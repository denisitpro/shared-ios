# Post-redesign wave 3: shared-ios assignment

> Status: living · Last verified: 2026-12-24 · Archive when: denisitpro/notixy-architecture#324 closes · [AI - claude-fable-5-2]

Read first: `notixy-architecture:docs/work/post-redesign/wave-3.md` (models, who runs which tests, task rules, clock, `batch-done:`). This file holds only what is specific to this repo.

## Goal

The host-liveness check follows D71 and the two open items of this library are closed; a version the two apps can pin exists.

## State

`main` c36d573. Four open issues; #6 waits for the owner and is not taken.

## Contracts

- D71 (`notixy-architecture:docs/decisions/`, find it through `INDEX.md`) is the rule: an unrecognised answer is a dead host. The code follows the ADR, the ADR is not edited.
- The public API of the package does not change shape; a change the apps would have to adapt to is a `fork:`.

## Tasks

1. #48, 30 min: an unrecognised 2xx or 3xx answer counts the host alive. Done when: a test with a block-page answer (200 with a foreign body, and a 3xx) is red before and green after, and the PR is merged. denisitpro/notixy-ios#673 is the same subject seen from the app: comment there with the PR and what the app gets after a pin bump; do not close it.
2. #37, 30 min: tests only.
3. A version tag after both are merged, by this repo's version rules (a library tag builds and deploys nothing). Done when: the tag is on `origin` and `batch-done:` names it as `X.Y.Z-shortsha`.

## Boundaries

- No pin bump in notixy-ios or sender-ios: next wave, after the integrator's gates.
- No `make test` of the whole package beyond the tests named in the PRs.

## Gate

None in this session: the integrator runs this repo's gate once at the end (`wave-3.md`).

## Reports to

Session `Post-redesign handoff-5 и handoff-6`.
