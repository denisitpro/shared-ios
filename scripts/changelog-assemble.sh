#!/usr/bin/env bash
# scripts/changelog-assemble.sh — folds changelog.d/ fragments into CHANGELOG.md
# when a version is cut, then deletes the folded fragments. See
# changelog.d/README.md for why fragments exist at all (finsumo#248): two PRs
# appending a line to CHANGELOG.md's own `unreleased` section conflict on
# GitHub even when nothing in their actual work overlaps, because GitHub's
# merge does not honour the .gitattributes merge=union driver that used to
# paper over this locally. A fragment is a whole new file per issue number,
# so two PRs can never collide on the same path.
#
# usage: scripts/changelog-assemble.sh <version> [date]
#   version   e.g. 1.3.0 — must not already have a heading in CHANGELOG.md.
#   date      YYYY-MM-DD, defaults to today.
#
# Refuses loudly and changes NOTHING (no partial write, no fragment deleted)
# if: there are no fragments to fold; a fragment's filename is not
# <digits>.md; two fragments claim the same issue number; a fragment is
# empty; or CHANGELOG.md already has a heading for the target version. A
# silent no-op here is the exact failure class finsumo#226 exists to prevent —
# every refusal below prints why and exits non-zero.

set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

fragments_dir="changelog.d"
changelog_path="CHANGELOG.md"

usage() {
    echo "usage: scripts/changelog-assemble.sh <version> [date]" >&2
    echo "  version   e.g. 1.3.0" >&2
    echo "  date      YYYY-MM-DD, defaults to today" >&2
    exit 2
}

