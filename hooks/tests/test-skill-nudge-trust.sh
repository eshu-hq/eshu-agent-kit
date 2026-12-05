#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/tests/test-skill-nudge-trust.sh - hermetic RED/GREEN tests for which
# repo `.agents/nudge-table.sh` hooks/skill-nudge.sh may source (#170): only the
# trusted project root's, compared by canonical path, plus its own linked git
# worktrees. A table that is skipped as untrusted leaves a telemetry event.
#
# The hook runs through its own `#!/bin/bash` shebang (macOS bash 3.2).
set -uo pipefail

unset KIT_GLOBAL_HOOK KIT_GLOBAL_PEER KIT_HARNESS CLAUDE_PROJECT_DIR
KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HOOK="${KIT}/hooks/skill-nudge.sh"
WORK="$(mktemp -d)"
SID="trust170-test-session"
SID12="${SID:0:12}"
cleanup() {
	rm -rf "${WORK}"
	rm -f "/tmp/claude-skill-loaded-${SID12}-"* "/tmp/claude-skill-override-${SID12}"
}
trap cleanup EXIT
export HOME="${WORK}/home"
mkdir -p "${HOME}"
XDG="${WORK}/xdg"
EVENTS="${XDG}/eshu-agent-kit/skills-usage.jsonl"

PASS=0
FAIL=0
ok() {
	PASS=$((PASS + 1))
	printf 'ok   %s\n' "$1"
}
no() {
	FAIL=$((FAIL + 1))
	printf 'FAIL %s\n' "$1" >&2
}

git_q() { git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }

# MAIN is a kit-pinned git repo whose table maps *.txt to a skill nobody has
# loaded and touches $NUDGE_SENT when it is sourced. The builtin table has no
# arm for *.txt, so "rc=2 and the sentinel exists" proves the repo table ran and
# "rc=0 and no sentinel" proves the builtin table alone was used.
MAIN="${WORK}/main"
mkdir -p "${MAIN}/.agents" "${MAIN}/nested"
git -C "${MAIN}" init -q
printf 'v0.0.0\n' >"${MAIN}/.agent-kit-version"
cat >"${MAIN}/.agents/nudge-table.sh" <<'TABLE'
touch "${NUDGE_SENT:?}"
nudge_ids_for() {
	case "$1" in
	*.txt) IDS="custom-skill" ;;
	esac
}
TABLE
printf 'x\n' >"${MAIN}/a.txt"
git -C "${MAIN}" add -A
git_q -C "${MAIN}" commit -q -m init
WT="${WORK}/wt"
git -C "${MAIN}" worktree add -q "${WT}" -b wt-branch 2>/dev/null
LINK="${WORK}/link"
ln -s "${MAIN}" "${LINK}"

# A foreign clone: its own table, and no relation to MAIN.
FOREIGN="${WORK}/foreign"
mkdir -p "${FOREIGN}/.agents"
git -C "${FOREIGN}" init -q
printf 'v0.0.0\n' >"${FOREIGN}/.agent-kit-version"
cp "${MAIN}/.agents/nudge-table.sh" "${FOREIGN}/.agents/nudge-table.sh"

# A forged worktree: its `.git` file names MAIN's real linked-worktree entry,
# but that entry's back-link points at WT, not at this directory.
FORGED="${WORK}/forged"
mkdir -p "${FORGED}/.agents"
printf 'v0.0.0\n' >"${FORGED}/.agent-kit-version"
cp "${MAIN}/.agents/nudge-table.sh" "${FORGED}/.agents/nudge-table.sh"
WTGIT="$(sed -n 's/^gitdir: //p' "${WT}/.git")"
printf 'gitdir: %s\n' "${WTGIT}" >"${FORGED}/.git"

edit_payload() { # <file_path>
	FP_ARG="$1" SID_ARG="${SID}" python3 -c 'import json,os; print(json.dumps({"session_id":os.environ["SID_ARG"],"tool_name":"Edit","tool_input":{"file_path":os.environ["FP_ARG"]}}))'
}

SENT="${WORK}/sentinel"
# trust_case <label> <want-rc> <want-sourced yes|no> <project-dir> <file>
trust_case() {
	local label="$1" want_rc="$2" want_src="$3" proj="$4" file="$5" rc=0 src=no
	rm -f "${SENT}"
	edit_payload "${file}" | CLAUDE_PROJECT_DIR="${proj}" NUDGE_SENT="${SENT}" XDG_DATA_HOME="${XDG}" \
		ESHU_SKILLS_TELEMETRY_OFF=0 "${HOOK}" >/dev/null 2>&1 || rc=$?
	[ -e "${SENT}" ] && src=yes
	if [ "${rc}" -eq "${want_rc}" ] && [ "${src}" = "${want_src}" ]; then
		ok "${label}"
	else
		no "${label} (want rc=${want_rc} sourced=${want_src}, got rc=${rc} sourced=${src})"
	fi
}
untrusted_events() { rg -c 'nudge-table-untrusted' "${EVENTS}" 2>/dev/null || echo 0; }

