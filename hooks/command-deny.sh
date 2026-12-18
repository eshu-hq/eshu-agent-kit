#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/command-deny.sh - PreToolUse hook for Bash. Refuses commands that
# repo rules forbid and only the harness can enforce:
#   - `grep` (use rg), `find` (use rg --files), `sleep >=60s` (use reactive
#     wakeup/schedule/watch_pull_request), `git stash` (all worktrees share one
#     stash stack), and `--no-verify` on git (fix the failing hook);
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
# lib/command-deny-rules.awk; its heredoc and arithmetic helpers in
# lib/command-deny-lex.awk.
#
# Scope: the soft rules (grep, find, sleep >=60s, git stash, --no-verify, Copilot review
# requests, subagent make pre-push/pre-pr) and the push-evasion rules apply to
# Eshu-family repos only (an `.agent-kit-version` ancestor, a kit checkout, or
# an eshu-hq origin remote), keyed off payload `cwd`. The owner-order forgery
# rules in lib/command-deny-guards.awk (owner-orders paths, eshu-review dir,
# git-dir aliasing, mint/attest calls, typed `push it`) run in every repo.
#
# Fail-open contract: exits 0 outside scope for Eshu-only rules, on missing
# python3/awk, on a missing
# lib/*.awk file (in scope it prints `command-deny: lib <file> missing; hard rules
# off` once on stderr, so a partial install is not silent), on
# unparseable stdin, on an empty command, and when KIT_COMMAND_DENY_OFF=1 or
# CLAUDE_HOOK_ALLOW=1 is set in the environment. As an assignment in front of
# a command (`CLAUDE_HOOK_ALLOW=1 git stash pop`) it waives that command only,
# never the segments after it.
# The owner-order guards in lib/command-deny-guards.awk (token paths, the mint
# hook, typed `push it` lines, push evasion) are not waived by that prefix; only
# the environment switches above turn them off, and those are the owner's.
set -uo pipefail

[ "${KIT_COMMAND_DENY_OFF:-0}" = "1" ] && exit 0
[ "${CLAUDE_HOOK_ALLOW:-0}" = "1" ] && exit 0
command -v python3 >/dev/null 2>&1 || exit 0
command -v awk >/dev/null 2>&1 || exit 0

payload="$(cat)"
[ -n "${payload}" ] || exit 0

# Cheap prefilter before spawning python3: this hook runs on every Bash call.
# It looks at the COMMAND string only, never the whole payload: the payload
# carries `cwd`, and a checkout whose path holds "eshu" or "find" would send every
# call down the slow path. The command is lifted out of the JSON with plain bash
# (the text still holds JSON escapes, which is why `\u` counts as a guard word).
# If it cannot be lifted, the whole payload is scanned: slower, never wrong.
# The guard words are matched on a copy with quotes and backslashes removed, so
# `owner\-order` and `"owner"-order` still reach the scanner, which dequotes.
# A glob or a substitution beside a writer also gets through: `own*`, `eshu-r?view`
# and `$(git rev-parse --git-common-dir)/*` name the token directory without
# spelling it.
json_command() { # sets CMD_TEXT to the raw JSON string value of tool_input.command
	local t="${payload#*\"command\"}" seg bs out="" n=0
	[ "${t}" != "${payload}" ] || return 1
	t="${t#"${t%%[![:space:]]*}"}"
	case "${t}" in :*) t="${t#:}" ;; *) return 1 ;; esac
	t="${t#"${t%%[![:space:]]*}"}"
	case "${t}" in \"*) t="${t#\"}" ;; *) return 1 ;; esac
	while [ "${n}" -lt 200 ]; do
		case "${t}" in *\"*) ;; *) return 1 ;; esac
		seg="${t%%\"*}"
		t="${t#*\"}"
		out+="${seg}"
		bs="${seg##*[!\\]}"
		if [ $((${#bs} % 2)) -eq 0 ]; then
			CMD_TEXT="${out}"
			return 0
		fi
		out+='"'
		n=$((n + 1))
	done
	return 1
}
CMD_TEXT="${payload}"
json_command || CMD_TEXT="${payload}"
flat="${CMD_TEXT//[\\\'\"]/}"
want=0
case "${CMD_TEXT}" in
*\\u*) want=1 ;;
esac
if [ "${want}" = 0 ]; then
	case "${flat}" in
	*grep* | *find* | *sleep* | *stash* | *no-verify* | *commit* | *pre-p* | *[Cc][Oo][Pp][Ii][Ll][Oo][Tt]* | *tmux*) want=1 ;;
	*[Pp][Uu][Ss][Hh]* | *[Oo][Ww][Nn][Ee][Rr]* | *[Ee][Ss][Hh][Uu]*) want=1 ;;
	*'$('* | *'`'* | *[*?[]* | *.[Gg][Ii][Tt]*)
		case "${flat}" in
		# A redirect or an interpreter writes a file with no writer word.
		*'>'* | *rm* | *mv* | *cp* | *ln* | *tee* | *dd* | *sort* | *curl* | *wget* | *sed* | *touch* | *install* | *tar* | *rsync* | *chmod* | *chown* | *chgrp* | *unlink* | *truncate* | *shred* | *ditto* | *mkdir* | *mktemp* | *unzip* | *scp* | *python* | *pypy* | *perl* | *ruby* | *node* | *deno* | *bun* | *php* | *lua* | *awk* | *sh\ -* | *bash* | *zsh* | *dash* | *ksh* | *eval* | *source* | *xargs*) want=1 ;;
		esac
		;;
	esac
fi
[ "${want}" = 1 ] || exit 0

AWK_DIR="$(dirname "${BASH_SOURCE[0]}")/lib"
AWK_SCRIPT="${AWK_DIR}/command-deny.awk"
AWK_LEX="${AWK_DIR}/command-deny-lex.awk"
AWK_RULES="${AWK_DIR}/command-deny-rules.awk"
AWK_GUARDS="${AWK_DIR}/command-deny-guards.awk"
# A missing lib file (a partial install) turns the scanner off: the hook fails open,
# and in scope it says so once on stderr (see below) so the gap is not silent.
missing=""
for f in "${AWK_SCRIPT}" "${AWK_LEX}" "${AWK_RULES}" "${AWK_GUARDS}"; do
	[ -f "${f}" ] || {
		missing="${f##*/}"
		break
	}
done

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
# Out of scope the soft rules stay silent, but the owner-order forgery rules
# still run: they name one path and three commands that mean nothing elsewhere.
scope=1
in_scope "${cwd}" || scope=0
if [ -n "${missing}" ]; then
	[ "${scope}" = 1 ] && printf 'command-deny: lib %s missing; hard rules off\n' "${missing}" >&2
	exit 0
fi

hint="$(printf '%s' "${cmd}" | awk -v is_subagent="${is_subagent}" -v in_scope="${scope}" -f "${AWK_SCRIPT}" -f "${AWK_LEX}" -f "${AWK_RULES}" -f "${AWK_GUARDS}" 2>/dev/null)" || exit 0
[ -n "${hint}" ] || exit 0

# A hint that starts with `!` comes from a guard no waiver opens: no override sentence.
case "${hint}" in
'!'*)
	printf 'command-deny: %s\n' "${hint#!}" >&2
	;;
*)
	printf 'command-deny: %s One-off override: prefix each command with CLAUDE_HOOK_ALLOW=1.\n' "${hint}" >&2
	;;
esac
exit 2
