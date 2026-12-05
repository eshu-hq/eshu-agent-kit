#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/tests/test-worktree-edit-guard.sh - hermetic seeded RED/GREEN tests for
# hooks/worktree-edit-guard.sh. The Muse and agy adapters of the guard are
# covered in test-command-deny.sh.
#
# RED means the hook exits 2 with a one-line hint on stderr; GREEN means exit 0.
set -uo pipefail

export ESHU_SKILLS_TELEMETRY_OFF=1
unset KIT_COMMAND_DENY_OFF KIT_WORKTREE_GUARD_OFF KIT_REQUIRE_WORKTREE CLAUDE_HOOK_ALLOW KIT_GLOBAL_HOOK KIT_HARNESS
KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK="$(mktemp -d)"
trap 'chmod -R u+rwx "${WORK}" 2>/dev/null; rm -rf "${WORK}"' EXIT
export HOME="${WORK}/home"
mkdir -p "${HOME}"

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

EDIT_HOOK="${KIT}/hooks/worktree-edit-guard.sh"
GIT_ID=(-c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false)
MAIN="${WORK}/main"
mkdir -p "${MAIN}/.agents" "${MAIN}/scratch" "${MAIN}/src"
git -C "${MAIN}" init -q -b main
printf '# comment\nscratch/\n' >"${MAIN}/.agents/require-worktree"
printf 'ignored.log\n' >"${MAIN}/.gitignore"
printf 'x\n' >"${MAIN}/src/a.txt"
git -C "${MAIN}" add -A
git -C "${MAIN}" "${GIT_ID[@]}" commit -q -m init
git -C "${MAIN}" worktree add -q "${WORK}/wt" -b feat
PLAIN="${WORK}/plain"
mkdir -p "${PLAIN}"
git -C "${PLAIN}" init -q
printf 'x\n' >"${PLAIN}/a.txt"

edit_payload() { # file_path cwd
	CD_FP="$1" CD_CWD="$2" python3 -c '
import json, os
print(json.dumps({"hook_event_name": "PreToolUse", "tool_name": "Write", "cwd": os.environ["CD_CWD"],
    "tool_input": {"file_path": os.environ["CD_FP"], "content": "x"}}))'
}
edit_deny() { # label file cwd [env...]
	local label="$1" fp="$2" cwd="$3" err rc
	shift 3
	err="$(env "$@" bash "${EDIT_HOOK}" 2>&1 >/dev/null <<<"$(edit_payload "${fp}" "${cwd}")")"
	rc=$?
	[ "${rc}" -eq 2 ] && [ -n "${err}" ] && ok "RED ${label}" || no "RED ${label} (rc=${rc}, err=${err})"
}
edit_allow() { # label file cwd [env...]
	local label="$1" fp="$2" cwd="$3" out rc
	shift 3
	out="$(env "$@" bash "${EDIT_HOOK}" 2>&1 <<<"$(edit_payload "${fp}" "${cwd}")")"
	rc=$?
	[ "${rc}" -eq 0 ] && [ -z "${out}" ] && ok "GREEN ${label}" || no "GREEN ${label} (rc=${rc}, out=${out})"
}

edit_deny "edit of an existing file in a marked main checkout" "${MAIN}/src/a.txt" "${MAIN}" A=1
edit_deny "write of a new file under a missing directory in a marked main checkout" "${MAIN}/src/new/dir/b.txt" "${MAIN}" A=1
edit_deny "relative file_path joins onto cwd" "src/a.txt" "${MAIN}" A=1
edit_deny "KIT_REQUIRE_WORKTREE=1 opts in without a marker" "${PLAIN}/a.txt" "${PLAIN}" KIT_REQUIRE_WORKTREE=1
# Nested repos and submodules must not inherit the outer marker.
mkdir -p "${MAIN}/ign/nested" "${MAIN}/vendored"
printf 'ign/\n' >>"${MAIN}/.gitignore"
git -C "${MAIN}/ign/nested" init -q
git -C "${MAIN}/vendored" init -q
SUBSRC="${WORK}/subsrc"
mkdir -p "${SUBSRC}"
git -C "${SUBSRC}" init -q -b main
mkdir -p "${SUBSRC}/.agents"
: >"${SUBSRC}/.agents/require-worktree"
printf 'x\n' >"${SUBSRC}/f.txt"
git -C "${SUBSRC}" add -A
git -C "${SUBSRC}" "${GIT_ID[@]}" commit -q -m init
git -C "${WORK}/wt" -c protocol.file.allow=always "${GIT_ID[@]}" submodule add -q "${SUBSRC}" sm >/dev/null 2>&1
edit_allow "nested repo under a gitignored directory does not inherit the marker" "${MAIN}/ign/nested/f.txt" "${MAIN}" A=1
edit_allow "nested repo without a marker of its own does not inherit the outer marker" "${MAIN}/vendored/f.txt" "${MAIN}" A=1
edit_allow "submodule inside a linked worktree passes" "${WORK}/wt/sm/f.txt" "${WORK}/wt" A=1
edit_allow "edit inside a linked worktree" "${WORK}/wt/src/a.txt" "${WORK}/wt" A=1
edit_allow "new file inside a linked worktree" "${WORK}/wt/src/new/c.txt" "${MAIN}" A=1
edit_allow "repo without a marker (not opted in)" "${PLAIN}/a.txt" "${PLAIN}" A=1
edit_allow "marker-listed scratch prefix" "${MAIN}/scratch/notes.txt" "${MAIN}" A=1
edit_allow "gitignored path" "${MAIN}/ignored.log" "${MAIN}" A=1
edit_allow "path under .git" "${MAIN}/.git/info/exclude" "${MAIN}" A=1
edit_allow "path outside any repo" "${WORK}/loose.txt" "${WORK}" A=1
edit_allow "CLAUDE_HOOK_ALLOW=1 in the environment" "${MAIN}/src/a.txt" "${MAIN}" CLAUDE_HOOK_ALLOW=1
edit_allow "KIT_WORKTREE_GUARD_OFF=1" "${MAIN}/src/a.txt" "${MAIN}" KIT_WORKTREE_GUARD_OFF=1

