#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/tests/test-command-deny.sh - hermetic seeded RED/GREEN tests for
# hooks/command-deny.sh (+ lib/command-deny.awk), hooks/worktree-edit-guard.sh,
# and the Muse and agy adapters of the edit guard (the guard itself is covered
# in test-worktree-edit-guard.sh).
#
# RED means the hook exits 2 with a one-line hint on stderr; GREEN means exit 0.
set -uo pipefail

export ESHU_SKILLS_TELEMETRY_OFF=1
unset KIT_COMMAND_DENY_OFF KIT_WORKTREE_GUARD_OFF KIT_REQUIRE_WORKTREE CLAUDE_HOOK_ALLOW KIT_GLOBAL_HOOK KIT_HARNESS
KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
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

# In-scope repo: install.sh stamps .agent-kit-version, which marks it Eshu-family.
REPO="${WORK}/eshu-repo"
mkdir -p "${REPO}"
git -C "${REPO}" init -q
"${KIT}/install.sh" --hooks --repo "${REPO}" >/dev/null 2>&1
HOOK="${REPO}/.claude/hooks/command-deny.sh"
MUSE_HOOK="${REPO}/.muse/hooks/command-deny.sh"
AGY_HOOK="${REPO}/.agy/hooks/command-deny.sh"

OTHER="${WORK}/unrelated-repo"
mkdir -p "${OTHER}"
git -C "${OTHER}" init -q

# bash_payload CMD CWD [agent_id] [agent_type] -> PreToolUse JSON for Bash.
bash_payload() {
	CD_CMD="$1" CD_CWD="$2" CD_AGENT="${3:-}" CD_ATYPE="${4:-}" python3 -c '
import json, os
d = {"hook_event_name": "PreToolUse", "tool_name": "Bash", "session_id": "s1",
     "cwd": os.environ["CD_CWD"], "tool_input": {"command": os.environ["CD_CMD"]}}
if os.environ["CD_AGENT"]:
    d["agent_id"] = os.environ["CD_AGENT"]
if os.environ["CD_ATYPE"]:
    d["agent_type"] = os.environ["CD_ATYPE"]
print(json.dumps(d))'
}

# deny CMD [cwd] [agent_id] [agent_type]: the hook must exit 2 with a hint.
deny() {
	local cmd="$1" cwd="${2:-${REPO}}" err rc
	err="$(bash "${HOOK}" 2>&1 >/dev/null <<<"$(bash_payload "${cmd}" "${cwd}" "${3:-}" "${4:-}")")"
	rc=$?
	if [ "${rc}" -eq 2 ] && [ -n "${err}" ] && [ "$(printf '%s\n' "${err}" | wc -l | tr -d ' ')" = "1" ]; then
		ok "RED ${cmd%%$'\n'*}"
	else
		no "RED ${cmd%%$'\n'*} (rc=${rc}, err=${err})"
	fi
}

# allow CMD [cwd] [agent_id] [agent_type]: the hook must exit 0 silently.
allow() {
	local cmd="$1" cwd="${2:-${REPO}}" out rc
	out="$(bash "${HOOK}" 2>&1 <<<"$(bash_payload "${cmd}" "${cwd}" "${3:-}" "${4:-}")")"
	rc=$?
	if [ "${rc}" -eq 0 ] && [ -z "${out}" ]; then
		ok "GREEN ${cmd%%$'\n'*}"
	else
		no "GREEN ${cmd%%$'\n'*} (rc=${rc}, out=${out})"
	fi
}

# --- RED: the four banned commands, one rule each -------------------------
deny 'grep foo file.txt'
deny 'find . -name "*.go"'
deny 'git stash'
deny 'git stash pop'
deny 'git commit --no-verify -m "x"'
deny 'git push --no-verify origin feat'
deny 'git commit -nm "x"'
deny 'egrep -r foo .'
deny 'sleep 60'
deny 'sleep 100'
deny 'sleep 60s'
deny 'sleep 1m'
deny 'sleep 30 35'
allow 'sleep 1'
allow 'sleep 0.5'
allow 'sleep 30'
allow 'sleep 59'
allow 'echo sleep 60'
allow 'CLAUDE_HOOK_ALLOW=1 sleep 60'

