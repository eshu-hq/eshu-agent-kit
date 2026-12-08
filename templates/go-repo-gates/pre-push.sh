#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# Starter pre-push gate for eshu-hq Go repositories.
#
# Runs the Layer 1-2 baseline before a push leaves the machine: gofmt,
# go vet, the starter golangci-lint config, and the dead-code verifier.
# Install with `cp templates/go-repo-gates/pre-push.sh .git/hooks/pre-push`
# (or wire the same commands into the repo's existing pre-push hook).
#
# Exit 0 when every gate passes, 1 naming the failing gate otherwise.
set -euo pipefail

if REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null)"; then
	cd "${REPO_ROOT}"
fi

fail() {
	printf 'pre-push go gates: FAIL %s\n' "$1" >&2
	exit 1
}

unformatted="$(gofmt -l . 2>/dev/null | grep -v '^$' || true)"
if [ -z "${unformatted}" ]; then
	printf 'pre-push go gates: gofmt clean\n'
else
	printf '%s\n' "${unformatted}" | head -n 20 >&2
	fail "gofmt (run gofmt -w on the files above)"
fi

go vet ./... || fail "go vet"
golangci-lint run ./... || fail "golangci-lint run"

deadcode_script="scripts/verify-go-deadcode.sh"
if [ -x "${deadcode_script}" ]; then
	bash "${deadcode_script}" || fail "verify-go-deadcode.sh"
else
	printf 'pre-push go gates: SKIP verify-go-deadcode.sh (missing %s)\n' "${deadcode_script}"
fi

printf 'pre-push go gates: PASS\n'