# The same project and file, written five ways: all must be one trusted root.
trust_case "project dir spelled exactly" 2 yes "${MAIN}" "${MAIN}/a.txt"
trust_case "CLAUDE_PROJECT_DIR is a symlink to the root" 2 yes "${LINK}" "${MAIN}/a.txt"
trust_case "edited file reached through a symlink path" 2 yes "${MAIN}" "${LINK}/a.txt"
trust_case "CLAUDE_PROJECT_DIR has a trailing slash" 2 yes "${MAIN}/" "${MAIN}/a.txt"
trust_case "CLAUDE_PROJECT_DIR is main/nested/.." 2 yes "${MAIN}/nested/.." "${MAIN}/a.txt"
trust_case "edited file path carries a nested/.. hop" 2 yes "${MAIN}" "${MAIN}/nested/../a.txt"
trust_case "edit in a linked worktree of the trusted project" 2 yes "${MAIN}" "${WT}/a.txt"
[ "$(untrusted_events)" = 0 ] && ok "trusted spellings record no untrusted-table event" ||
	no "trusted spellings record no untrusted-table event ($(untrusted_events))"

# An unrelated repo's table must never run, and the skip must be visible.
trust_case "unrelated repo's table is not sourced" 0 no "${MAIN}" "${FOREIGN}/a.txt"
[ "$(untrusted_events)" = 1 ] && ok "skipped table records one nudge-table-untrusted event" ||
	no "skipped table records one nudge-table-untrusted event ($(untrusted_events))"
trust_case "forged worktree pointer (back-link mismatch) is not trusted" 0 no "${MAIN}" "${FORGED}/a.txt"
[ "$(untrusted_events)" = 2 ] && ok "forged worktree records an untrusted event too" ||
	no "forged worktree records an untrusted event too ($(untrusted_events))"
trust_case "project dir that is not a kit root sources nothing" 0 no "/" "${MAIN}/a.txt"

# --- self-forged worktrees: the two checks a pointer file cannot satisfy ---
# mk_foreign <dir> -- a kit-pinned dir carrying the sentinel table.
mk_foreign() {
	mkdir -p "$1/.agents"
	printf 'v0.0.0\n' >"$1/.agent-kit-version"
	cp "${MAIN}/.agents/nudge-table.sh" "$1/.agents/nudge-table.sh"
}
# `..` escape: the .git file names MAIN/.git/worktrees/../../../f1gd, so the
# raw string starts with the trusted prefix but the real directory is
# ${WORK}/f1gd, which carries a self-consistent back-link to F1. Only
# canonicalizing the gitdir and then checking the prefix rejects it.
F1="${WORK}/f1"
mk_foreign "${F1}"
mkdir -p "${WORK}/f1gd"
printf '%s\n' "${F1}/.git" >"${WORK}/f1gd/gitdir"
# Spelled from the physical path: on macOS $TMPDIR sits behind a /var symlink,
# and a raw /var/... string would miss the prefix for the wrong reason.
MAIN_REAL="$(cd -P "${MAIN}" && pwd -P)"
printf 'gitdir: %s/.git/worktrees/../../../f1gd\n' "${MAIN_REAL}" >"${F1}/.git"
trust_case "worktree pointer escaping .git/worktrees via .. is not trusted" 0 no "${MAIN}" "${F1}/a.txt"

# Prefix lookalike: a real linked worktree of MAIN2, whose gitdir path starts
# with ${WORK}/main2/.git/worktrees/, beside the trusted ${WORK}/main.
MAIN2="${WORK}/main2"
mkdir -p "${MAIN2}"
git -C "${MAIN2}" init -q
mk_foreign "${MAIN2}"
git -C "${MAIN2}" add -A
git_q -C "${MAIN2}" commit -q -m init
WT2="${WORK}/wt-of-main2"
git -C "${MAIN2}" worktree add -q "${WT2}" -b wt2-branch 2>/dev/null
trust_case "worktree of a sibling repo (prefix lookalike) is not trusted" 0 no "${MAIN}" "${WT2}/a.txt"
trust_case "the sibling repo itself is not trusted" 0 no "${MAIN}" "${MAIN2}/a.txt"

# A Bash call that writes two foreign paths records one event, not one per path.
bash_payload() { # <cwd> <command>
	CWD_ARG="$1" CMD_ARG="$2" SID_ARG="${SID}" python3 -c 'import json,os; print(json.dumps({"session_id":os.environ["SID_ARG"],"tool_name":"Bash","cwd":os.environ["CWD_ARG"],"tool_input":{"command":os.environ["CMD_ARG"]}}))'
}
before="$(untrusted_events)"
rm -f "${SENT}"
bash_payload "${MAIN}" "echo a > ${FOREIGN}/one.txt; echo b > ${FOREIGN}/two.txt" |
	CLAUDE_PROJECT_DIR="${MAIN}" NUDGE_SENT="${SENT}" XDG_DATA_HOME="${XDG}" ESHU_SKILLS_TELEMETRY_OFF=0 "${HOOK}" >/dev/null 2>&1