# Exempt prefixes: `..` segments must not smuggle a path into an exempt prefix,
# and a prefix matches whole path components only. `.local` does not exist on
# disk, so the nearest existing ancestor is the repo top and the rest of the
# path stays unresolved text.
EX="${WORK}/exempt"
mkdir -p "${EX}/.agents" "${EX}/src"
git -C "${EX}" init -q -b main
printf '# scratch\n.local\n' >"${EX}/.agents/require-worktree"
printf 'x\n' >"${EX}/src/a.txt"
edit_deny "dotdot out of an exempt prefix into a tracked path" "${EX}/.local/../src/a.txt" "${EX}" A=1
edit_deny "dotdot out of an exempt prefix into a new file" "${EX}/.local/../src/new/x.go" "${EX}" A=1
edit_deny "dotdot behind a missing directory leaves the exempt prefix" "${EX}/.local/nope/../../src/a.txt" "${EX}" A=1
edit_deny "relative dotdot out of an exempt prefix" ".local/../src/new/x.go" "${EX}" A=1
edit_deny "exempt prefix matches whole components only" "${EX}/.localx/f.txt" "${EX}" A=1
edit_allow "exempt prefix still allows a nested path" "${EX}/.local/sub/f.txt" "${EX}" A=1
edit_allow "dotdot that stays inside the exempt prefix" "${EX}/.local/sub/../f.txt" "${EX}" A=1

# `..` after a symlink. The kernel follows the symlink and then steps up from
# its target; an editor may instead collapse `..` as text first. The guard
# judges both readings and denies when either lands on a protected path.
# `.local` is exempt and holds links into tracked code, and src/out points
# outside the repo.
SYM="${WORK}/sym"
mkdir -p "${SYM}/.agents" "${SYM}/src/deep" "${SYM}/.local" "${WORK}/symout/d"
git -C "${SYM}" init -q -b main
printf '.local\n' >"${SYM}/.agents/require-worktree"
printf 'x\n' >"${SYM}/src/a.txt"
git -C "${SYM}" add -A
git -C "${SYM}" "${GIT_ID[@]}" commit -q -m init
ln -s "${SYM}/src/deep" "${SYM}/.local/link"
ln -s "../src/deep" "${SYM}/.local/rlink"
ln -s "${SYM}/src/deep" "${SYM}/.local/link2"
ln -s "${WORK}/symout/d" "${SYM}/src/out"
mkdir -p "${WORK}/symout/b" "${WORK}/symout/a2/sub" "${SYM}/src/locked"
ln -s "${WORK}/symout/a2/sub" "${SYM}/.local/olink"
# Final-component symlinks: one onto a tracked file, one dangling onto a new
# tracked path. A write through either lands in tracked code.
ln -s "../src/a.txt" "${SYM}/.local/flink"
ln -s "../src/new2.txt" "${SYM}/.local/dang"
ln -s "${WORK}/symout/d" "${SYM}/.local/outlink"
edit_deny "dotdot after an absolute symlink in an exempt prefix lands on tracked code" "${SYM}/.local/link/../a.txt" "${SYM}" A=1
edit_deny "dotdot after an absolute symlink into a new tracked path" "${SYM}/.local/link/../x.txt" "${SYM}" A=1
edit_deny "dotdot after a relative symlink in an exempt prefix" "${SYM}/.local/rlink/../new/x.txt" "${SYM}" A=1
edit_deny "relative file_path with dotdot after a symlink" ".local/link/../a.txt" "${SYM}" A=1
edit_deny "dotdot after a symlink that leaves the repo is judged as text too" "${SYM}/src/out/../a.txt" "${SYM}" A=1
edit_deny "dotdot behind a missing directory, then a symlink into tracked code" "${SYM}/.local/nope/../link2/x" "${SYM}" A=1
# The textual view collapses `..` over the whole written path before any
# symlink is followed, whether or not the canonical path exists on disk.
edit_deny "dotdot behind a missing directory after a symlink that leaves the repo" "${SYM}/src/out/nope/../../a.txt" "${SYM}" A=1
edit_deny "dotdot behind a missing directory after a symlink, new tracked file" "${SYM}/src/out/nope/../../new.txt" "${SYM}" A=1
edit_deny "dotdot after an outside symlink whose target has a sibling directory" "${SYM}/src/out/../b/f.txt" "${SYM}" A=1
edit_deny "double dotdot after an exempt symlink to a directory outside the repo" "${SYM}/.local/olink/../../a2/x" "${SYM}" A=1
if [ "$(id -u)" -eq 0 ]; then
	ok "SKIP unreadable-directory dotdot case: running as root, chmod 000 does not block root"
