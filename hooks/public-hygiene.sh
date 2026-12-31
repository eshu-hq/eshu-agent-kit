#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/public-hygiene.sh - PreToolUse static public-hygiene guard for
# `git commit` and `git push` across all eshu-hq/* repos.
#
# Sub-second (<1s), zero tests: blocks internal sprint codes, raw tracker
# leaks in public docs/dashboards/workflows, and AI-session jargon on added
# lines before they enter history or remote branches.
#
# Fail-open contract: exits 0 outside eshu-hq/* repos (unless
# KIT_PUBLIC_HYGIENE_FORCE=1), on missing python3, on non-commit/non-push
# commands, on --dry-run/--delete pushes or --dry-run commits, and when
# KIT_PUBLIC_HYGIENE_OFF=1 or CLAUDE_HOOK_ALLOW=1 is set globally or as a
# command-segment prefix.
set -uo pipefail

[ "${KIT_PUBLIC_HYGIENE_OFF:-0}" = "1" ] && exit 0
[ "${CLAUDE_HOOK_ALLOW:-0}" = "1" ] && exit 0
command -v python3 >/dev/null 2>&1 || exit 0

payload="$(cat)"
[ -n "${payload}" ] || exit 0

# Fast-path skip before spawning python3: runs on every Bash tool call.
case "${payload}" in
*git*push* | *git*commit*) ;;
*) exit 0 ;;
esac

LIBDIR="$(dirname "${BASH_SOURCE[0]}")/lib"
RUNNER="${LIBDIR}/public-hygiene-check.py"
[ -f "${RUNNER}" ] || exit 0

rc=0
sid="$(printf '%s' "${payload}" | python3 "${RUNNER}" --mode hook)" || rc=$?
if [ "${rc}" -eq 2 ]; then
	if [ -n "${sid}" ] && [ -f "${LIBDIR}/skills-insights-events.sh" ]; then
		# shellcheck source=hooks/lib/skills-insights-events.sh
		# shellcheck disable=SC1091
		. "${LIBDIR}/skills-insights-events.sh" 2>/dev/null || true
		command -v si_event >/dev/null 2>&1 && si_event "public-hygiene-block" "${sid}"
	fi
	exit 2
fi

exit 0