# --- RED: every separator and prefix form ---------------------------------
deny 'ls | grep x'
deny 'ls || grep x'
deny 'ls && find .'
deny 'ls; grep x f'
deny 'ls
grep x f'
deny 'echo $(grep x f)'
deny 'echo `grep x f`'
deny 'x="$(find . -name y)"'
deny 'echo "n=$(grep -c x f)"'
deny 'echo "a `grep x f` b"'
deny '(grep x f)'
deny 'diff <(grep a f) b'
deny 'FOO=1 grep x f'
deny 'A=1 B=2 find .'
deny 'sudo grep x f'
deny 'sudo -u root grep x f'
deny 'xargs grep x'
deny 'xargs -n 1 grep x'
deny 'command grep x f'
deny 'exec find .'
deny 'env FOO=1 grep x f'
deny '/usr/bin/find .'
deny 'if grep -q x f; then echo y; fi'
deny 'for f in a b; do grep x $f; done'
deny 'cd d && git -C . stash list'
deny "sh -c 'grep x f'"
deny 'bash -lc "git stash"'
deny 'eval "grep x f"'
deny '"grep" x f'
deny 'git commit -m x -n'
deny 'git commit -an'
deny 'cat <<< "x"
grep foo file'
deny 'cat <<<x
git stash'
deny '(( x = 1 << 2 ))
grep foo f'
deny '((grep x f) | rg y)'
deny '((echo a) | (grep b))'
deny '((grep a) ; (echo b))'
deny '((rg -l x | xargs grep y) )'
deny 'CLAUDE_HOOK_ALLOW=1 true; git stash'
deny 'CLAUDE_HOOK_ALLOW=1 git stash && git stash'

# --- RED: Copilot review requests -----------------------------------------
deny 'gh pr edit 12 --add-reviewer copilot'
deny 'gh pr edit 12 --add-reviewer @copilot'
deny 'gh pr edit 12 --add-reviewer Copilot'
deny 'gh pr edit 12 --add-reviewer=Copilot'
deny 'gh pr edit 12 --add-reviewer alice,copilot'
deny 'gh pr create --title t --body b --reviewer copilot'
deny 'gh pr create --reviewer @Copilot'
deny 'gh api repos/o/r/pulls/12/requested_reviewers -X POST -f "reviewers[]=copilot"'
deny 'gh api repos/o/r/pulls/12/requested_reviewers -f "reviewers[]=Copilot"'
deny 'gh api -X POST /repos/{owner}/{repo}/pulls/12/requested_reviewers -F "team_reviewers[]=copilot-team"'
deny 'gh api repos/o/r/pulls/12/requested_reviewers --field=reviewers[]=copilot'
deny 'gh api repos/o/copilot-tools/pulls/12/requested_reviewers -f "reviewers[]=copilot"'
deny 'gh api repos/o/r/pulls/12/requested_reviewers --method POST --input - <<EOF
{"reviewers":["copilot"]}
EOF'

# --- RED: pre-push / pre-pr from a subagent only (agent_id present) -------
deny 'make pre-push' "${REPO}" agent-1 Explore
deny 'make pre-pr' "${REPO}" agent-1
deny 'make pre-pr-full' "${REPO}" agent-1
deny 'cd go && make -j4 pre-push' "${REPO}" agent-1
deny 'FOO=1 make pre-pr' "${REPO}" agent-1

# --- GREEN: the main session and a --agent session run the gates ----------
allow 'make pre-push'
allow 'make pre-pr'
allow 'make pre-pr-full'
allow 'make pre-push' "${REPO}" "" security-reviewer
allow 'make build' "${REPO}" agent-1
allow 'make test' "${REPO}" agent-1

