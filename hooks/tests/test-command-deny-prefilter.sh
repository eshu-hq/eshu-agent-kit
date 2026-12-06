#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/tests/test-command-deny-prefilter.sh - the cheap exit of hooks/command-deny.sh.
#
# command-deny runs on every Bash call, so a plain command must leave before the
# hook spawns python3 and awk. The prefilter matches the COMMAND string only,
# never the whole payload: the payload carries `cwd`, and a checkout whose path
# holds "eshu" would otherwise take the slow path on every call (measured at
# roughly 8x the cost). A stub python3 on PATH records every spawn.
#
# RED here = the stub WAS called for a command that must be filtered out, or was
# NOT called for a command the scanner has to see. A timing check backs it up with
# a generous ratio so CI stays stable.
set -uo pipefail

export ESHU_SKILLS_TELEMETRY_OFF=1
unset KIT_COMMAND_DENY_OFF CLAUDE_HOOK_ALLOW KIT_GLOBAL_HOOK KIT_HARNESS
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

# One in-scope checkout whose path holds "eshu" and one whose path does not.
mkrepo() {
	mkdir -p "$1"
	git -C "$1" init -q
	printf '0\n' >"$1/.agent-kit-version"
}
ESHU_CWD="${WORK}/eshu-checkout"
PLAIN_CWD="${WORK}/plain-checkout"
mkrepo "${ESHU_CWD}"
mkrepo "${PLAIN_CWD}"

REAL_PY="$(command -v python3)"
STUB="${WORK}/stub"
STUB_LOG="${WORK}/python-calls.log"
mkdir -p "${STUB}"
cat >"${STUB}/python3" <<EOF
#!/usr/bin/env bash
printf 'call\n' >>"${STUB_LOG}"
exec "${REAL_PY}" "\$@"
EOF
chmod +x "${STUB}/python3"
HOOK="${KIT}/hooks/command-deny.sh"

payload() { # CMD CWD
	CD_CMD="$1" CD_CWD="$2" python3 -c '
import json, os
print(json.dumps({"hook_event_name": "PreToolUse", "tool_name": "Bash", "session_id": "s1",
    "cwd": os.environ["CD_CWD"], "tool_input": {"command": os.environ["CD_CMD"]}}))'
}
# payload with cwd AFTER tool_input, to show key order does not matter
payload_cwd_last() { # CMD CWD
	CD_CMD="$1" CD_CWD="$2" python3 -c '
import json, os
print(json.dumps({"tool_input": {"command": os.environ["CD_CMD"]}, "cwd": os.environ["CD_CWD"], "tool_name": "Bash"}))'
}

# spawns CMD CWD [payload-fn]: sets NCALLS (python3 spawns) and RC (hook exit code).
spawns() {
	local fn="${3:-payload}"
	: >"${STUB_LOG}"
	"${fn}" "$1" "$2" | PATH="${STUB}:${PATH}" bash "${HOOK}" >"${WORK}/out" 2>&1
	RC=${PIPESTATUS[1]}
	NCALLS="$(wc -l <"${STUB_LOG}" | tr -d ' ')"
}
cheap() { # CMD CWD LABEL [fn]
	spawns "$1" "$2" "${4:-payload}"
	if [ "${NCALLS}" = "0" ] && [ "${RC}" -eq 0 ]; then ok "cheap exit: $3"; else no "cheap exit: $3 (python3 calls=${NCALLS}, rc=${RC})"; fi
}
scanned() { # CMD CWD LABEL EXPECT_RC
	spawns "$1" "$2"
	if [ "${NCALLS}" != "0" ] && [ "${RC}" -eq "$4" ]; then ok "scanned: $3"; else no "scanned: $3 (python3 calls=${NCALLS}, rc=${RC}, want rc $4)"; fi
}

