#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/tests/test-skill-nudge-interp.sh - hermetic seeded RED/GREEN tests for
# the interpreter and stdin-as-code parsing of the Bash path of
# hooks/skill-nudge.sh (#170): when piped or heredoc text is the program a
# python/perl runs, a governed write inside it is refused until the governing
# skill is loaded. Parsing lives in hooks/lib/bash_interp.py.
#
# The hook runs through its own `#!/bin/bash` shebang (macOS bash 3.2), not
# through the PATH bash this script runs under.
set -uo pipefail

export ESHU_SKILLS_TELEMETRY_OFF=1
unset KIT_GLOBAL_HOOK KIT_GLOBAL_PEER KIT_HARNESS
KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK="$(mktemp -d)"
SID="interp170-test-session"
SID12="${SID:0:12}"
cleanup() {
	rm -rf "${WORK}"
	rm -f "/tmp/claude-skill-loaded-${SID12}-"* "/tmp/claude-skill-override-${SID12}"
}
trap cleanup EXIT
cleanup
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

REPO="${WORK}/consumer"
mkdir -p "${REPO}/pkg" "${REPO}/docs/public"
git -C "${REPO}" init -q
"${KIT}/install.sh" --hooks --repo "${REPO}" >/dev/null 2>&1
HOOK="${REPO}/.claude/hooks/skill-nudge.sh"
HELPER="${KIT}/hooks/lib/bash-write-targets.py"
GO="${REPO}/pkg/x.go"

mk_payload() { # <cwd> <command>
	CWD_ARG="$1" CMD_ARG="$2" SID_ARG="${SID}" python3 - <<'PY'
import json, os
print(json.dumps({
    "session_id": os.environ["SID_ARG"],
    "tool_name": "Bash",
    "cwd": os.environ["CWD_ARG"],
    "tool_input": {"command": os.environ["CMD_ARG"]},
}))
PY
}
LAST_ERR=""
run_hook() { # <stdin-text> -> sets LAST_RC, LAST_ERR
	LAST_RC=0
	LAST_ERR="$(printf '%s' "$1" | "${HOOK}" 2>&1 >/dev/null)" || LAST_RC=$?
}
expect() { # <want-rc> <label> <cwd> <command>
	run_hook "$(mk_payload "$3" "$4")"
	if [ "${LAST_RC}" -eq "$1" ]; then ok "$2"; else no "$2 (want exit $1, got ${LAST_RC}: ${LAST_ERR})"; fi
}
# <command> -> newline-separated paths the helper reports (lines 1-2 are the session id and cwd)
targets_of() {
	mk_payload "${REPO}" "$1" | python3 "${HELPER}" | sed 1,2d
}
expect_no_targets() { # <label> <command>
	local out
	out="$(targets_of "$2")"
	[ -z "${out}" ] && ok "helper: ${1}" || no "helper: ${1} (got: ${out})"
}

# Stdin is code only for a bare interpreter (`python3`, `python3 -`, `perl`):
# with -m, -c or a script operand the piped or heredoc text is data.
expect_no_targets "echo into python3 -m json.tool is data, not code" "echo \"open('x.go','w')\" | python3 -m json.tool"
expect_no_targets "echo into python3 -c reading stdin is data, not code" "echo \"open('x.go','w')\" | python3 -c 'import sys; print(sys.stdin.read())'"
expect_no_targets "echo into python3 script.py is data, not code" "echo \"open('x.go','w')\" | python3 scripts/count.py"
expect_no_targets "heredoc into python3 -m json.tool is data, not code" "python3 -m json.tool <<EOF
open('x.go','w')
EOF"
expect_no_targets "echo into perl script.pl is data, not code" "echo \"open(F, '>x.go')\" | perl scripts/count.pl"
[ "$(targets_of "python3 -u - <<EOF
open('${GO}','w')
EOF")" = "${GO}" ] && ok "helper: heredoc into python3 -u - is scanned" || no "helper: heredoc into python3 -u - is scanned"
[ "$(targets_of "echo \"open(F, '>${GO}')\" | perl")" = "${GO}" ] &&
	ok "helper: echo piped into bare perl is scanned" || no "helper: echo piped into bare perl is scanned"
expect 2 "RED echo piped into python3 on the next line is refused" "${REPO}" "echo \"open('${GO}','w').write('x')\" |
python3"
expect 2 "RED uvx python -c write is refused" "${REPO}" "uvx python -c \"open('${GO}','w')\""
expect 2 "RED uv tool run python -c write is refused" "${REPO}" "uv tool run python -c \"open('${GO}','w')\""
expect 2 "RED uvx --from pkg python -c write is refused" "${REPO}" "uvx --from requests python -c \"open('${GO}','w')\""