# --- GREEN: alternatives and words that are not the command word ----------
allow 'rg foo file.txt'
allow 'rg --files | rg go'
allow 'rg find'
allow 'rg -n "git stash"'
allow 'git grep foo'
allow 'git log --grep=fix'
allow 'echo grep'
allow 'echo "find the file"'
allow "echo 'git stash'"
allow 'cat find.txt'
allow 'ls ./grep/'
allow 'ls findings'
allow 'cd grep && ls'
allow 'command -v grep'
allow 'command -v find'
allow 'which find'
allow 'type grep'
allow '# grep in a comment'
allow 'ls # find nothing'
allow 'git push -n'
allow 'git commit -m"done"'
allow 'git commit -uno -m wip'
allow 'git commit -unormal -m wip'
allow 'git commit -am "x"'
allow 'git commit -m -n'
allow 'git commit -am -n'
allow '((x = (1 + 2) * 3)); rg y'
allow 'CLAUDE_HOOK_ALLOW=1 bash -c "grep x f"'
allow 'grep() { rg "$@"; }; echo hi'
allow 'grep () { rg "$@"; }'
allow 'function grep { rg "$@"; }'
allow 'git status'
allow 'git commit -m "no stash here"'
allow 'git stashed'
allow 'git commit -m "fix --no-verify handling"'
allow 'echo $((1<<2)); ls'
allow 'gh pr create --title "copilot fix" --reviewer alice'
allow 'gh pr edit 12 --add-reviewer alice,bob'
allow 'gh pr create --title t --body "ask copilot later"'
allow 'gh api repos/o/r/pulls/12/requested_reviewers -X DELETE -f "reviewers[]=copilot"'
allow 'gh api repos/o/r/pulls/12/requested_reviewers --method GET'
allow 'gh api repos/o/r/pulls/1/requested_reviewers --jq ".users[].login" | rg -i copilot'
allow 'gh api repos/o/r/pulls/1/requested_reviewers -f "reviewers[]=alice" | rg copilot'
allow 'gh api repos/o/r/pulls/1/requested_reviewers -q ".users[] | select(.login==\"Copilot\")"'
allow 'gh api repos/o/r/pulls/12/requested_reviewers -X POST -f "reviewers[]=alice"'
allow 'gh api repos/o/r/issues/1/comments -f "body=the requested_reviewers rule blocks copilot"'
allow 'gh api repos/o/copilot-tools/pulls/1/requested_reviewers -X POST -f "reviewers[]=alice"'
allow 'gh api repos/o/r/pulls/1/requested_reviewers -X POST -f "body=copilot" -f "reviewers[]=alice"'
allow 'gh api repos/o/copilot-tools/pulls/1/requested_reviewers --input r.json'
allow 'gh pr view 12'
allow 'git commit -m "$(cat <<'"'"'EOF'"'"'
fix: stop using grep and find

git stash and --no-verify are banned; copilot reviews too.
EOF
)"'
allow 'gh pr create --title t --body "$(cat <<'"'"'EOF'"'"'
## Summary
- grep and find are denied; git stash too
- no copilot reviewer requests
EOF
)"'
allow 'cat <<EOF
unbalanced " quote and grep at line start
EOF
ls'

# --- case patterns are operand text; arm bodies still run -----------------
allow 'case "$x" in find|grep) echo hit;; esac'
allow 'case $x in grep) echo hit;; esac'
allow 'case $x in
  grep)
    echo hit
    ;;
  find|git)
    echo hit
    ;;
esac'
allow 'case $x in
  a|
  grep) echo hit ;;
