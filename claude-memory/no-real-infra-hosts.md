---
name: no-real-infra-hosts
description: Never write real infrastructure hostnames into shared-ios (code, tests, docs, issues, PRs); placeholders only
metadata:
  type: feedback
---

Owner 2026-12-05: the problem is not the one grandfathered L7 default already in the tree — it is agents pasting live hosts into this shared package and into issue bodies forever after.

**Ban:** no real API / proxy / region hostnames in Sources, Tests, README, CHANGELOG, issues, PRs, commits. Use `example.com` / `example.org` / `proxy.example.net`. Apps inject real hosts.

**Grandfathered:** `L7Proxy.defaultBaseURL` stays until a deliberate issue removes it. Do not add another.

**Why it bites:** issue #33 named a live sender API host in the bug write-up; L7Proxy #11 shipped a production default. Shared building blocks must stay free of that.