# --- a plain command never reaches python3, whatever the cwd is called -------------------
for cwd in "${ESHU_CWD}" "${PLAIN_CWD}"; do
	label="$(basename "${cwd}")"
	cheap 'ls -la' "${cwd}" "ls -la in ${label}"
	cheap 'git status --short' "${cwd}" "git status in ${label}"
	cheap 'make build' "${cwd}" "make build in ${label}"
	cheap 'cat README.md | wc -l' "${cwd}" "pipe of readers in ${label}"
done
cheap 'ls -la' "${ESHU_CWD}" "cwd after tool_input in the payload" payload_cwd_last

# --- commands the scanner must see ---------------------------------------------------------
scanned 'git push origin feat/x &' "${ESHU_CWD}" "backgrounded push (eshu cwd)" 2
scanned 'git push origin feat/x &' "${PLAIN_CWD}" "backgrounded push (plain cwd)" 2
scanned 'PUSH IT' "${PLAIN_CWD}" "upper-case push word reaches the scanner" 0
scanned 'rm -rf .git/*' "${PLAIN_CWD}" "bare glob beside a writer (plain cwd)" 2
scanned 'mv .git/e*/o*/used/* .git/e*/o*/' "${PLAIN_CWD}" "globs beside mv (plain cwd)" 2
scanned 'rm -rf "$(git rev-parse --git-common-dir)"/*' "${PLAIN_CWD}" "substitution plus glob beside rm (plain cwd)" 2
scanned 'rm -rf .git/eshu-review' "${PLAIN_CWD}" "eshu-review path (plain cwd)" 2
scanned 'cp t.json .git/owner-ord?rs/a.json' "${PLAIN_CWD}" "owner-orders glob (plain cwd)" 2
scanned 'cp t.json .git/owner\-orders/a.json' "${PLAIN_CWD}" "escaped owner-orders (plain cwd)" 2
scanned 'ln -s .GIT /tmp/g' "${PLAIN_CWD}" "upper-case .GIT reaches scanner (macOS APFS)" 2
scanned "t\\mux send-keys -t 0 'pus' 'h it' Enter" "${PLAIN_CWD}" "escaped tmux with split push-it reaches scanner" 2
scanned "bun -e 'console.log(1)' .git/e*/o*" "${PLAIN_CWD}" "bun interpreter with glob reaches scanner" 2
scanned 'mkdir -p .git/e*/o*' "${PLAIN_CWD}" "mkdir writer with glob reaches scanner" 2
scanned 'grep foo f' "${PLAIN_CWD}" "grep in a plain cwd still denied" 2
# A redirect writes a file with no writer word (eshu-agent-kit#184 review).
for cwd in "${ESHU_CWD}" "${PLAIN_CWD}"; do
	scanned 'echo "{}" > "$(git rev-parse --git-common-dir)"/e*shu-review/o*/x.json' "${cwd}" "echo redirect through substitution and globs" 2
	scanned 'printf x > "$(git rev-parse --git-common-dir)"/e*shu-review/o*/x.json' "${cwd}" "printf redirect through substitution and globs" 2
	scanned 'd=$(git rev-parse --git-common-dir); echo x >"$d"/e*shu-review/o*/x.json' "${cwd}" "redirect through a variable and globs" 2
	scanned 'echo x >> .git/e*/o*/x.json' "${cwd}" "append redirect through globs" 2
done
scanned 'echo café' "${PLAIN_CWD}" "unicode escape in the command reaches the scanner" 0

# escaped quotes inside the command must not end the lifted string early
scanned 'echo "a" "b" && git push origin feat/x &' "${PLAIN_CWD}" "push after escaped quotes" 2
scanned 'echo "a\\" ; git push origin feat/x &' "${PLAIN_CWD}" "push after an escaped backslash and quote" 2
# more quotes than the lifter walks: it gives up and the scanner still sees the push
many="$(python3 -c 'print("echo \"x\" " * 250 + "; git push origin feat/x &")')"
scanned "${many}" "${PLAIN_CWD}" "250 quoted words then a push (lifter gives up)" 2
cheap "$(python3 -c 'print("echo \"x\" " * 250 + "; ls")')" "${PLAIN_CWD}" "250 quoted words then ls"

