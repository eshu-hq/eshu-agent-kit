#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# Starter dead-code gate for eshu-hq Go repositories.
#
# Fails when unreachable Go code ships: runs the `deadcode` static analyzer
# over the given packages, so a violation names the file and line to remove.
# Install the analyzer once with
# `go install golang.org/x/tools/cmd/deadcode@v0.53.0`.
#
# Usage: scripts/verify-go-deadcode.sh [PKG...]
# Exit 0 when no dead code is found, 1 with the offending symbols otherwise,
# 2 when the deadcode analyzer is not installed.
set -euo pipefail

PKGS=("$@")
if [ "${#PKGS[@]}" -eq 0 ]; then
	PKGS=("./...")
fi

if ! command -v deadcode >/dev/null 2>&1; then
	printf 'verify-go-deadcode: deadcode not installed (go install golang.org/x/tools/cmd/deadcode@v0.53.0)\n' >&2
	exit 2
fi

out="$(deadcode "${PKGS[@]}" 2>&1 || true)"
if [ -n "${out}" ]; then
	printf 'verify-go-deadcode: dead code found:\n%s\n' "${out}" >&2
	exit 1
fi
printf 'verify-go-deadcode: no dead code in %s\n' "${PKGS[*]}"