# Fail closed (#170): piped or heredoc text is read as data only when a
# left-to-right parse positively finds -c/-m (python), -e/-E (perl) or a real
# script operand. An option value that merely contains those letters, an
# operand that names stdin, and an unknown long option all still scan stdin.
PYW="open('${GO}','w').write('x')"
PLW="open(F, '>${GO}')"
scan_row() { # <interpreter and args> <code>: piped and heredoc forms both refused
	local invoke="$1" code="$2"
	[ "$(targets_of "echo \"${code}\" | ${invoke}")" = "${GO}" ] &&
		ok "helper: piped into '${invoke}' is scanned" || no "helper: piped into '${invoke}' is scanned"
	[ "$(targets_of "${invoke} <<EOF
${code}
EOF")" = "${GO}" ] &&
		ok "helper: heredoc into '${invoke}' is scanned" || no "helper: heredoc into '${invoke}' is scanned"
}
for inv in "python3 -Wonce" "python3 -Ximporttime" "python3 -uW ignore" "python3 -W ignore -" "python3 -X dev -" \
	"python3 /dev/stdin" "python3 /dev/fd/0" "python3 /proc/self/fd/0" "python3 -- -" "python3 -- /dev/stdin" \
	"python3 --check-hash-based-pycs always -" "python3 --check-hash-based-pycs always" "python3 --not-an-option" \
	"python3 -I -" "python3 -Q" "python3 --not-an-option scripts/count.py" "python3 --check-hash-based-pycs"; do
	scan_row "${inv}" "${PYW}"
done
for inv in "perl -MFile::Temp" "perl -Ilib/Perl -" "perl -I lib -" "perl /dev/stdin" "perl -- -" "perl -l -0777" "perl -pi" "perl -Z"; do
	scan_row "${inv}" "${PLW}"
done
expect 2 "RED perl -MFile::Temp heredoc is refused" "${REPO}" "perl -MFile::Temp <<EOF
open(F, '>${GO}')
EOF"
expect 2 "RED perl -Ilib/Perl - pipe is refused" "${REPO}" "echo \"open(F, '>${GO}')\" | perl -Ilib/Perl -"
expect 2 "RED python3 -Wonce pipe is refused" "${REPO}" "echo \"${PYW}\" | python3 -Wonce"
expect 2 "RED python3 -Ximporttime heredoc is refused" "${REPO}" "python3 -Ximporttime <<EOF
${PYW}
EOF"
expect 2 "RED python3 -uW ignore pipe is refused" "${REPO}" "echo \"${PYW}\" | python3 -uW ignore"
expect 2 "RED python3 /dev/stdin pipe is refused" "${REPO}" "echo \"${PYW}\" | python3 /dev/stdin"
expect 2 "RED python3 /dev/stdin heredoc is refused" "${REPO}" "python3 /dev/stdin <<EOF
${PYW}
EOF"
expect 2 "RED python3 /dev/fd/0 heredoc is refused" "${REPO}" "python3 /dev/fd/0 <<EOF
${PYW}
EOF"
expect 2 "RED perl /dev/stdin pipe is refused" "${REPO}" "echo \"open(F, '>${GO}')\" | perl /dev/stdin"
expect 2 "RED python3 -- - heredoc is refused" "${REPO}" "python3 -- - <<EOF
${PYW}
EOF"
expect 2 "RED python3 --check-hash-based-pycs always - pipe is refused" "${REPO}" "echo \"${PYW}\" | python3 --check-hash-based-pycs always -"
# Data forms stay clean: a switch or operand that proves stdin is not the program.
for inv in "python3 -m json.tool" "python3 -c 'import sys; print(sys.stdin.read())'" "python3 -uc 'print(1)'" \
	"python3 -I -c 'print(1)'" "python3 -Wonce -m json.tool" "python3 -W ignore scripts/count.py" \
	"python3 -- scripts/count.py" "python3 scripts/count.py" "perl scripts/count.pl" "perl -I lib scripts/count.pl" \
	"perl -MFile::Temp scripts/count.pl" "perl -pe 's/a/b/'" "perl -Mstrict -e 'print 1'" "perl -ne 'print'" "perl -- scripts/count.pl"; do
	expect_no_targets "stdin is data for '${inv}'" "echo \"${PYW}; open(F, '>${GO}')\" | ${inv}"
done
expect_no_targets "a reset after ; drops the upstream echo" "echo \"${PYW}\" | true; python3"
expect_no_targets "a reset after && drops the upstream echo" "echo \"${PYW}\" | true && python3"