after="$(untrusted_events)"
[ $((after - before)) -eq 1 ] && [ ! -e "${SENT}" ] && ok "one Bash call writing two foreign paths records one untrusted event" ||
	no "one Bash call writing two foreign paths records one untrusted event (got $((after - before)) new)"

# An unreadable .git must not leak a shell error and must not be trusted.
UNREAD="${WORK}/unreadable"
mk_foreign "${UNREAD}"
printf 'gitdir: %s\n' "${WTGIT}" >"${UNREAD}/.git"
chmod 000 "${UNREAD}/.git"
if [ "$(id -u)" -ne 0 ]; then
	rm -f "${SENT}"
	errs="$(edit_payload "${UNREAD}/a.txt" | CLAUDE_PROJECT_DIR="${MAIN}" NUDGE_SENT="${SENT}" XDG_DATA_HOME="${XDG}" ESHU_SKILLS_TELEMETRY_OFF=0 "${HOOK}" 2>&1 >/dev/null)"
	[ -z "${errs}" ] && [ ! -e "${SENT}" ] && ok "unreadable .git is untrusted and prints nothing to stderr" ||
		no "unreadable .git is untrusted and prints nothing to stderr (stderr: ${errs})"
	# The hook's shebang is /bin/bash, which on macOS is 3.2, where `local x`
	# is set to "". Run it under PATH bash too: on bash 5 an unassigned local is
	# unset and a failed read used to abort the hook under set -u (rc 1).
	rc=0
	errs="$(edit_payload "${UNREAD}/a.txt" | CLAUDE_PROJECT_DIR="${MAIN}" NUDGE_SENT="${SENT}" XDG_DATA_HOME="${XDG}" ESHU_SKILLS_TELEMETRY_OFF=0 bash "${HOOK}" 2>&1 >/dev/null)" || rc=$?
	[ "${rc}" -eq 0 ] && [ -z "${errs}" ] && ok "unreadable .git under PATH bash exits 0 silently" ||
		no "unreadable .git under PATH bash exits 0 silently (rc=${rc}, stderr: ${errs})"
	chmod 600 "${UNREAD}/.git"
	# The same for an unreadable worktree back-link (`gitdir` under .git/worktrees).
	chmod 000 "${WTGIT}/gitdir"
	rc=0
	errs="$(edit_payload "${FORGED}/a.txt" | CLAUDE_PROJECT_DIR="${MAIN}" NUDGE_SENT="${SENT}" XDG_DATA_HOME="${XDG}" ESHU_SKILLS_TELEMETRY_OFF=0 bash "${HOOK}" 2>&1 >/dev/null)" || rc=$?
	chmod 644 "${WTGIT}/gitdir"
	[ "${rc}" -eq 0 ] && [ -z "${errs}" ] && [ ! -e "${SENT}" ] && ok "unreadable worktree back-link is untrusted and exits 0 silently" ||
		no "unreadable worktree back-link is untrusted and exits 0 silently (rc=${rc}, stderr: ${errs})"
fi

# The table that runs is the one at the canonical path the trust check judged,
# not a re-resolution of the spelled root: a symlink swapped between the check
# and the source (a race) must not redirect the source. The table records its
# own source path, so a source taken through the link shows up as the link path.
MAIN3="${WORK}/main3"
mkdir -p "${MAIN3}/.agents"
git -C "${MAIN3}" init -q
printf 'v0.0.0\n' >"${MAIN3}/.agent-kit-version"
cat >"${MAIN3}/.agents/nudge-table.sh" <<'TABLE'
printf '%s\n' "${BASH_SOURCE[0]}" >"${NUDGE_SENT:?}"
nudge_ids_for() { :; }
TABLE
printf 'x\n' >"${MAIN3}/a.txt"
LINK3="${WORK}/link3"
ln -s "${MAIN3}" "${LINK3}"
MAIN3_REAL="$(cd -P "${MAIN3}" && pwd -P)"
rm -f "${SENT}"
edit_payload "${LINK3}/a.txt" | CLAUDE_PROJECT_DIR="${MAIN3}" NUDGE_SENT="${SENT}" XDG_DATA_HOME="${XDG}" \
	ESHU_SKILLS_TELEMETRY_OFF=1 "${HOOK}" >/dev/null 2>&1
src="$(cat "${SENT}" 2>/dev/null)"
[ "${src}" = "${MAIN3_REAL}/.agents/nudge-table.sh" ] && ok "the table is sourced from the canonical path the trust check judged" ||
	no "the table is sourced from the canonical path the trust check judged (sourced: ${src})"

printf '%s passed, %s failed\n' "${PASS}" "${FAIL}"
[ "${FAIL}" -eq 0 ]
