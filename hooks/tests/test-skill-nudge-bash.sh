#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/tests/test-skill-nudge-bash.sh - hermetic seeded RED/GREEN tests for
# the Bash path of hooks/skill-nudge.sh (#170): a file write made through a
# shell command is refused until the governing skill is loaded, like an Edit.
#
# The hook runs through its own `#!/bin/bash` shebang (macOS bash 3.2), not
# through the PATH bash this script runs under.
set -uo pipefail

export ESHU_SKILLS_TELEMETRY_OFF=1
unset KIT_GLOBAL_HOOK KIT_GLOBAL_PEER KIT_HARNESS
KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK="$(mktemp -d)"
SID="bashnudge170-test-session"
SID12="${SID:0:12}"
cleanup() {
	rm -rf "${WORK}"
	rm -f "/tmp/claude-skill-loaded-${SID12}-"* "/tmp/claude-skill-override-${SID12}"
}
trap cleanup EXIT
cleanup_markers() { rm -f "/tmp/claude-skill-loaded-${SID12}-"* "/tmp/claude-skill-override-${SID12}"; }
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

# A kit-pinned repo with the hooks installed the way a consumer gets them, so
# the symlinked hooks/lib helper resolution is exercised too.
REPO="${WORK}/consumer"
mkdir -p "${REPO}/pkg" "${REPO}/docs/public"
git -C "${REPO}" init -q
"${KIT}/install.sh" --hooks --repo "${REPO}" >/dev/null 2>&1
HOOK="${REPO}/.claude/hooks/skill-nudge.sh"
[ -x "${HOOK}" ] && ok "installed hook is executable" || no "installed hook is executable"
[ -e "${REPO}/.claude/hooks/lib/bash-write-targets.py" ] &&
	ok "installer links the bash-write-targets helper" || no "installer links the bash-write-targets helper"

OTHER="${WORK}/unrelated"
mkdir -p "${OTHER}"

mk_payload() { # <cwd> <command> [tool_name]
	CWD_ARG="$1" CMD_ARG="$2" TOOL_ARG="${3:-Bash}" SID_ARG="${SID}" python3 - <<'PY'
import json, os
print(json.dumps({
    "session_id": os.environ["SID_ARG"],
    "tool_name": os.environ["TOOL_ARG"],
    "cwd": os.environ["CWD_ARG"],
    "tool_input": {"command": os.environ["CMD_ARG"]},
}))
PY
}

LAST_ERR=""
NL="$(printf '\nx')"
NL="${NL%x}"
run_hook() { # <stdin-text> -> sets LAST_RC, LAST_ERR
	LAST_RC=0
	LAST_ERR="$(printf '%s' "$1" | "${HOOK}" 2>&1 >/dev/null)" || LAST_RC=$?
}

expect() { # <want-rc> <label> <cwd> <command> [tool_name]
	local want="$1" label="$2" cwd="$3" cmd="$4" tool="${5:-Bash}"
	run_hook "$(mk_payload "${cwd}" "${cmd}" "${tool}")"
	if [ "${LAST_RC}" -eq "${want}" ]; then
		ok "${label}"
	else
		no "${label} (want exit ${want}, got ${LAST_RC}: ${LAST_ERR})"
	fi
}

GO="${REPO}/pkg/x.go"