# uvx / uv tool run: skip options of any shape to the first python or perl word.
for inv in "uvx -w X python" "uvx --index X python3" "uvx --index-url X python" "uvx --constraints X python" \
	"uvx python@3.12" "uvx --from x python" "uv tool run --from x python" "uv tool run -w X python" \
	"uv tool run --index-url X python3.12" "uvx --from pkg --with a python3 -u"; do
	[ "$(targets_of "${inv} -c \"${PYW}\"")" = "${GO}" ] &&
		ok "helper: '${inv} -c' write is seen" || no "helper: '${inv} -c' write is seen"
done
[ "$(targets_of "uvx --from pkg perl -e \"${PLW}\"")" = "${GO}" ] &&
	ok "helper: uvx perl -e write is seen" || no "helper: uvx perl -e write is seen"
expect_no_targets "uvx of a non-interpreter tool is not a write" "uvx ruff check ."
expect 2 "RED uvx python@3.12 -c write is refused" "${REPO}" "uvx python@3.12 -c \"${PYW}\""

# --- round 5: the value of --python/-p is not the program (P1-1) ---
for inv in "uvx --python python3.12 python -" "uvx -p python3.12 python" "uv tool run --python python3.12 python -" \
	"uv tool run -p python3.12 python3" "uvx --python=python3.12 python -" "uvx --python 3.12 python -" \
	"uvx --python=/usr/bin/python3.12 python -" "uvx -p /usr/bin/python3.12 python" "uvx --from pkg --python python3.12 python -" \
	"uvx -w python3 python -" "uvx --with python3 python -" "uv tool run -w python3 python -"; do
	expect 2 "RED echo | ${inv} is refused" "${REPO}" "echo \"${PYW}\" | ${inv}"
done
expect 2 "RED uvx -p python3.12 python heredoc is refused" "${REPO}" "uvx -p python3.12 python <<EOF
${PYW}
EOF"
expect 2 "RED echo | /usr/bin/python3 - stays refused" "${REPO}" "echo \"${PYW}\" | /usr/bin/python3 -"
expect 2 "RED echo | uvx /usr/bin/python3 - is refused (absolute interpreter path)" "${REPO}" "echo \"${PYW}\" | uvx /usr/bin/python3 -"
for inv in "uvx pyright src/python" "uvx pyright ./src/python" "uvx --python python3.12 ruff check" "uvx -p python3.12 ruff check -" \
	"uv tool run --python python3.12 ruff check -"; do
	expect_no_targets "echo | ${inv} has no targets" "echo \"${PYW}\" | ${inv}"
done

# --- python3 -i keeps reading stdin after -c / -m / a script (advisory 1) ---
for inv in "python3 -i -c pass" "python3 -ic pass" "python3 -i -m json.tool" "python3 -i scripts/count.py" "python3 -Wonce -i -c pass"; do
	scan_row "${inv}" "${PYW}"
done
expect_no_targets "python3 -c with a trailing i in the code value is not -i" "echo \"${PYW}\" | python3 -ci"

# --- other spellings of the stdin operand (advisory 2) ---
for inv in "python3 //dev/stdin" "python3 /dev/./stdin" "python3 /dev//fd/0" "python3 /proc/self/../self/fd/0" \
	"python3 -- //dev/stdin" "python3 /dev/fd/./0" "python3 ///proc/self/fd/0"; do
	scan_row "${inv}" "${PYW}"
done
scan_row "perl //dev/stdin" "${PLW}"
scan_row "perl /dev/./stdin" "${PLW}"
for inv in "python3 ./dev/stdin" "python3 //usr/bin/count.py" "python3 /dev/stdinx" "perl ./dev/stdin"; do
	expect_no_targets "stdin is data for '${inv}'" "echo \"${PYW}; open(F, '>${GO}')\" | ${inv}"
done

# --- here-string is the program on stdin (advisory 3) ---
for inv in "python3 -" "python3" "python3 -u -"; do
	[ "$(targets_of "${inv} <<<\"${PYW}\"")" = "${GO}" ] &&
		ok "helper: here-string into '${inv}' is scanned" || no "helper: here-string into '${inv}' is scanned"
done
[ "$(targets_of "perl <<<\"${PLW}\"")" = "${GO}" ] && ok "helper: here-string into perl is scanned" || no "helper: here-string into perl is scanned"
expect 2 "RED python3 - here-string is refused" "${REPO}" "python3 - <<<\"${PYW}\""
expect_no_targets "here-string into python3 -m json.tool is data" "python3 -m json.tool <<<\"${PYW}\""
expect_no_targets "here-string into cat is data" "cat <<<\"${PYW}\""
expect_no_targets "here-string into python3 -c is data" "python3 -c 'import sys; print(sys.stdin.read())' <<<\"${PYW}\""