esac'
allow 'case $x in (grep) echo hit;; esac'
allow 'case $x in a) echo ok;; (find) echo hit;; esac'
allow 'case $x in @(a|grep)) echo hit;; esac'
allow 'y=$(case $x in grep) echo a;; esac)'
allow 'case $x in a) case $y in grep) echo hit;; esac;; esac'
allow 'echo case grep'
allow 'echo case $x in'
allow 'case $x in esac; echo ok'
deny 'case $x in a) grep foo f;; esac'
deny 'case $x in (a) grep foo f;; esac'
deny 'case $x in grep) echo ok;; a) grep foo f;; esac'
deny 'case $x in
  grep)
    echo ok
    ;;
  a)
    find . -name x
    ;;
esac'
deny 'case $x in a) grep foo f
esac'
deny 'case $x in a) git stash;; esac'
deny 'case $x in a) true;; esac; grep foo f'
deny 'case $x in a) true;; esac
find . -name x'
deny 'case $x in a) case $y in b) grep z f;; esac;; esac'
deny 'case $x in esac; grep foo f'
deny 'case $x in a) echo $(case $y in grep) true;; esac);; esac; grep foo f'
deny 'if case $x in a) true;; esac; then grep x f; fi'
deny 'for case in a b; do grep x f; done'
deny 'case $x in a) echo $(grep x f);; esac'

# --- GREEN: overrides, scope, and fail-open -------------------------------
allow 'CLAUDE_HOOK_ALLOW=1 grep foo file.txt'
allow 'CLAUDE_HOOK_ALLOW=1 git stash pop'
allow 'CLAUDE_HOOK_ALLOW=1 make pre-push' "${REPO}" agent-1
allow 'CLAUDE_HOOK_ALLOW=1 git stash && echo ok'
allow 'grep foo file.txt' "${OTHER}"
allow 'git stash' "${OTHER}"
allow 'gh pr edit 12 --add-reviewer copilot' "${OTHER}"

# The hook exits before reading stdin on these paths, so feed it from a here-string:
# a pipe writer would die of SIGPIPE under pipefail.
P_GREP="$(bash_payload 'grep foo f' "${REPO}")"
out="$(CLAUDE_HOOK_ALLOW=1 bash "${HOOK}" 2>&1 <<<"${P_GREP}")"
[ $? -eq 0 ] && [ -z "${out}" ] && ok "GREEN CLAUDE_HOOK_ALLOW=1 in the environment" || no "GREEN CLAUDE_HOOK_ALLOW=1 in the environment"
out="$(KIT_COMMAND_DENY_OFF=1 bash "${HOOK}" 2>&1 <<<"${P_GREP}")"
[ $? -eq 0 ] && [ -z "${out}" ] && ok "GREEN KIT_COMMAND_DENY_OFF=1" || no "GREEN KIT_COMMAND_DENY_OFF=1"
for junk in '' 'not json' '[]' '{"tool_input":"x"}' '{"tool_input":{"command":123},"cwd":"/"}' '{"cwd":"/x"}'; do
	out="$(printf '%s' "${junk}" | bash "${HOOK}" 2>&1)"
	[ $? -eq 0 ] && [ -z "${out}" ] && ok "GREEN unparseable stdin '${junk}'" || no "GREEN unparseable stdin '${junk}'"
done
P_STASH="$(bash_payload 'git stash' "${REPO}")"
out="$(PATH="/nonexistent" /bin/bash "${HOOK}" 2>&1 <<<"${P_STASH}")"
[ $? -eq 0 ] && ok "GREEN missing python3 fails open" || no "GREEN missing python3 fails open"

# Remote-based scope: an eshu-hq origin counts without a version pin.
REMOTE_REPO="${WORK}/remote-repo"
mkdir -p "${REMOTE_REPO}"
git -C "${REMOTE_REPO}" init -q
git -C "${REMOTE_REPO}" remote add origin git@github.com:eshu-hq/some-repo.git
out="$(bash_payload 'git stash' "${REMOTE_REPO}" | bash "${HOOK}" 2>&1 >/dev/null)"
[ $? -eq 2 ] && ok "RED eshu-hq origin remote is in scope" || no "RED eshu-hq origin remote is in scope"