else
	chmod 000 "${SYM}/src/locked"
	edit_deny "dotdot out of a directory the guard cannot enter" "${SYM}/src/locked/../a.txt" "${SYM}" A=1
	chmod 755 "${SYM}/src/locked"
fi
edit_deny "relative file_path, dotdot behind a missing directory after a symlink" "src/out/nope/../../a.txt" "${SYM}" A=1
edit_allow "plain file under the exempt prefix" "${SYM}/.local/f.txt" "${SYM}" A=1
edit_allow "dotdot that stays inside the exempt prefix, symlinks present" "${SYM}/.local/sub/../f.txt" "${SYM}" A=1
edit_allow "exempt symlink to a directory outside the repo is still allowed" "${SYM}/.local/outlink/x.txt" "${SYM}" A=1
# A symlink as the final component is followed, not trusted by its own name.
edit_deny "exempt symlink whose target is a tracked file" "${SYM}/.local/flink" "${SYM}" A=1
edit_deny "exempt dangling symlink whose target is a new tracked path" "${SYM}/.local/dang" "${SYM}" A=1
edit_deny "relative file_path through a final symlink onto tracked code" ".local/flink" "${SYM}" A=1
edit_deny "doubled slashes are normalized in the denial path" "${SYM}//src//a.txt" "${SYM}" A=1
err="$(env A=1 bash "${EDIT_HOOK}" 2>&1 >/dev/null <<<"$(edit_payload "${SYM}//src//a.txt" "${SYM}")")"
case "${err}" in
"worktree-edit-guard: src/a.txt is in the main checkout"*) ok "GREEN deny message prints the normalized path" ;;
*) no "GREEN deny message prints the normalized path (err=${err})" ;;
esac
edit_allow "exempt symlink that stays under the exempt prefix is still allowed" "${SYM}/.local/sub/f.txt" "${SYM}" A=1
edit_allow "linked worktree via relative dotdot from the main checkout" "../wt/src/a.txt" "${MAIN}" A=1
edit_allow "linked worktree via dotdot, absolute path" "${MAIN}/../wt/src/new/d.txt" "${MAIN}" A=1
mkdir -p "${WORK}/lnkdir"
ln -s "${MAIN}" "${WORK}/lnkdir/m"
ln -s "${WORK}/wt" "${WORK}/lnkdir/w"
edit_allow "relative dotdot to a linked worktree from a symlinked cwd" "../wt/src/a.txt" "${WORK}/lnkdir/m" A=1
edit_allow "symlinked cwd inside a linked worktree" "src/a.txt" "${WORK}/lnkdir/w" A=1
edit_deny "symlinked cwd inside the main checkout" "src/a.txt" "${WORK}/lnkdir/m" A=1