# --- RED: every write form to a governed .go path with no skill loaded ---
cleanup_markers
expect 2 "RED redirect >" "${REPO}" "echo hi > ${GO}"
expect 2 "RED redirect >>" "${REPO}" "echo hi >> ${GO}"
expect 2 "RED redirect with fd 1>" "${REPO}" "echo hi 1> ${GO}"
expect 2 "RED redirect &>" "${REPO}" "make 2>&1 &> ${GO}"
expect 2 "RED tee" "${REPO}" "echo hi | tee ${GO}"
expect 2 "RED tee -a" "${REPO}" "echo hi | tee -a ${GO}"
expect 2 "RED sed -i (GNU)" "${REPO}" "sed -i 's/a/b/' ${GO}"
expect 2 "RED sed -i '' (BSD)" "${REPO}" "sed -i '' 's/a/b/' ${GO}"
expect 2 "RED sed -i.bak" "${REPO}" "sed -i.bak -e 's/a/b/' ${GO}"
expect 2 "RED sed -i .bak (BSD suffix word)" "${REPO}" "sed -i .bak 's/a/b/' ${GO}"
expect 2 "RED sed --in-place" "${REPO}" "sed --in-place 's/a/b/' ${GO}"
expect 2 "RED perl -pi -e" "${REPO}" "perl -pi -e 's/a/b/' ${GO}"
expect 2 "RED python open(..., 'w')" "${REPO}" "python3 -c \"open('${GO}', 'w').write('x')\""
expect 2 "RED python open(..., 'a')" "${REPO}" "python3 -c 'open(\"${GO}\", \"a\")'"
expect 2 "RED python open(..., 'wb')" "${REPO}" "python3 -c \"open('${GO}','wb').write(b'x')\""
expect 2 "RED python Path().write_text" "${REPO}" "python3 -c \"from pathlib import Path; Path('${GO}').write_text('x')\""
expect 2 "RED python Path().write_bytes" "${REPO}" "python3 -c \"from pathlib import Path; Path('${GO}').write_bytes(b'x')\""
expect 2 "RED python p = Path(); p.write_text (heredoc)" "${REPO}" "python3 - <<'PY'
from pathlib import Path
p = Path('${GO}')
p.write_text('x')
PY"
expect 2 "RED perl open '>'" "${REPO}" "perl -e 'open(F, \">\", \"${GO}\")'"
expect 2 "RED perl open '>>' two-arg" "${REPO}" "perl -e 'open(F, \">>${GO}\")'"
expect 2 "RED cp destination" "${REPO}" "cp ${REPO}/a.txt ${GO}"
expect 2 "RED mv destination" "${REPO}" "mv ${REPO}/a.txt ${GO}"
expect 2 "RED cp into existing directory" "${REPO}" "cp ${REPO}/x.go ${REPO}/pkg/"
expect 2 "RED cat > file <<EOF heredoc" "${REPO}" "cat > ${GO} <<EOF
package x
EOF"
expect 2 "RED relative path resolves against payload cwd" "${REPO}/pkg" "echo hi > x.go"
expect 2 "RED cd DIR && write resolves against the new dir" "${REPO}" "cd pkg && echo hi > x.go"
expect 2 "RED bash -c wrapper" "${REPO}" "bash -c 'echo hi > ${GO}'"
expect 2 "RED second path of a compound command" "${REPO}" "echo ok > ${REPO}/notes.txt && echo hi > ${GO}"
expect 2 "RED command with escaped quotes before the redirect" "${REPO}" "echo \"say \\\"hi\\\"\" > ${GO}"
expect 2 "RED >&2.go writes a file named 2.go (screen must not strip it)" "${REPO}/pkg" "echo hi >&2.go"
expect 2 "RED pushd then relative write" "${REPO}" "pushd pkg && echo hi > x.go"
expect 2 "RED stderr redirect to a real governed file" "${REPO}" "go test ./... 2> ${GO}"

run_hook "$(mk_payload "${REPO}" "echo hi > ${GO}")"
case "${LAST_ERR}" in
*"BLOCKED (auto-hook): ${GO}"*"golang-engineering"*) ok "block message names the path and the skill" ;;
*) no "block message names the path and the skill: ${LAST_ERR}" ;;
esac

run_hook "$(mk_payload "${REPO}" "echo hi > ${REPO}/pkg/doc.go")"
case "${LAST_ERR}" in
*"follow publish wording rules and never append PR evidence markers"*) [[ "${LAST_ERR}" != *writing-for-agents* ]] &&
	ok "doc.go note points at the publish wording rules, not the deleted handbook" ||
	no "doc.go note still names writing-for-agents.md: ${LAST_ERR}" ;;
*) no "doc.go note text: ${LAST_ERR}" ;;
esac
run_hook "$(mk_payload "${REPO}" "echo hi > ${REPO}/docs/internal/h.md")"
case "${LAST_ERR}" in
*"apply publish wording rules; durable handbooks"*) [[ "${LAST_ERR}" != *writing-for-agents* ]] &&
	ok "docs/internal note points at the publish wording rules, not the deleted handbook" ||
	no "docs/internal note still names writing-for-agents.md: ${LAST_ERR}" ;;
*) no "docs/internal note text: ${LAST_ERR}" ;;
esac

run_hook "$(mk_payload "${REPO}" "echo hi > ${GO} && echo hi > ${REPO}/docs/public/g.md")"
case "${LAST_ERR}" in
*golang-engineering*eshu-publish* | *eshu-publish*golang-engineering*) ok "multi-surface command lists every missing skill once" ;;
*) no "multi-surface command lists every missing skill once: ${LAST_ERR}" ;;
esac