# --- Adapters --------------------------------------------------------------
muse_payload() {
	CD_CMD="$1" CD_CWD="$2" python3 -c '
import json, os
print(json.dumps({"hook_event_name": "PreToolUse", "tool_name": "bash", "session_id": "s1",
    "cwd": os.environ["CD_CWD"], "tool_input": {"command": os.environ["CD_CMD"]}}))'
}
muse_payload 'git stash' "${REPO}" | bash "${MUSE_HOOK}" >/dev/null 2>&1
[ $? -eq 2 ] && ok "RED muse wrapper denies git stash" || no "RED muse wrapper denies git stash"
muse_payload 'rg stash' "${REPO}" | bash "${MUSE_HOOK}" >/dev/null 2>&1
[ $? -eq 0 ] && ok "GREEN muse wrapper allows rg" || no "GREEN muse wrapper allows rg"
printf 'garbage' | bash "${MUSE_HOOK}" >/dev/null 2>&1
[ $? -eq 0 ] && ok "GREEN muse wrapper fails open on garbage" || no "GREEN muse wrapper fails open on garbage"

agy_payload() {
	CD_CMD="$1" CD_CWD="$2" python3 -c '
import json, os
print(json.dumps({"conversationId": "cd-test", "hookEventName": "PreToolUse", "cwd": os.environ["CD_CWD"],
    "toolCall": {"id": "t1", "name": "run_command", "args": {"CommandLine": os.environ["CD_CMD"]}}}))'
}
out="$(agy_payload 'git stash' "${REPO}" | bash "${AGY_HOOK}" 2>/dev/null)"
rc=$?
case "${out}" in
*'"decision": "deny"'*) [ "${rc}" -eq 0 ] && ok "RED agy wrapper denies git stash (JSON verdict, exit 0)" || no "RED agy wrapper exit code ${rc}" ;;
*) no "RED agy wrapper denies git stash (out=${out})" ;;
esac
out="$(agy_payload 'rg stash' "${REPO}" | bash "${AGY_HOOK}" 2>/dev/null)"
[ $? -eq 0 ] && [ -z "${out}" ] && ok "GREEN agy wrapper is neutral for rg" || no "GREEN agy wrapper is neutral for rg (out=${out})"

GIT_ID=(-c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false)

# --- worktree-edit-guard adapters ---
# Wrappers: Muse relative `path` and agy `Path` reach the same verdict.
MREPO="${WORK}/wrap"
mkdir -p "${MREPO}"
git -C "${MREPO}" init -q -b main
mkdir -p "${MREPO}/.agents"
: >"${MREPO}/.agents/require-worktree"
printf 'x\n' >"${MREPO}/a.txt"
git -C "${MREPO}" add -A
git -C "${MREPO}" "${GIT_ID[@]}" commit -q -m init
"${KIT}/install.sh" --hooks --repo "${MREPO}" >/dev/null 2>&1
CD_CWD="${MREPO}" python3 -c '
import json, os
print(json.dumps({"hook_event_name": "PreToolUse", "tool_name": "write_file", "cwd": os.environ["CD_CWD"],
    "tool_input": {"path": "a.txt", "content": "x"}}))' | bash "${MREPO}/.muse/hooks/worktree-edit-guard.sh" >/dev/null 2>&1
[ $? -eq 2 ] && ok "RED muse edit wrapper resolves a relative path and denies" || no "RED muse edit wrapper resolves a relative path and denies"
err="$(CD_CWD="${MREPO}" python3 -c '
import json, os
print(json.dumps({"hook_event_name": "PreToolUse", "tool_name": "write_file", "cwd": os.environ["CD_CWD"],
    "tool_input": {"path": "a.txt", "content": "x"}}))' | bash "${MREPO}/.muse/hooks/worktree-edit-guard.sh" 2>&1 >/dev/null)"