# --- timeout / gtimeout wrap the interpreter (advisory 3) ---
for inv in "timeout 5 python3" "timeout 5s python3 -" "timeout -s KILL 5 python3" "timeout --signal=KILL -k 3 5 python3 -" \
	"timeout -k 3 --foreground 5 python3" "gtimeout 5 python3" "timeout -- 5 python3" "timeout 5 uvx python" "timeout 5 /usr/bin/python3 -"; do
	scan_row "${inv}" "${PYW}"
done
scan_row "timeout 9 perl" "${PLW}"
[ "$(targets_of "timeout 5 python3 -c \"${PYW}\"")" = "${GO}" ] && ok "helper: timeout 5 python3 -c write is seen" || no "helper: timeout 5 python3 -c write is seen"
expect 2 "RED echo | timeout 5 python3 is refused" "${REPO}" "echo \"${PYW}\" | timeout 5 python3"
expect_no_targets "stdin is data for timeout 5 python3 -m json.tool" "echo \"${PYW}\" | timeout 5 python3 -m json.tool"
expect_no_targets "stdin is data for timeout 5 cat" "echo \"${PYW}\" | timeout 5 cat"
expect_no_targets "timeout with no command is not a write" "timeout 5"

# --- round 6 advisories ---
# `uv tool run` takes the same value flags as uvx, `--from` included.
for inv in "uv tool run --from python3 python -" "uv tool run --from python3 python" "uv tool run -w python3 --from python3 python -"; do
	expect 2 "RED echo | ${inv} is refused" "${REPO}" "echo \"${PYW}\" | ${inv}"
done
expect 2 "RED uv tool run --from python3 python heredoc is refused" "${REPO}" "uv tool run --from python3 python <<EOF
${PYW}
EOF"
# An absolute interpreter path after an option the table does not list is still found.
scan_row "uvx --unlisted X /usr/bin/python3 -" "${PYW}"
# Free-threaded builds carry a `t` suffix.
for inv in "python3.13t" "python3.13t -u -" "uvx python3.13t" "uvx --unlisted X python3.13t -" "/usr/bin/python3.13t -" "timeout 5 python3.13t"; do
	scan_row "${inv}" "${PYW}"
done
[ "$(targets_of "python3.13t -c \"${PYW}\"")" = "${GO}" ] && ok "helper: python3.13t -c write is seen" || no "helper: python3.13t -c write is seen"
expect_no_targets "stdin is data for python3.13t -m json.tool" "echo \"${PYW}\" | python3.13t -m json.tool"

# --- pypy and versioned perl (advisory 3) ---
# uvx and uv tool run find the interpreter by name, so these need their own rows.
for inv in "uvx pypy3" "uvx pypy3.10 -u -" "uv tool run pypy3" "uvx --python python3.12 pypy3 -" "uvx --unlisted-flag X pypy3 -"; do
	scan_row "${inv}" "${PYW}"
done
scan_row "uvx perl5.34" "${PLW}"
scan_row "uvx --unlisted-flag X perl5.34 -" "${PLW}"
scan_row "uv tool run perl5.34 -w -" "${PLW}"
for inv in "pypy3" "pypy" "pypy3.10 -u -" "/usr/bin/pypy3 -"; do
	scan_row "${inv}" "${PYW}"
done
scan_row "perl5.34" "${PLW}"
scan_row "perl5.34 -w -" "${PLW}"
[ "$(targets_of "pypy3 -c \"${PYW}\"")" = "${GO}" ] && ok "helper: pypy3 -c write is seen" || no "helper: pypy3 -c write is seen"
[ "$(targets_of "perl5.34 -e \"${PLW}\"")" = "${GO}" ] && ok "helper: perl5.34 -e write is seen" || no "helper: perl5.34 -e write is seen"
[ "$(targets_of "perl5.34 -pi -e s/a/b/ ${GO}")" = "${GO}" ] && ok "helper: perl5.34 -pi write is seen" || no "helper: perl5.34 -pi write is seen"
expect_no_targets "stdin is data for pypy3 -m json.tool" "echo \"${PYW}\" | pypy3 -m json.tool"
expect_no_targets "stdin is data for perl5.34 script.pl" "echo \"${PLW}\" | perl5.34 scripts/count.pl"

# --- an unknown short letter fails closed even before a later -c / -e (P3-2) ---
scan_row "python3 -Q -c pass" "${PYW}"
scan_row "perl -Z -e 1" "${PLW}"

printf '%s passed, %s failed\n' "${PASS}" "${FAIL}"
[ "${FAIL}" -eq 0 ]