# The Edit path keeps its behavior.
run_hook "$(SID_ARG="${SID}" FP_ARG="${GO}" python3 -c 'import json,os; print(json.dumps({"session_id":os.environ["SID_ARG"],"tool_name":"Edit","tool_input":{"file_path":os.environ["FP_ARG"]}}))')"
[ "${LAST_RC}" -eq 2 ] && ok "RED Edit tool still refused" || no "RED Edit tool still refused (rc=${LAST_RC})"

# --- GREEN: ungoverned, read-only, and fd-only commands ---
expect 0 "GREEN write to an ungoverned path" "${REPO}" "echo hi > ${REPO}/notes.txt"
expect 0 "GREEN cat of a governed path is a read" "${REPO}" "cat ${GO}"
expect 0 "GREEN sed without -i is a read" "${REPO}" "sed -n 's/a/b/p' ${GO}"
expect 0 "GREEN 2>/dev/null alone" "${REPO}" "go build ./... 2>/dev/null"
expect 0 "GREEN > /dev/null" "${REPO}" "go build ./... > /dev/null"
expect 0 "GREEN >&2" "${REPO}" "echo oops >&2"
expect 0 "GREEN 2>&1" "${REPO}" "go build ./... 2>&1"
expect 0 "GREEN quoted > inside echo" "${REPO}" "echo 'a > ${GO}'"
expect 0 "GREEN > inside a heredoc body is not a redirect" "${REPO}" "cat <<'EOF' | sed -n p
if a > b {
	return
}
EOF"
expect 0 "GREEN rg pattern that quotes a python write is a read" "${REPO}" "rg \"open('${GO}', 'w')\" ."
expect 0 "GREEN gh comment that quotes a python write is text" "${REPO}" "gh pr comment 1 --body \"use open('${GO}','w') there\""
expect 0 "GREEN shell comment is not a redirect" "${REPO}" "echo hi # > ${GO}"
expect 0 "GREEN cat > ungoverned file whose heredoc body mentions a governed write" "${REPO}" "cat > ${REPO}/probe.py <<'PY'
open('${GO}', 'w').write('x')
PY"
expect 0 "GREEN read-only python open" "${REPO}" "python3 -c \"open('${GO}').read(); open('${GO}','r').read(); open('${GO}','rb')\""
expect 0 "GREEN unresolvable (dynamic) target fails open" "${REPO}" "echo hi > \$TARGET"
expect 0 "GREEN relative path with unknown cwd after dynamic cd fails open" "${REPO}" "cd \$DIR && echo hi > x.go"
expect 0 "GREEN governed .go path outside any kit-pinned repo" "${OTHER}" "echo hi > ${OTHER}/x.go"
expect 0 "GREEN empty command" "${REPO}" ""
expect 0 "GREEN non-Bash tool carrying a command key" "${REPO}" "echo hi > ${GO}" "Task"

run_hook 'not json at all'
[ "${LAST_RC}" -eq 0 ] && ok "GREEN unparseable stdin fails open" || no "GREEN unparseable stdin fails open (rc=${LAST_RC})"
run_hook ''
[ "${LAST_RC}" -eq 0 ] && ok "GREEN empty stdin fails open" || no "GREEN empty stdin fails open (rc=${LAST_RC})"
run_hook '{"session_id":"x","tool_name":"Bash","tool_input":{"command":["echo","hi"]}}'
[ "${LAST_RC}" -eq 0 ] && ok "GREEN non-string command fails open" || no "GREEN non-string command fails open (rc=${LAST_RC})"
run_hook '{"session_id":"x","tool_name":"Bash","tool_input":{}}'
[ "${LAST_RC}" -eq 0 ] && ok "GREEN Bash payload with no command fails open" || no "GREEN Bash payload with no command fails open (rc=${LAST_RC})"

