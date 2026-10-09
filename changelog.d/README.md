# changelog.d/ — pending changelog fragments

Every PR that changes the product adds ONE file here, `changelog.d/<issue-number>.md`,
instead of editing `CHANGELOG.md` directly. `scripts/changelog-assemble.sh` folds these
fragments into `CHANGELOG.md` — as a new top section — when a version is cut, then
deletes them.

## Why fragments instead of a shared `unreleased` section

`CHANGELOG.md` used to carry a top `unreleased` section that every in-flight PR
appended a line to. Two PRs editing that section conflict on GitHub even when their
lines don't overlap: `merge=union` resolves it cleanly on a contributor's own machine,
but **GitHub's own merge does not honour `.gitattributes` merge drivers**, so the PR
page paints CONFLICTING anyway (finsumo#248). A fragment file is unique to its own issue
number, so two PRs can never write the same path and there is nothing left for a merge
to get wrong.

## Filename and content

- Filename: `<issue-number>.md` — digits only, no leading zeros (e.g. `249.md` for
  issue #249). One fragment per issue.
- Content: the entry's prose exactly as it would read after `- #NN — ` in
  `CHANGELOG.md`, but WITHOUT that leading marker — the filename supplies the issue
  number, and the assembler prepends `- #NN — ` to the fragment's first line when it
  folds it in. A multi-line entry continues the way existing `CHANGELOG.md` bullets do
  (indented continuation lines); the assembler does not reformat or reflow a fragment's
  body, only its first line.
- A PR spanning several issues (a merge PR, a multi-issue branch) still writes one
  fragment, named for whichever issue it closes or best represents the change — the
  fragment's own text can still read `#216, #202 — ...` the way multi-issue
  `CHANGELOG.md` bullets already do.
- This `README.md` is never folded — the assembler skips it explicitly.

## Cutting a version

```sh
make changelog VERSION=1.3.0
# or, to backdate the heading:
make changelog VERSION=1.3.0 DATE=2026-09-20
```

This folds every fragment in `changelog.d/` into a new `## 1.3.0 — <date>` section at
the top of `CHANGELOG.md`, one bullet per fragment ordered by issue number, then
deletes the folded fragments. `DATE` defaults to today. It refuses — and changes
nothing — if there are no fragments to fold, if a fragment's filename doesn't match
`<digits>.md`, or if `CHANGELOG.md` already has a heading for that version. See
`scripts/changelog-assemble.sh` for the exact rules.

## The rule this replaces

The house rule is unchanged in substance (see `CLAUDE.md`): the entry is still written
in the SAME PR as the work it describes, never deferred to tag time. Only the file it
is written to changed — a fragment here, not a line in `CHANGELOG.md` itself.