# --- fail-open: a missing lib file turns the scanner off, says so in scope, and still exits 0 -----
# (a partial install must not block every Bash call; the one stderr line is the only signal)
COPY="${WORK}/hookcopy"
cp -R "${KIT}/hooks" "${COPY}"
for lib in command-deny.awk command-deny-lex.awk command-deny-rules.awk command-deny-guards.awk; do
	mv "${COPY}/lib/${lib}" "${COPY}/lib/${lib}.off"
	for pair in "${ESHU_CWD}|in" "${PLAIN_CWD}|in" "${WORK}|out"; do
		cwd="${pair%|*}"
		err="$(payload 'git push origin feat/x &' "${cwd}" | bash "${COPY}/command-deny.sh" 2>&1 >/dev/null)"
		rc=$?
		if [ "${cwd}" = "${WORK}" ]; then
			# outside every Eshu-family scope: silent
			[ "${rc}" -eq 0 ] && [ -z "${err}" ] && ok "fail-open: ${lib} missing, out of scope: exit 0, silent" || no "fail-open: ${lib} missing, out of scope (rc=${rc}, err=${err})"
		else
			[ "${rc}" -eq 0 ] && [ "${err}" = "command-deny: lib ${lib} missing; hard rules off" ] && ok "fail-open: ${lib} missing, in scope: exit 0, one stderr line" || no "fail-open: ${lib} missing, in scope (rc=${rc}, err=${err})"
		fi
	done
	err="$(payload 'ls -la' "${ESHU_CWD}" | bash "${COPY}/command-deny.sh" 2>&1 >/dev/null)"
	[ -z "${err}" ] && ok "fail-open: ${lib} missing: a plain ls stays silent (prefilter exits first)" || no "fail-open: ${lib} missing, plain ls (err=${err})"
	mv "${COPY}/lib/${lib}.off" "${COPY}/lib/${lib}"
done
# nothing missing: the same push is refused, so the loop above really switched the rules off
payload 'git push origin feat/x &' "${ESHU_CWD}" | bash "${COPY}/command-deny.sh" >/dev/null 2>&1
[ $? -eq 2 ] && ok "control: with every lib file present the backgrounded push is refused" || no "control: the copy does not refuse a backgrounded push"

# --- timing: an eshu-named cwd must not cost a multiple of a plain one -------------------------
N=20
time_calls() { # CWD -> total ms for N plain ls calls
	local pl t0 t1
	pl="$(payload 'ls -la' "$1")"
	t0="$(python3 -c 'import time; print(int(time.perf_counter()*1000))')"
	for _ in $(seq 1 "${N}"); do
		printf '%s' "${pl}" | bash "${HOOK}" >/dev/null 2>&1
	done
	t1="$(python3 -c 'import time; print(int(time.perf_counter()*1000))')"
	echo $((t1 - t0))
}
time_calls "${PLAIN_CWD}" >/dev/null # warm the caches
plain_ms="$(time_calls "${PLAIN_CWD}")"
eshu_ms="$(time_calls "${ESHU_CWD}")"
printf '     timing: %d plain ls calls: plain cwd %d ms total, eshu-named cwd %d ms total\n' "${N}" "${plain_ms}" "${eshu_ms}"
# eshu <= 2 x plain, with 15 ms per call of slack for a loaded CI host.
if [ "${eshu_ms}" -le $((plain_ms * 2 + N * 15)) ]; then
	ok "an eshu-named cwd costs under 2x a plain cwd (${eshu_ms} ms vs ${plain_ms} ms for ${N} calls)"
else
	no "an eshu-named cwd costs ${eshu_ms} ms against ${plain_ms} ms for ${N} calls (more than 2x)"
fi

printf '\n%d passed, %d failed\n' "${PASS}" "${FAIL}"
[ "${FAIL}" -eq 0 ]