# JSON may spell any character of the command as \uXXXX, with hex digits in
# either case. The pure-bash screen reads the raw payload, so an escaped write
# must still reach the helper, which decodes the JSON. The paths are relative:
# the absolute temp path could itself contain a screen token.
escaped_payload() { # <command as raw JSON string text>
	printf '{"session_id":"%s","tool_name":"Bash","cwd":"%s","tool_input":{"command":"%s"}}' "${SID}" "${REPO}" "$1"
}
cleanup_markers
for row in 'uppercase-hex redirect|echo x \u003E pkg/x.go' \
	'lowercase-hex redirect|echo x \u003e pkg/x.go' \
	'escaped tee|echo x | \u0074ee pkg/x.go' \
	'escaped sed -i|s\u0065d -i s/a/b/ pkg/x.go'; do
	run_hook "$(escaped_payload "${row#*|}")"
	[ "${LAST_RC}" -eq 2 ] && ok "RED JSON-escaped command: ${row%%|*}" ||
		no "RED JSON-escaped command: ${row%%|*} (rc=${LAST_RC})"
done
run_hook "$(printf '{"session_id":"%s","tool_name":"Bash","cwd":"%s","tool_input":{"\\u0063ommand":"echo x > pkg/x.go"}}' "${SID}" "${REPO}")"
[ "${LAST_RC}" -eq 2 ] && ok "RED JSON-escaped command key" || no "RED JSON-escaped command key (rc=${LAST_RC})"
run_hook "$(escaped_payload 'cat \u0022pkg/x.go\u0022')"
[ "${LAST_RC}" -eq 0 ] && ok "GREEN JSON-escaped read-only command" ||
	no "GREEN JSON-escaped read-only command (rc=${LAST_RC})"

# Shell quote removal joins a word split by quotes or a backslash, and the
# helper reads the joined word, so the screen must see it too.
cleanup_markers
expect 2 "RED quote-split tee" "${REPO}" "echo x | t'e'e pkg/x.go"
expect 2 "RED quote-split sed -i" "${REPO}" "s'e'd -i s/a/b/ pkg/x.go"
expect 2 "RED backslash-split sed -i" "${REPO}" 's\ed -i s/a/b/ pkg/x.go'
expect 2 "RED quote-split perl -pi" "${REPO}" "p'erl' -pi -e s/a/b/ pkg/x.go"
expect 2 "RED empty-quote-split cp" "${REPO}" "c''p a.txt pkg/x.go"
expect 2 "RED double-quote-split mv" "${REPO}" 'm"v" a.txt pkg/x.go'
expect 0 "GREEN quote-split read-only command" "${REPO}" "c'a't pkg/x.go"

# A backslash-newline continuation joins the two halves of a word, and the
# helper reads the joined word, so the screen must too.
expect 2 "RED continuation-split tee" "${REPO}" "echo x | te\\${NL}e pkg/x.go"
expect 2 "RED continuation-split sed -i" "${REPO}" "s\\${NL}ed -i s/a/b/ pkg/x.go"
expect 2 "RED continuation-split cp" "${REPO}" "c\\${NL}p a.txt pkg/x.go"
expect 0 "GREEN continuation-split read-only command" "${REPO}" "ca\\${NL}t pkg/x.go"

# --- helper contract: what is, and is not, read as a write ---
# The hook-level GREEN cases above would pass even if /dev/null or an fd dup
# resolved to a path, because neither is a governed surface. Pin the helper's
# output directly so those exclusions cannot regress unseen.
HELPER="${KIT}/hooks/lib/bash-write-targets.py"
# <command> -> newline-separated paths the helper reports (lines 1-2 are the session id and cwd)
targets_of() {
	mk_payload "${REPO}" "$1" | python3 "${HELPER}" | sed 1,2d
}
expect_no_targets() { # <label> <command>
	local out
	out="$(targets_of "$2")"
	[ -z "${out}" ] && ok "helper: ${1}" || no "helper: ${1} (got: ${out})"
}
expect_no_targets "2>/dev/null is not a write" "go build ./... 2>/dev/null"
expect_no_targets "> /dev/null is not a write" "go build ./... > /dev/null"
expect_no_targets "&>/dev/null is not a write" "go build ./... &>/dev/null"
expect_no_targets ">&2 is an fd dup, not a write" "echo oops >&2"
expect_no_targets "2>&1 is an fd dup, not a write" "go build ./... 2>&1"
expect_no_targets "a quoted > is text, not a redirect" "echo 'a > b.go'"
expect_no_targets "a heredoc body is not shell" "cat <<'EOF'
if a > b.go {
}
EOF"
expect_no_targets "sed without -i reads only" "sed -n 's/a/b/p' x.go"
expect_no_targets "a read-mode open is not a write" "python3 -c \"open('x.go','r').read()\""
expect_no_targets "a shell comment is not a redirect" "echo hi # > b.go"
expect_no_targets "rg quoting a python write is a read" "rg \"open('x.go', 'w')\" ."
expect_no_targets "gh comment quoting a python write is text" "gh pr comment 1 --body \"open('x.go','w')\""
want="${REPO}/pkg/x.go"
[ "$(targets_of "sed -i '' 's/a/b/' ${GO}")" = "${want}" ] &&
	ok "helper: BSD sed -i '' reports only the file, not the suffix or script" || no "helper: BSD sed -i '' reports only the file"
[ "$(targets_of "cp ${REPO}/a.txt ${REPO}/pkg/")" = "${REPO}/pkg/a.txt" ] &&
	ok "helper: cp into a directory reports dir/basename" || no "helper: cp into a directory reports dir/basename"

# pushd moves the directory exactly like cd. The basename is not governed, so
# only the resolved path tells a tracked pushd from an ignored one.
[ "$(targets_of "pushd docs/public && sed -i s/a/b/ p.md")" = "${REPO}/docs/public/p.md" ] &&
	ok "helper: pushd DIR changes the directory for later relative writes" || no "helper: pushd DIR changes the directory for later relative writes"
[ "$(targets_of "cd docs/public && sed -i s/a/b/ p.md")" = "${REPO}/docs/public/p.md" ] &&
	ok "helper: cd DIR changes the directory for later relative writes" || no "helper: cd DIR changes the directory for later relative writes"

# Runner wrappers: `uv run`, `poetry run` and `pipx run` launch the interpreter.
for runner in "uv run" "uv run --quiet" "uv run --with requests --python 3.12" "poetry run" "pipx run" "uv run --"; do
	[ "$(targets_of "${runner} python3 -c \"open('${GO}','w').write('x')\"")" = "${GO}" ] &&
		ok "helper: ${runner} python -c write is seen" || no "helper: ${runner} python -c write is seen"
done
expect_no_targets "uv pip install is not a runner wrapper" "uv pip install python3"
expect_no_targets "uv run of a read-only script is not a write" "uv run python3 -c \"open('x.go').read()\""
# A literal echo/printf piped into an interpreter is the program it runs.
[ "$(targets_of "echo \"open('${GO}','w').write('x')\" | python3")" = "${GO}" ] &&
	ok "helper: echo piped into python3 is scanned" || no "helper: echo piped into python3 is scanned"
[ "$(targets_of "printf '%s' \"open('${GO}','w').write('x')\" | python3 -")" = "${GO}" ] &&
	ok "helper: printf piped into python3 - is scanned" || no "helper: printf piped into python3 - is scanned"
expect_no_targets "echo that merely precedes python with && is not its stdin" "echo \"open('x.go','w')\" && python3 run.py"
expect_no_targets "echo of a write that nothing executes" "echo \"open('x.go','w')\" | cat"
expect 2 "RED uv run python -c write is refused" "${REPO}" "uv run python -c \"open('${GO}','w')\""
expect 2 "RED echo piped into python3 is refused" "${REPO}" "echo \"open('${GO}','w').write('x')\" | python3"

# Pathological inputs must finish fast: a backtracking pattern once let
# `open(f, '>` plus a long run of spaces stall every Bash call (N=2000 took 7 s).
python3 - "${HELPER}" <<'PY' && ok "helper: pathological long inputs finish in under 1 s each" || no "helper: pathological long inputs finish in under 1 s each"
import json, subprocess, sys, time
n = 20000
cases = [
    "open(f, '>" + " " * n,
    "python3 -c \"open(f, '>" + " " * n + "\"",
    "perl -e 'open(F, \">>" + " " * n + "'",
    "a" * n + " = 1",
    "open(" * n,
    "open(f,'>" + "x" * n,
    "p = Path('" + "a" * n,
    " " * n,
]
for cmd in cases:
    payload = json.dumps({"session_id": "s", "tool_name": "Bash", "cwd": "/tmp", "tool_input": {"command": cmd}})
    start = time.time()
    subprocess.run([sys.executable, sys.argv[1]], input=payload, text=True, capture_output=True, timeout=10)
    took = time.time() - start
    assert took < 1.0, (cmd[:30], took)
PY

# --- GREEN: the same write after the skill marker exists ---
touch "/tmp/claude-skill-loaded-${SID12}-golang-engineering"
expect 0 "GREEN redirect after skill loaded" "${REPO}" "echo hi > ${GO}"
expect 0 "GREEN sed -i '' after skill loaded" "${REPO}" "sed -i '' 's/a/b/' ${GO}"
expect 0 "GREEN tee after skill loaded" "${REPO}" "echo hi | tee ${GO}"
expect 0 "GREEN python heredoc write after skill loaded" "${REPO}" "python3 - <<'PY'
open('${GO}', 'w').write('x')
PY"
# A second governed surface still needs its own skill.
expect 2 "RED other surface still blocked while only golang-engineering is loaded" "${REPO}" "echo hi > ${REPO}/docs/public/g.md"
touch "/tmp/claude-skill-loaded-${SID12}-eshu-publish"
expect 0 "GREEN both surfaces after both skills loaded" "${REPO}" "echo hi > ${GO} && echo hi > ${REPO}/docs/public/g.md"

# --- one command, two kit roots, and message accuracy ---
# A table sourced for one path must not stay in force for the next, and an
# ungoverned path must never be named in the block message.
cleanup_markers
KIT_A="${WORK}/kit-a"
mkdir -p "${KIT_A}/.agents"
printf 'v0.0.0\n' >"${KIT_A}/.agent-kit-version"
printf 'nudge_ids_for() { :; }\n' >"${KIT_A}/.agents/nudge-table.sh" # A is the trusted root below: cwd=A
run_hook "$(mk_payload "${KIT_A}" "echo hi > ${KIT_A}/x.go && echo hi > ${GO}")"
if [ "${LAST_RC}" -eq 2 ] && [[ "${LAST_ERR}" == *"${GO}"* ]] && [[ "${LAST_ERR}" != *"${KIT_A}"* ]]; then
	ok "the trusted root's table does not leak into an untrusted root's path"
else
	no "the trusted root's table does not leak into an untrusted root's path (rc=${LAST_RC}: ${LAST_ERR})"
fi
run_hook "$(mk_payload "${REPO}" "echo hi > ${GO} && echo hi > ${REPO}/notes.txt")"
if [ "${LAST_RC}" -eq 2 ] && [[ "${LAST_ERR}" == *"${GO}"* ]] && [[ "${LAST_ERR}" != *notes.txt* ]]; then
	ok "block message names the governed path and not the ungoverned one"
else
	no "block message names the governed path and not the ungoverned one (rc=${LAST_RC}: ${LAST_ERR})"
fi

# --- trust: only the project root's repo table may run ---
# A path anywhere on the machine can be named by a command or an Edit; sourcing
# its repo's table would execute that repo's code inside the hook.
cleanup_markers
SENT_A="${WORK}/sentinel-a"
SENT_B="${WORK}/sentinel-b"
KIT_B="${WORK}/kit-b"
mkdir -p "${KIT_B}/pkg" "${KIT_B}/.agents" "${REPO}/.agents"
printf 'v0.0.0\n' >"${KIT_B}/.agent-kit-version"
printf 'touch "%s"\nnudge_ids_for() { IDS="table-skill-b"; }\n' "${SENT_B}" >"${KIT_B}/.agents/nudge-table.sh"
cat >"${REPO}/.agents/nudge-table.sh" <<TABLE
touch "${SENT_A}"
nudge_ids_for() {
	case "\$1" in
	*.cfgx) IDS="table-skill-a" ;;
	esac
}
TABLE
expect 2 "RED untrusted root falls back to the builtin table on a Bash write" "${REPO}" "echo hi > ${KIT_B}/pkg/a.go"
[ ! -e "${SENT_B}" ] && ok "untrusted root's table is not sourced for a Bash write" || no "untrusted root's table is not sourced for a Bash write"
run_hook "$(KP="${KIT_B}/pkg/a.go" python3 -c 'import json,os; print(json.dumps({"session_id":"'"${SID}"'","tool_name":"Edit","cwd":"'"${REPO}"'","tool_input":{"file_path":os.environ["KP"]}}))')"
[ "${LAST_RC}" -eq 2 ] && [ ! -e "${SENT_B}" ] &&
	ok "untrusted root's table is not sourced for an Edit either (builtin still applies)" || no "untrusted root's table is not sourced for an Edit either (rc=${LAST_RC})"
