---
name: merge-permission-shared-ios
description: In shared-ios the owner allows me to open and merge my own PRs (2026-10-06); overrides the global "only the owner merges"
metadata:
  type: feedback
---

On 2026-10-06 the owner allowed me to open and merge my own PRs in `denisitpro/shared-ios`, same as in finsumo. No need to ask or wait.

**Why:** so my work is not blocked on the owner.
**How to apply:** after `swift build && swift test` is green and `mergeStateStatus` is CLEAN, `gh pr merge --squash`; never push straight to `main`. If a tool permission check denies the merge, do not work around it — report the open PR. Tags stay the owner's.