if [ $# -lt 1 ] || [ $# -gt 2 ]; then
    usage
fi

version="$1"
date_str="${2:-$(date -u +%Y-%m-%d)}"

if ! [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "changelog-assemble: error: '$version' is not a X.Y.Z version" >&2
    exit 1
fi
if ! [[ "$date_str" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
    echo "changelog-assemble: error: '$date_str' is not a YYYY-MM-DD date" >&2
    exit 1
fi

if [ ! -f "$changelog_path" ]; then
    echo "changelog-assemble: error: $changelog_path not found" >&2
    exit 1
fi

# A duplicate heading would either silently double an already-released
# section or (worse) look like it worked while writing a second, ignored
# copy — refuse outright instead of guessing which one the caller meant.
version_escaped="$(printf '%s' "$version" | sed 's/[.[\*^$]/\\&/g')"
if grep -qE "^## ${version_escaped}( |\$)" "$changelog_path"; then
    echo "changelog-assemble: error: $changelog_path already has a '## $version' heading — refusing to write a duplicate" >&2
    exit 1
fi

if [ ! -d "$fragments_dir" ]; then
    echo "changelog-assemble: error: $fragments_dir/ does not exist" >&2
    exit 1
fi

fragment_files=()
while IFS= read -r -d '' f; do
    fragment_files+=("$f")
done < <(find "$fragments_dir" -maxdepth 1 -type f -name '*.md' ! -name 'README.md' -print0 | sort -z)

if [ "${#fragment_files[@]}" -eq 0 ]; then
    echo "changelog-assemble: error: no fragments in $fragments_dir/ (only README.md, or nothing at all) — nothing to cut" >&2
    exit 1
fi

# Validate every fragment BEFORE writing or deleting anything: filename
# shape, no duplicate issue numbers, no empty fragment. Two parallel arrays
# (not an associative array — macOS's default /bin/bash is 3.2, which has
# none) keep each fragment's issue number lined up with its path.
issue_numbers=()
fragment_paths=()
for f in "${fragment_files[@]}"; do
    base="$(basename "$f")"
    if ! [[ "$base" =~ ^([0-9]+)\.md$ ]]; then
        echo "changelog-assemble: error: $f does not match $fragments_dir/<issue-number>.md (digits only, no leading zeros) — refusing to touch anything" >&2
        exit 1
    fi
    n="${BASH_REMATCH[1]}"
    if [[ "$n" =~ ^0[0-9] ]]; then
        echo "changelog-assemble: error: $f has a leading zero in its issue number — refusing to touch anything" >&2
        exit 1
    fi
    if [ -z "$(tr -d '[:space:]' < "$f")" ]; then
        echo "changelog-assemble: error: $f is empty — refusing to touch anything" >&2
        exit 1
    fi
    issue_numbers+=("$n")
    fragment_paths+=("$f")
done

duplicate="$(printf '%s\n' "${issue_numbers[@]}" | sort -n | uniq -d | head -n1)"
if [ -n "$duplicate" ]; then
    echo "changelog-assemble: error: issue #$duplicate has more than one fragment in $fragments_dir/ — refusing to touch anything" >&2
    exit 1
fi

# Numeric ascending order for output — filenames alone do not sort
# numerically ("10.md" sorts before "9.md" alphabetically).
IFS=$'\n' sorted_issues=($(printf '%s\n' "${issue_numbers[@]}" | sort -n))
unset IFS

# Look up a fragment's path by issue number. issue_numbers/fragment_paths
# stay in filesystem-listing order; sorted_issues (numeric order) is only
# ever used to drive iteration, via this lookup.
path_for_issue() {
    local want="$1" i
    for i in "${!issue_numbers[@]}"; do
        if [ "${issue_numbers[$i]}" = "$want" ]; then
            printf '%s' "${fragment_paths[$i]}"
            return 0
        fi
    done
    return 1
}

# Indent continuation lines to 2 spaces under the bullet. If a line is
# already indented with 2+ spaces, leave it alone (fragment already wrote its
# own indentation). Blank lines stay blank (never add spaces to a blank line).
indent_continuation() {
    local line
    # `|| [ -n "$line" ]` is required: $rest (the caller's input) came through
    # a command substitution, which always strips ALL trailing newlines —
    # so this function's stdin never ends in \n, `read` returns non-zero on
    # the final line, and a bare `while read line; do ...; done` silently
    # skips running the loop body for that populated-but-unterminated last
    # line. Every fragment's last continuation line was dropped from the
    # assembled CHANGELOG.md section until this was caught (finsumo#286).
    while IFS= read -r line || [ -n "$line" ]; do
        # Blank line: output as-is (completely empty)
        if [ -z "$line" ]; then
            printf '\n'
        # Line already starts with 2+ spaces: output as-is
        elif [[ "$line" =~ ^[[:space:]][[:space:]] ]]; then
            printf '%s\n' "$line"
        # Line starts with one space or non-space: prepend 2 spaces
        else
            printf '  %s\n' "$line"
        fi
    done
}

# Find the insertion point: the file's first "## " heading. Everything above
# it is the header prose describing the mechanism (untouched); the new
# section goes directly above that first heading, becoming the newest entry
# in this append-only, newest-first file.
insert_at="$(grep -n '^## ' "$changelog_path" | head -n1 | cut -d: -f1 || true)"
if [ -z "$insert_at" ]; then
    echo "changelog-assemble: error: could not find an existing '## ' heading in $changelog_path to insert before" >&2
    exit 1
fi

section_file="$(mktemp)"
tmp_changelog="$(mktemp)"
cleanup() { rm -f "$section_file" "$tmp_changelog"; }
trap cleanup EXIT

{
    printf '## %s — %s\n\n' "$version" "$date_str"
    first=1
    for n in "${sorted_issues[@]}"; do
        f="$(path_for_issue "$n")"
        [ "$first" -eq 1 ] || printf '\n'
        first=0
        first_line="$(head -n1 "$f")"
        printf -- '- #%s — %s\n' "$n" "$first_line"
        rest="$(tail -n +2 "$f")"
        if [ -n "$rest" ]; then
            printf '%s' "$rest" | indent_continuation
        fi
    done
} > "$section_file"

# Verify that the assembled section has proper indentation: every non-blank
# line that's not a heading or bullet must start with 2 spaces. This guard
# prevents a silent drift from the house style.
verify_indentation() {
    local line lineno=0
    while IFS= read -r line; do
        lineno=$((lineno + 1))
        # Skip heading and blank lines
        if [[ "$line" =~ ^## ]] || [ -z "$line" ]; then
            continue
        fi
        # Skip bullet lines
        if [[ "$line" =~ ^- ]]; then
            continue
        fi
        # Continuation line must start with exactly 2 spaces
        case "$line" in
            '  '*)  # starts with 2 spaces, followed by anything
                continue
                ;;
            ' '*)   # starts with 1 space (error: should be 2)
                echo "changelog-assemble: error: line $lineno has 1 space indentation (need 2): '$line'" >&2
                return 1
                ;;
            *)      # no leading space (error)
                echo "changelog-assemble: error: line $lineno has no indentation (need 2 spaces): '$line'" >&2
                return 1
                ;;
        esac
    done < "$section_file"
    return 0
}

if ! verify_indentation; then
    echo "changelog-assemble: error: section indentation check failed — refusing to write" >&2
    exit 1
fi

{
    head -n "$((insert_at - 1))" "$changelog_path"
    cat "$section_file"
    printf '\n'
    tail -n "+${insert_at}" "$changelog_path"
} > "$tmp_changelog"

mv "$tmp_changelog" "$changelog_path"

for n in "${sorted_issues[@]}"; do
    rm -f "$(path_for_issue "$n")"
done

echo "changelog-assemble: folded ${#sorted_issues[@]} fragment(s) into $changelog_path as '## $version — $date_str' (issues: ${sorted_issues[*]})"