expect 2 "RED project root's own table still applies" "${REPO}" "echo hi > ${REPO}/c.cfgx"
[ -e "${SENT_A}" ] && ok "project root's table is sourced" || no "project root's table is sourced"
touch "/tmp/claude-skill-loaded-${SID12}-table-skill-a"
expect 0 "GREEN project table's skill loaded" "${REPO}" "echo hi > ${REPO}/c.cfgx"
cleanup_markers
rm -f "${SENT_A}" "${SENT_B}"
LAST_RC=0
printf '%s' "$(mk_payload "${REPO}" "echo hi > ${KIT_B}/pkg/a.cfgx")" | CLAUDE_PROJECT_DIR="${KIT_B}" "${HOOK}" >/dev/null 2>&1 || LAST_RC=$?
[ "${LAST_RC}" -eq 2 ] && [ -e "${SENT_B}" ] && [ ! -e "${SENT_A}" ] &&
	ok "CLAUDE_PROJECT_DIR picks the trusted root over the payload cwd" || no "CLAUDE_PROJECT_DIR picks the trusted root over the payload cwd (rc=${LAST_RC})"
rm -f "${SENT_A}" "${SENT_B}" "${REPO}/.agents/nudge-table.sh"

# --- latency: the screen keeps ordinary commands off the interpreter ---
REAL_PY="$(command -v python3)"
SHIM="${WORK}/shim"
mkdir -p "${SHIM}"
printf '#!/bin/bash\necho x >>"%s/pycount"\nexec "%s" "$@"\n' "${WORK}" "${REAL_PY}" >"${SHIM}/python3"
chmod +x "${SHIM}/python3"
python_starts() { # <payload> -> number of python3 starts the hook made
	rm -f "${WORK}/pycount"
	printf '%s' "$1" | PATH="${SHIM}:${PATH}" "${HOOK}" >/dev/null 2>&1
	if [ -f "${WORK}/pycount" ]; then wc -l <"${WORK}/pycount" | tr -d ' '; else echo 0; fi
}
mk_described() { # <command> <description>
	CMD_ARG="$1" DESC_ARG="$2" python3 -c 'import json,os; print(json.dumps({"session_id":"s","tool_name":"Bash","cwd":"/tmp","tool_input":{"command":os.environ["CMD_ARG"],"description":os.environ["DESC_ARG"]}}))'
}
for c in "git status" "ls -la" "rg foo 2>/dev/null" "go test ./... 2>&1 | tail -5" "gh pr view 12 --json state 2> /dev/null"; do
	n="$(python_starts "$(mk_described "${c}" "Show unused ports, parsed and closed, guaranteed to pass")")"
	[ "${n}" = 0 ] && ok "no python start for: ${c}" || no "no python start for: ${c} (${n} starts)"