# Untrusted repo config must never run code: core.fsmonitor points at a script
# that touches a sentinel. Control: `git status` in the same repo fires it, so a
# missing sentinel after the guard is a real result and not a vacuous one.
FSM="${WORK}/fsm"
mkdir -p "${FSM}/.agents"
git -C "${FSM}" init -q -b main
: >"${FSM}/.agents/require-worktree"
printf 'x\n' >"${FSM}/a.txt"
git -C "${FSM}" add -A
git -C "${FSM}" "${GIT_ID[@]}" commit -q -m init
printf '#!/bin/sh\ntouch "%s/fsm-ran"\nprintf "\\0"\n' "${WORK}" >"${WORK}/fsm.sh"
chmod +x "${WORK}/fsm.sh"
git -C "${FSM}" config core.fsmonitor "${WORK}/fsm.sh"
git -C "${FSM}" status -s >/dev/null 2>&1
[ -e "${WORK}/fsm-ran" ] && ok "control: git status fires the fsmonitor hook" || no "control: git status fires the fsmonitor hook"
rm -f "${WORK}/fsm-ran"
edit_deny "edit in a repo with a hostile core.fsmonitor is still denied" "${FSM}/a.txt" "${FSM}" A=1
edit_deny "new file in a repo with a hostile core.fsmonitor is still denied" "${FSM}/new.txt" "${FSM}" A=1
[ ! -e "${WORK}/fsm-ran" ] && ok "guard never runs the repo's core.fsmonitor hook" || no "guard ran the repo's core.fsmonitor hook"
# A control character is refused, never stripped: stripping the newline in
# ".\n." would turn it into "..", so the guard would judge a shallower path
# than the one the editor writes.
edit_deny "file_path with a newline that would fold into .." "${MAIN}/x/."$'\n'"./../../src/a.txt" "${MAIN}" A=1
edit_deny "file_path with a newline under an exempt prefix" "${MAIN}/scratch/."$'\n'"./../../src/a.txt" "${MAIN}" A=1
edit_deny "cwd with a newline" "a.txt" "${MAIN}/x/."$'\n'"./../../src" A=1
edit_deny "file_path with a tab under an exempt prefix" "${MAIN}/scratch/a"$'\t'".txt" "${MAIN}" A=1
edit_deny "tab file_path in an unmarked repo with KIT_REQUIRE_WORKTREE=1" "${PLAIN}/a"$'\t'".txt" "${PLAIN}" KIT_REQUIRE_WORKTREE=1
# Out of scope the refusal does not apply: the guard is opt-in.
mkdir -p "${WORK}/loose"
edit_allow "tab file_path in a repo that never opted in" "${PLAIN}/a"$'\t'".txt" "${PLAIN}" A=1
edit_allow "tab file_path outside any git repo" "${WORK}/loose/a"$'\t'".txt" "${WORK}/loose" A=1
edit_allow "newline cwd outside any git repo" "a.txt" "${WORK}/loose/x"$'\n'"y" A=1
edit_allow "tab file_path in a linked worktree of a marked repo" "${WORK}/wt/src/a"$'\t'".txt" "${WORK}/wt" A=1
out="$(bash "${EDIT_HOOK}" 2>&1 <<<'{"cwd":"/tmp/a\nb","tool_input":{}}')"
[ $? -eq 0 ] && [ -z "${out}" ] && ok "GREEN control character in cwd with no file_path passes" || no "GREEN control character in cwd with no file_path passes"
for junk in '' 'not json' '[]' '{"tool_input":{}}'; do
	out="$(printf '%s' "${junk}" | bash "${EDIT_HOOK}" 2>&1)"
	[ $? -eq 0 ] && [ -z "${out}" ] && ok "GREEN edit guard unparseable stdin '${junk}'" || no "GREEN edit guard unparseable stdin '${junk}'"
done

# Denial message: the env-var override is offered everywhere except Muse, which
# clears the hook environment, so there only the marker-prefix remedy is named.
msg_of() { # [env...] -> stderr of a denied edit
	env "$@" bash "${EDIT_HOOK}" 2>&1 >/dev/null <<<"$(edit_payload "${MAIN}/src/a.txt" "${MAIN}")"
}
msg="$(msg_of A=1)"
case "${msg}" in
*CLAUDE_HOOK_ALLOW=1*".agents/require-worktree"* | *".agents/require-worktree"*CLAUDE_HOOK_ALLOW=1*) ok "RED message offers the env override and the marker prefix by default" ;;
*) no "RED message offers the env override and the marker prefix by default (${msg})" ;;
esac
msg="$(msg_of KIT_HARNESS=muse)"
case "${msg}" in
*CLAUDE_HOOK_ALLOW*) no "RED muse message must not offer the env override (${msg})" ;;
*".agents/require-worktree"*) ok "RED muse message names only the marker-prefix remedy" ;;
*) no "RED muse message names only the marker-prefix remedy (${msg})" ;;
esac
msg="$(msg_of KIT_HARNESS=codex)"
case "${msg}" in
*CLAUDE_HOOK_ALLOW=1*) ok "RED non-muse harness still offers the env override" ;;
*) no "RED non-muse harness still offers the env override (${msg})" ;;
esac

printf '\n%d passed, %d failed\n' "${PASS}" "${FAIL}"
[ "${FAIL}" -eq 0 ]
