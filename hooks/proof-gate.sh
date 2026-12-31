#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/proof-gate.sh - PreToolUse static proof gate for `git push`,
# `gh pr create`, and body/title-editing `gh pr edit` across all eshu-hq/* repos.
#
# Runs zero tests (<1s): enforces reviewd proofreq parity, live-Postgres
# enrollment, removed SQL CTE references, untested source diffs, added Go
# escape hatches, PR title and body shape (`check-shape.sh --pr --title`),
# hot-path performance and observability markers (`pr-performance-evidence`),
# cited commit SHAs, and ## Proof rows.
#
# Fail-open contract: exits 0 outside Eshu-family repos, on missing python3,
# on non-push/non-PR commands, on --dry-run/--delete pushes, on PR edits that
# change neither body nor title, when no literal title is supplied (`--fill`,
# `--template`, `--web`, `--editor`, or dynamic `--title` expansions), on
# piped stdin (`--body-file -`) for body checks (diff checks still run), and
# when KIT_PROOF_GATE_OFF=1 or CLAUDE_HOOK_ALLOW=1 is set globally or as a
# command-segment prefix. Per-check waiver: KIT_PROOF_GATE_SKIP=<check>[,...].
set -uo pipefail

[ "${KIT_PROOF_GATE_OFF:-0}" = "1" ] && exit 0
[ "${CLAUDE_HOOK_ALLOW:-0}" = "1" ] && exit 0
command -v python3 >/dev/null 2>&1 || exit 0

payload="$(cat)"
[ -n "${payload}" ] || exit 0

# Fast-path skip before spawning python3: runs on every Bash tool call.
case "${payload}" in
*git*push* | *gh*pr*) ;;
*) exit 0 ;;
esac

LIBDIR="$(dirname "${BASH_SOURCE[0]}")/lib"
RUNNER="${LIBDIR}/proof-gate-parse.py"
[ -f "${RUNNER}" ] || exit 0

rc=0
sid="$(printf '%s' "${payload}" | python3 "${RUNNER}")" || rc=$?
if [ "${rc}" -eq 2 ]; then
	if [ -n "${sid}" ] && [ -f "${LIBDIR}/skills-insights-events.sh" ]; then
		# shellcheck source=hooks/lib/skills-insights-events.sh
		# shellcheck disable=SC1091
		. "${LIBDIR}/skills-insights-events.sh" 2>/dev/null || true
		command -v si_event >/dev/null 2>&1 && si_event "proof-gate-block" "${sid}"
	fi
	exit 2
fi

exit 0