done
n="$(python_starts "$(mk_described "echo hi > ${REPO}/notes.txt" "write a note")")"
[ "${n}" = 1 ] && ok "a Bash write costs exactly one python start" || no "a Bash write costs exactly one python start (${n})"
n="$(python_starts "$(SID_ARG=s FP_ARG="${GO}" python3 -c 'import json,os; print(json.dumps({"session_id":os.environ["SID_ARG"],"tool_name":"Edit","tool_input":{"file_path":os.environ["FP_ARG"]}}))')")"
[ "${n}" = 1 ] && ok "an Edit costs exactly one python start" || no "an Edit costs exactly one python start (${n})"

# The screen promises a superset of the writes the helper reads. The rows below
# follow the "Recognized writes" list in bash-write-targets.py's docstring, one
# command per listed form, plus a quote-split and a continuation-split spelling.
# For each, the helper must report a target and the hook must start it; a
# read-only command gets neither. The rows are written by hand: a form added to
# that list needs a row here.
superset_row() { # <command>
	local out label="${1//${NL}/<newline>}"
	out="$(targets_of "$1")"
	n="$(python_starts "$(mk_payload "${REPO}" "$1")")"
	if [ -n "${out}" ] && [ "${n}" -ge 1 ]; then ok "screen covers helper write: ${label}"; else no "screen covers helper write: ${label} (targets=${out:-none}, starts=${n})"; fi
}
cleanup_markers
for c in "echo x > pkg/x.go" "echo x >> pkg/x.go" "echo x >| pkg/x.go" "echo x &> pkg/x.go" \
	"echo x &>> pkg/x.go" "echo x 2> pkg/x.go" "echo x | tee pkg/x.go" "echo x | tee -a pkg/x.go" \
	"sed -i s/a/b/ pkg/x.go" "sed --in-place s/a/b/ pkg/x.go" "sed -i.bak s/a/b/ pkg/x.go" \
	"sed -i '' s/a/b/ pkg/x.go" "perl -i -pe s/a/b/ pkg/x.go" \
	"perl -pi -e s/a/b/ pkg/x.go" "cp a.txt pkg/x.go" "mv a.txt pkg/x.go" "cp -t pkg a.go" "cp a.go pkg" \
	"python3 -c 'open(\"pkg/x.go\", \"w\")'" \
	"python3 -c 'from pathlib import Path; Path(\"pkg/x.go\").write_text(\"x\")'" \
	"python3 -c 'from pathlib import Path; Path(\"pkg/x.go\").write_bytes(b\"x\")'" \
	"python3 -c 'from pathlib import Path; Path(\"pkg/x.go\").open(\"w\")'" \
	"python3 -c 'p = \"pkg/x.go\"; open(p, \"a\")'" \
	"python3 -c 'from pathlib import Path; p = Path(\"pkg/x.go\"); p.write_text(\"x\")'" \
	"python3 <<'EOF'${NL}open(\"pkg/x.go\", \"w\")${NL}EOF" \
	"echo 'open(\"pkg/x.go\", \"w\")' | python3" \
	"perl -e 'open(F, \">\", \"pkg/x.go\")'" "perl -e 'open(F, \">pkg/x.go\")'" \
	"echo x | t'e'e pkg/x.go" "s\\${NL}ed -i s/a/b/ pkg/x.go"; do
	superset_row "${c}"
