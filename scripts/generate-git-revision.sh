#!/bin/sh
# Writes a Swift file holding the short git revision (`3c973eb`, or `3c973eb-dirty`
# when the working tree has changes, or `dev` outside a git checkout).
#
# Usage: generate-git-revision.sh <output.swift> <SymbolName> [repo-dir]
#   -> public let <SymbolName> = "3c973eb-dirty"
#
# Xcode.app rewrites string catalogs (Localizable.xcstrings, InfoPlist.xcstrings) whenever
# it opens or indexes the project, so every *.xcstrings is excluded from the dirty check
# (#543, shared-ios#42).
#
# Meant for an xcodegen `preBuildScripts` entry; see README. The output file is
# rewritten only when its content changes, and should be git-ignored so the
# generated file itself never makes the tree "dirty".
set -e

OUT="${1:?usage: generate-git-revision.sh <output.swift> <SymbolName> [repo-dir]}"
SYMBOL="${2:?usage: generate-git-revision.sh <output.swift> <SymbolName> [repo-dir]}"
REPO="${3:-.}"

HASH=$(git -C "$REPO" rev-parse --short HEAD 2>/dev/null || echo "dev")
if [ "$HASH" != "dev" ] && [ -n "$(git -C "$REPO" status --porcelain -- . ':(exclude)**/*.xcstrings' 2>/dev/null)" ]; then
  HASH="${HASH}-dirty"
fi

CONTENT="// Generated at build time by scripts/generate-git-revision.sh. Overwritten each build.
public let ${SYMBOL} = \"${HASH}\""

mkdir -p "$(dirname "$OUT")"
if [ "$(cat "$OUT" 2>/dev/null)" != "$CONTENT" ]; then
  printf '%s\n' "$CONTENT" > "$OUT"
fi
