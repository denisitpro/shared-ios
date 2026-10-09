SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c

.PHONY: changelog

# changelog (#248 in finsumo): folds every pending changelog.d/<issue-number>.md fragment
# into CHANGELOG.md as a new top section, then deletes the fragments. See
# scripts/changelog-assemble.sh and changelog.d/README.md — fragments exist
# because two PRs both editing CHANGELOG.md's own `unreleased` section
# conflict on GitHub even though nothing in their actual work overlaps.
#   make changelog VERSION=1.3.0                    # DATE defaults to today
#   make changelog VERSION=1.3.0 DATE=2026-09-20     # backdate the heading
changelog:
	@if [ -z "$(VERSION)" ]; then \
		echo "usage: make changelog VERSION=x.y.z [DATE=YYYY-MM-DD]"; \
		exit 2; \
	fi; \
	if [ -n "$(DATE)" ]; then \
		./scripts/changelog-assemble.sh "$(VERSION)" "$(DATE)"; \
	else \
		./scripts/changelog-assemble.sh "$(VERSION)"; \
	fi
