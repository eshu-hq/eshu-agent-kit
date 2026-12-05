#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/command-deny.sh - PreToolUse hook for Bash. Refuses commands that
# repo rules forbid and only the harness can enforce:
#   - `grep` (use rg), `find` (use rg --files), `git stash` (all worktrees
#     share one stash stack), and `--no-verify` on git (fix the failing hook);
#   - Copilot review requests: `gh pr edit --add-reviewer`, `gh pr create
#     --reviewer`, and `gh api` writes to pulls/<n>/requested_reviewers whose
#     reviewers[] or team_reviewers[] value names copilot;
#   - `make pre-push` / `make pre-pr` / `make pre-pr-full` from a subagent
#     session (PreToolUse input carries `agent_id` only inside a subagent).
#
# A denied word counts only as the COMMAND word of a segment (line start or
# after | || && ; ( $( ` and after env assignments / sudo / xargs / command /
# exec). Words inside quotes, filenames, and arguments never match, so
# `rg find`, `git grep foo`, `echo grep`, and `cat find.txt` pass. The scan
# lives in lib/command-deny.awk; its git and gh rules in
# lib/command-deny-rules.awk.
#
# Scope: Eshu-family repos only (an `.agent-kit-version` ancestor, a kit
# checkout, or an eshu-hq origin remote), keyed off payload `cwd`. Everywhere
# else the hook is silent: the rules are Eshu's, not every kit user's.
#
# Fail-open contract: exits 0 outside scope, on missing python3/awk, on
# unparseable stdin, on an empty command, and when KIT_COMMAND_DENY_OFF=1 or
# CLAUDE_HOOK_ALLOW=1 is set in the environment. As an assignment in front of
# a command (`CLAUDE_HOOK_ALLOW=1 git stash pop`) it waives that command only,
# never the segments after it.
set -uo pipefail

[ "${KIT_COMMAND_DENY_OFF:-0}" = "1" ] && exit 0
[ "${CLAUDE_HOOK_ALLOW:-0}" = "1" ] && exit 0
command -v python3 >/dev/null 2>&1 || exit 0
command -v awk >/dev/null 2>&1 || exit 0

payload="$(cat)"
[ -n "${payload}" ] || exit 0

# Cheap prefilter before spawning python3: this hook runs on every Bash call.
case "${payload}" in
*grep* | *find* | *stash* | *no-verify* | *commit* | *pre-p* | *[Cc][Oo][Pp][Ii][Ll][Oo][Tt]*) ;;
*) exit 0 ;;
esac

AWK_DIR="$(dirname "${BASH_SOURCE[0]}")/lib"
AWK_SCRIPT="${AWK_DIR}/command-deny.awk"
AWK_RULES="${AWK_DIR}/command-deny-rules.awk"
[ -f "${AWK_SCRIPT}" ] && [ -f "${AWK_RULES}" ] || exit 0

# Line 1: 1 when the call comes from a subagent (agent_id present), else 0.
# Line 2: cwd. Remaining lines: the command.
parsed="$(printf '%s' "${payload}" | python3 -c '
import json, sys
d = json.load(sys.stdin)
ti = d.get("tool_input")
cmd = ti.get("command", "") if isinstance(ti, dict) else ""
cwd = d.get("cwd", "")
print(1 if d.get("agent_id") else 0)
print(cwd.replace("\n", "") if isinstance(cwd, str) else "")
print(cmd if isinstance(cmd, str) else "")
' 2>/dev/null)" || exit 0
case "${parsed}" in
*$'\n'*$'\n'*) ;;
*) exit 0 ;;
esac
is_subagent="${parsed%%$'\n'*}"
rest="${parsed#*$'\n'}"
cwd="${rest%%$'\n'*}"
cmd="${rest#*$'\n'}"
[ -n "${cmd}" ] || exit 0

# Eshu-family scope, decided from the payload cwd without running any code
# inside it (same rule as issue-shape-guard).
in_scope() {
	local dir="$1" remote="" remote_low=""
	if [ -z "${dir}" ] || [ ! -d "${dir}" ]; then
		dir="${PWD}"
	fi
	local walk="${dir}"
	while [ -n "${walk}" ] && [ "${walk}" != "/" ]; do
		[ -f "${walk}/.agent-kit-version" ] && return 0
		[ -f "${walk}/VERSION" ] && [ -d "${walk}/skills/eshu" ] && return 0
		walk="$(dirname "${walk}")"
	done
	remote="$(git -C "${dir}" config --get remote.origin.url 2>/dev/null || true)"
	remote_low="$(printf '%s' "${remote}" | tr '[:upper:]' '[:lower:]')"
	case "${remote_low}" in
	*[/:]eshu-hq/*) return 0 ;;
	esac
	return 1
}
in_scope "${cwd}" || exit 0

hint="$(printf '%s' "${cmd}" | awk -v is_subagent="${is_subagent}" -f "${AWK_SCRIPT}" -f "${AWK_RULES}" 2>/dev/null)" || exit 0
[ -n "${hint}" ] || exit 0

printf 'command-deny: %s One-off override: prefix each command with CLAUDE_HOOK_ALLOW=1.\n' "${hint}" >&2
exit 2