done
cleanup_markers
out="$(targets_of "cat pkg/x.go")"
n="$(python_starts "$(mk_payload "${REPO}" "cat pkg/x.go")")"
[ -z "${out}" ] && [ "${n}" = 0 ] && ok "read-only command: no helper target, no python start" ||
	no "read-only command: no helper target, no python start (targets=${out:-none}, starts=${n})"
GH_CWD="${WORK}/tmp.gh-tag-dir"
mkdir -p "${GH_CWD}"
n="$(python_starts "$(mk_payload "${GH_CWD}" "cat pkg/x.go")")"
[ "${n}" = 0 ] && ok "read-only command with gh/tag in cwd: no python start" ||
	no "read-only command with gh/tag in cwd: no python start (starts=${n})"

# --- helper failure fails open, but leaves a telemetry event ---
XDG="${WORK}/xdg"
helper_error_events() { rg -c 'nudge-helper-error' "${XDG}/eshu-agent-kit/skills-usage.jsonl" 2>/dev/null || echo 0; }
LIBDIR="${REPO}/.claude/hooks/lib"
cleanup_markers
# A partial install: real copies (not symlinks into the kit) with the lexer gone.
PARTIAL="${WORK}/partial"
mkdir -p "${PARTIAL}/lib"
cp "${KIT}/hooks/skill-nudge.sh" "${PARTIAL}/"
cp "${KIT}/hooks/lib/"* "${PARTIAL}/lib/"
rm "${PARTIAL}/lib/bash_shell_lex.py"
LAST_RC=0
printf '%s' "$(mk_payload "${REPO}" "echo hi > ${GO}")" | XDG_DATA_HOME="${XDG}" ESHU_SKILLS_TELEMETRY_OFF=0 "${PARTIAL}/skill-nudge.sh" >/dev/null 2>&1 || LAST_RC=$?
[ "${LAST_RC}" -eq 0 ] && ok "broken helper import fails open" || no "broken helper import fails open (rc=${LAST_RC})"
[ "$(helper_error_events)" = 1 ] && ok "broken helper import records a nudge-helper-error event" || no "broken helper import records a nudge-helper-error event ($(helper_error_events))"
# The helper that would have named the session is the thing that failed, so the
# event carries the id the hook read straight from the payload.
helper_error_sessions() {
	python3 - "${XDG}/eshu-agent-kit/skills-usage.jsonl" <<'PY'
import json, sys
print(",".join(sorted(json.loads(l).get("session", "") for l in open(sys.argv[1]) if "nudge-helper-error" in l)))
PY
}
[ "$(helper_error_sessions)" = "${SID12}" ] && ok "helper-error event carries the payload session id" ||
	no "helper-error event carries the payload session id ($(helper_error_sessions))"