case "${err}" in
*CLAUDE_HOOK_ALLOW*) no "RED muse edit wrapper message must not offer the env override (${err})" ;;
*.agents/require-worktree*) ok "RED muse edit wrapper message names only the marker-prefix remedy" ;;
*) no "RED muse edit wrapper message names only the marker-prefix remedy (${err})" ;;
esac
# Muse edits `tool_input.path`. A payload that also carries a differing
# `file_path` must not let the guard judge one file while Muse writes another.
muse_edit() { # path file_path -> payload on stdout; either may be empty
	CD_CWD="${MREPO}" CD_P="$1" CD_F="$2" python3 -c '
import json, os
ti = {"content": "x"}
if os.environ["CD_P"]:
    ti["path"] = os.environ["CD_P"]
if os.environ["CD_F"]:
    ti["file_path"] = os.environ["CD_F"]
print(json.dumps({"hook_event_name": "PreToolUse", "tool_name": "write_file", "cwd": os.environ["CD_CWD"], "tool_input": ti}))'
}
# Both files are outside the repo, so each alone passes: only the mismatch
# check can refuse this payload.
err="$(muse_edit "${WORK}/loose.txt" "${WORK}/other.txt" | bash "${MREPO}/.muse/hooks/worktree-edit-guard.sh" 2>&1 >/dev/null)"
rc=$?
case "${rc}:${err}" in
2:*'two different files'*) ok "RED muse edit wrapper denies path and file_path that differ" ;;
*) no "RED muse edit wrapper denies path and file_path that differ (rc=${rc}, err=${err})" ;;
esac
err="$(muse_edit "${WORK}/loose.txt" "a.txt" | bash "${MREPO}/.muse/hooks/worktree-edit-guard.sh" 2>&1 >/dev/null)"
rc=$?
[ "${rc}" -eq 2 ] && [ -n "${err}" ] && ok "RED muse edit wrapper denies differing fields when the safe one is path" || no "RED muse edit wrapper denies differing fields when the safe one is path (rc=${rc}, err=${err})"
err="$(muse_edit "a.txt" "${MREPO}/a.txt" | bash "${MREPO}/.muse/hooks/worktree-edit-guard.sh" 2>&1 >/dev/null)"
rc=$?
[ "${rc}" -eq 2 ] && [ -n "${err}" ] && ok "RED muse edit wrapper judges agreeing fields as one path" || no "RED muse edit wrapper judges agreeing fields as one path (rc=${rc}, err=${err})"
out="$(muse_edit "${WORK}/loose.txt" "${WORK}/loose.txt" | bash "${MREPO}/.muse/hooks/worktree-edit-guard.sh" 2>&1)"
[ $? -eq 0 ] && [ -z "${out}" ] && ok "GREEN muse edit wrapper passes agreeing fields outside the repo" || no "GREEN muse edit wrapper passes agreeing fields outside the repo (out=${out})"
out="$(muse_edit "" "${WORK}/loose.txt" | bash "${MREPO}/.muse/hooks/worktree-edit-guard.sh" 2>&1)"
[ $? -eq 0 ] && [ -z "${out}" ] && ok "GREEN muse edit wrapper passes a lone file_path outside the repo" || no "GREEN muse edit wrapper passes a lone file_path outside the repo (out=${out})"
out="$(CD_CWD="${MREPO}" python3 -c '
import json, os
print(json.dumps({"conversationId": "cd-test", "hookEventName": "PreToolUse", "cwd": os.environ["CD_CWD"],
    "toolCall": {"id": "t1", "name": "edit_file", "args": {"Path": os.environ["CD_CWD"] + "/a.txt"}}}))' | bash "${MREPO}/.agy/hooks/worktree-edit-guard.sh" 2>/dev/null)"
case "${out}" in
*'"decision": "deny"'*) ok "RED agy edit wrapper denies a main-checkout edit" ;;
*) no "RED agy edit wrapper denies a main-checkout edit (out=${out})" ;;
esac

printf '\n%d passed, %d failed\n' "${PASS}" "${FAIL}"
[ "${FAIL}" -eq 0 ]