mv "${LIBDIR}/bash-write-targets.py" "${WORK}/targets.bak"
LAST_RC=0
printf '%s' "$(mk_payload "${REPO}" "echo hi > ${GO}")" | XDG_DATA_HOME="${XDG}" ESHU_SKILLS_TELEMETRY_OFF=0 "${HOOK}" >/dev/null 2>&1 || LAST_RC=$?
mv "${WORK}/targets.bak" "${LIBDIR}/bash-write-targets.py"
[ "${LAST_RC}" -eq 0 ] && [ "$(helper_error_events)" = 2 ] &&
	ok "missing helper fails open and records an event" || no "missing helper fails open and records an event (rc=${LAST_RC}, events=$(helper_error_events))"
[ "$(helper_error_sessions)" = "${SID12},${SID12}" ] && ok "missing-helper event carries the payload session id" ||
	no "missing-helper event carries the payload session id ($(helper_error_sessions))"
expect 2 "RED helper restored: gate blocks again" "${REPO}" "echo hi > ${GO}"

# --- Explicit override applies to Bash writes too ---
cleanup_markers
touch "/tmp/claude-skill-override-${SID12}"
expect 0 "GREEN override file unlocks a Bash write" "${REPO}" "echo hi > ${GO}"
cleanup_markers

printf '%s passed, %s failed\n' "${PASS}" "${FAIL}"
[ "${FAIL}" -eq 0 ]
