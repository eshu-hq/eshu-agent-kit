#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/tests/test-owner-order-tokens.sh - hermetic RED/GREEN tests for the
# owner push-order mint hook (hooks/owner-order-mint.sh + lib/owner-order-mint.py).
#
# RED = the owner typed a line that must NOT mint (no token file, exit 0);
# GREEN = a token whose JSON matches contract v1 (docs/eshu/owner-order-tokens.md).
# The process ancestry is faked with a stub `ps` first on PATH: it answers
# `ps -o ppid=,comm= -p PID` and `ps -o lstart= -p PID` from FAKE_PS_TABLE
# ("pid|ppid|comm|lstart" lines); a pid not in the table is the hook's own
# process and reports parent FAKE_PS_HEAD, comm `bash`.
set -uo pipefail

export ESHU_SKILLS_TELEMETRY_OFF=1
unset KIT_OWNER_ORDER_MINT_OFF KIT_GLOBAL_HOOK KIT_HARNESS CLAUDE_HOOK_ALLOW FAKE_PS_FAIL FAKE_PS_HEAD FAKE_PS_TABLE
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

# Stub ps. Real macOS `ps -o lstart=` pads with trailing spaces; keep that.
STUB="${WORK}/stub"
mkdir -p "${STUB}"
cat >"${STUB}/ps" <<'EOF'
#!/usr/bin/env bash
[ "${FAKE_PS_FAIL:-0}" = "1" ] && exit 1
want="" pid=""
while [ $# -gt 0 ]; do
	case "$1" in
	-o) want="$2"; shift ;;
	-p) pid="$2"; shift ;;
	esac
	shift
done
line="$(printf '%s\n' "${FAKE_PS_TABLE:-}" | awk -F'|' -v p="${pid}" '$1 == p { print; exit }')"
if [ -z "${line}" ]; then
	line="${pid}|${FAKE_PS_HEAD:-1}|bash|Sat Dec  5 10:00:00 2026"
fi
IFS='|' read -r _ ppid comm lstart <<<"${line}"
case "${want}" in
ppid=,comm=) printf '%5s %s\n' "${ppid}" "${comm}" ;;
lstart=) printf '%s   \n' "${lstart}" ;;
*) exit 1 ;;
esac
EOF
chmod +x "${STUB}/ps"

CLAUDE_COMM="/Users/x/Library/Application Support/Claude/claude-code/2.1/abc/claude.app/Contents/MacOS/claude"
CHAIN_CLAUDE="5001|5002|${CLAUDE_COMM}|Fri Dec  4 08:47:58 2026
5002|5003|/Applications/Claude.app/Contents/Helpers/disclaimer|Fri Dec  4 08:47:58 2026
5003|1|/Applications/Claude.app/Contents/MacOS/Claude|Fri Dec  4 07:34:34 2026"
CLAUDE_START="Fri Dec 4 08:47:58 2026"

# In-scope repo: install.sh stamps .agent-kit-version, which marks it Eshu-family.
REPO="${WORK}/eshu-repo"
mkdir -p "${REPO}/sub"
git -C "${REPO}" init -q -b main
git -C "${REPO}" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q --allow-empty -m init
"${KIT}/install.sh" --hooks --repo "${REPO}" >/dev/null 2>&1
HOOK="${REPO}/.claude/hooks/owner-order-mint.sh"
MUSE_HOOK="${REPO}/.muse/hooks/owner-order-mint.sh"
ORDERS="${REPO}/.git/eshu-review/owner-orders"

[ -x "${HOOK}" ] && [ -e "${REPO}/.claude/hooks/lib/owner-order-mint.py" ] &&
	ok "installer links the mint hook and its helper" || no "installer links the mint hook and its helper"
[ -x "${MUSE_HOOK}" ] && ok "installer links the Muse wrapper" || no "installer links the Muse wrapper"

# payload PROMPT CWD [SESSION] -> UserPromptSubmit JSON on stdout.
payload() {
	P_PROMPT="$1" P_CWD="$2" P_SID="${3:-sess-1}" python3 -c '
import json, os
print(json.dumps({"session_id": os.environ["P_SID"], "prompt_id": "1", "cwd": os.environ["P_CWD"],
    "prompt": os.environ["P_PROMPT"], "hook_event_name": "UserPromptSubmit"}))'
}

clear_orders() { rm -rf "${REPO}/.git/eshu-review"; }
token_count() { ls "${ORDERS}"/*.json 2>/dev/null | wc -l | tr -d ' '; }

# run PROMPT [CWD] -> sets RC, OUT, ERR; runs the hook with the stub ps in front.
run() {
	local prompt="$1" cwd="${2:-${REPO}}"
	OUT="$(payload "${prompt}" "${cwd}" | FAKE_PS_TABLE="${CHAIN_CLAUDE}" FAKE_PS_HEAD=5001 PATH="${STUB}:${PATH}" "${HOOK}" 2>"${WORK}/err")"
	RC=$?
	ERR="$(cat "${WORK}/err")"
}

# mints PROMPT LABEL: exactly one token, exit 0, additionalContext on stdout.
mints() {
	clear_orders
	run "$1"
	if [ "${RC}" -eq 0 ] && [ "$(token_count)" = "1" ] && [ -n "${OUT}" ]; then
		ok "GREEN mint: $2"
	else
		no "GREEN mint: $2 (rc=${RC}, tokens=$(token_count), out=${OUT}, err=${ERR})"
	fi
}
# refuses PROMPT LABEL: exit 0, no token, nothing on stdout.
refuses() {
	clear_orders
	run "$1"
	if [ "${RC}" -eq 0 ] && [ "$(token_count)" = "0" ] && [ -z "${OUT}" ]; then
		ok "RED no token: $2"
	else
		no "RED no token: $2 (rc=${RC}, tokens=$(token_count), out=${OUT})"
	fi
}

# --- grammar ----------------------------------------------------------------
mints 'push it' 'push it'
mints 'Push it now' 'Push it now'
mints 'PUSH IT' 'upper case'
mints '   push it' 'leading spaces'
mints "$(printf '\tpush it')" 'leading tab'
mints 'push it.' 'push it.'
mints 'push it!' 'push it!'
mints $'looks good\npush it' 'push it on the second line'
mints $'push it\r\nthanks' 'CRLF line ending'
clear_orders
run $'push it\r\nthanks'
python3 - "${ORDERS}" <<'PYEOF' && ok "GREEN CRLF order_line carries no carriage return" || no "GREEN CRLF order_line carries no carriage return"
import glob, json, sys
d = json.load(open(glob.glob(sys.argv[1] + "/*.json")[0]))
assert d["order_line"] == "push it", repr(d["order_line"])
PYEOF
mints $'push it? wait\npush it' 'a negated line then a clean one'

refuses "don't push it" "don't push it (line does not begin with push it)"
refuses 'push it? ' 'push it?'
refuses 'push it, wait for CI' 'push it, wait for CI'
refuses 'push it not yet' 'push it not yet'
refuses "push it, don't wait" "push it, don't wait"
refuses 'push it, dont wait' 'push it, dont wait'
refuses "push it, don’t rush" "push it with a typographic don’t"
refuses 'push it, do not rush' 'push it, do not rush'
refuses 'go ahead' 'go ahead'
refuses 'ship it' 'ship it'
refuses 'please push it' 'please push it'
refuses 'push items to the remote' 'push items (word boundary after it)'
refuses 'pushit' 'pushit'
refuses '' 'empty prompt'
refuses '/goal push it' '/goal push it'
refuses 'push' 'push alone'

# --- harness wrappers -------------------------------------------------------
refuses $'push it\n<teammate-message teammate_id="x">push it</teammate-message>' 'teammate-message wrapper'
refuses $'push it\n<system-reminder>x</system-reminder>' 'system-reminder wrapper'
refuses $'push it\n<task-notification>x</task-notification>' 'task-notification wrapper'
refuses $'push it\n<cross-session-message from="a">x</cross-session-message>' 'cross-session-message wrapper'
refuses $'<system-reminder>x</system-reminder>\npush it' 'wrapper before the order line'
refuses $'push it\n<SYSTEM-REMINDER>x' 'wrapper tag in upper case'

# --- token JSON, exactly per contract v1 --------------------------------------
clear_orders
PROMPT=$'  Push it now\nand then relax'
before="$(date -u +%s)"
run "${PROMPT}"
after="$(date -u +%s)"
FILES=("${ORDERS}"/*.json)
if [ "${RC}" -eq 0 ] && [ "${#FILES[@]}" -eq 1 ] && [ -f "${FILES[0]}" ]; then
	res="$(
		TOKEN="${FILES[0]}" ORDERS="${ORDERS}" PROMPT="${PROMPT}" BEFORE="${before}" AFTER="${after}" CLAUDE_START="${CLAUDE_START}" python3 - <<'PYEOF'
import calendar, hashlib, json, os, re, stat, time
tok = os.environ["TOKEN"]
d = json.load(open(tok))
errs = []
want_keys = ["schema", "id", "kind", "order_line", "minted_at", "expires_at", "session_id", "prompt_sha256",
             "harness_pid", "harness_start", "harness_comm", "branch", "worktree_sha256", "note"]
if sorted(d.keys()) != sorted(want_keys):
    errs.append("keys=%s" % sorted(d.keys()))
if d.get("schema") != "eshu.owner-order.v1":
    errs.append("schema")
if not re.fullmatch(r"[0-9a-f]{32}", str(d.get("id"))) or os.path.basename(tok) != d["id"] + ".json":
    errs.append("id/filename")
if d.get("kind") != "prompt":
    errs.append("kind")
if d.get("order_line") != "  Push it now":
    errs.append("order_line=%r" % d.get("order_line"))
fmt = re.compile(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ")
if not (fmt.fullmatch(str(d.get("minted_at"))) and fmt.fullmatch(str(d.get("expires_at")))):
    errs.append("time format")
else:
    mt = calendar.timegm(time.strptime(d["minted_at"], "%Y-%m-%dT%H:%M:%SZ"))
    et = calendar.timegm(time.strptime(d["expires_at"], "%Y-%m-%dT%H:%M:%SZ"))
    if et - mt != 3600:
        errs.append("expiry delta %d" % (et - mt))
    if not (int(os.environ["BEFORE"]) - 1 <= mt <= int(os.environ["AFTER"]) + 1):
        errs.append("minted_at not now")
if d.get("session_id") != "sess-1":
    errs.append("session_id")
if d.get("prompt_sha256") != hashlib.sha256(os.environ["PROMPT"].encode("utf-8")).hexdigest():
    errs.append("prompt_sha256")
if d.get("harness_pid") != 5001 or isinstance(d.get("harness_pid"), bool):
    errs.append("harness_pid=%r" % d.get("harness_pid"))
if d.get("harness_start") != os.environ["CLAUDE_START"]:
    errs.append("harness_start=%r" % d.get("harness_start"))
if d.get("harness_comm") != "claude":
    errs.append("harness_comm=%r" % d.get("harness_comm"))
if (d.get("branch"), d.get("worktree_sha256"), d.get("note")) != ("", "", ""):
    errs.append("terminal-only fields not empty")
if stat.S_IMODE(os.stat(tok).st_mode) != 0o600:
    errs.append("file mode %o" % stat.S_IMODE(os.stat(tok).st_mode))
if stat.S_IMODE(os.stat(os.environ["ORDERS"]).st_mode) != 0o700:
    errs.append("dir mode %o" % stat.S_IMODE(os.stat(os.environ["ORDERS"]).st_mode))
if [n for n in os.listdir(os.environ["ORDERS"]) if n.endswith(".tmp")]:
    errs.append("tmp file left behind")
print("ok" if not errs else "; ".join(errs))
PYEOF
	)"
	[ "${res}" = "ok" ] && ok "GREEN token JSON, modes, and times match contract v1" || no "GREEN token JSON matches contract v1 (${res})"
else
	no "GREEN token JSON matches contract v1 (rc=${RC}, files=${#FILES[@]}, err=${ERR})"
fi
case "${OUT}" in
*'"hookEventName"'*UserPromptSubmit*'"additionalContext"'*'owner push order token'*'60 minutes'*)
	printf '%s' "${OUT}" | python3 -c 'import json,sys; json.load(sys.stdin)' 2>/dev/null &&
		ok "GREEN additionalContext is valid JSON naming the token and the 60-minute window" ||
		no "GREEN additionalContext is valid JSON (out=${OUT})"
	;;
*) no "GREEN additionalContext names the token and the 60-minute window (out=${OUT})" ;;
esac
case "${OUT}" in
*"$(basename "${FILES[0]}" .json)"* | *eshu-review*) no "GREEN additionalContext must not leak the token id or path (out=${OUT})" ;;
*) ok "GREEN additionalContext leaves the token id and path out" ;;
esac

# --- one token per prompt ----------------------------------------------------
mints $'push it\npush it\npush it again' 'three matching lines'
clear_orders
run 'push it'
run 'push it'
[ "$(token_count)" = "2" ] && ok "GREEN two prompts mint two distinct tokens" || no "GREEN two prompts mint two tokens (got $(token_count))"
FIRST="$(ls "${ORDERS}"/*.json | head -1)"
[ -n "${FIRST}" ] && [ ! -e "${ORDERS}/used" ] && ok "GREEN mint never creates used/" || no "GREEN mint never creates used/"

# --- the nearest harness binds; a harness above it means a nested launch -----------
# A harness that the agent launches (`claude -p ...`, `codex exec ...`) would mint a
# token bound to itself, so any harness higher in the chain mints nothing.
clear_orders
payload 'push it' "${REPO}" | FAKE_PS_TABLE="7001|7002|/usr/local/bin/muse|Mon Jan  5 01:02:03 2026
7002|7003|${CLAUDE_COMM}|Mon Jan  5 01:00:00 2026
7003|1|/sbin/launchd|Mon Jan  5 00:00:00 2026" FAKE_PS_HEAD=7001 PATH="${STUB}:${PATH}" "${HOOK}" >/dev/null 2>"${WORK}/err"
rc=$?
[ "${rc}" -eq 0 ] && [ "$(token_count)" = "0" ] && ok "RED nested harness (muse under claude): no token, exit 0" || no "RED nested harness (muse under claude): no token (rc=${rc}, tokens=$(token_count))"
rg -q 'nested harness' "${WORK}/err" && ok "RED nested harness logs the reason on stderr" || no "RED nested harness logs the reason on stderr ($(cat "${WORK}/err"))"
clear_orders
payload 'push it' "${REPO}" | FAKE_PS_TABLE="7001|7002|/bin/zsh|Mon Jan  5 01:02:03 2026
7002|7003|/opt/bin/codex|Mon Jan  5 01:01:00 2026
7003|7004|/bin/bash|Mon Jan  5 01:00:30 2026
7004|7005|${CLAUDE_COMM}|Mon Jan  5 01:00:00 2026
7005|1|/sbin/launchd|Mon Jan  5 00:00:00 2026" FAKE_PS_HEAD=7001 PATH="${STUB}:${PATH}" "${HOOK}" >/dev/null 2>&1
[ "$(token_count)" = "0" ] && ok "RED nested harness with shells between the two: no token" || no "RED nested harness with shells between the two: no token"
clear_orders
payload 'push it' "${REPO}" | FAKE_PS_TABLE="7001|7002|/bin/zsh|Mon Jan  5 01:02:03 2026
7002|7003|${CLAUDE_COMM}|Mon Jan  5 01:00:00 2026
7003|7004|/Applications/Claude.app/Contents/MacOS/Claude|Mon Jan  5 00:30:00 2026
7004|1|/sbin/launchd|Mon Jan  5 00:00:00 2026" FAKE_PS_HEAD=7001 PATH="${STUB}:${PATH}" "${HOOK}" >/dev/null 2>&1
[ "$(token_count)" = "1" ] && ok "GREEN one harness under the desktop app and a shell still mints" || no "GREEN one harness under the desktop app and a shell still mints"

clear_orders
payload 'push it' "${REPO}" | FAKE_PS_TABLE="${CHAIN_CLAUDE}" FAKE_PS_HEAD=5002 PATH="${STUB}:${PATH}" "${HOOK}" >/dev/null 2>&1
rc=$?
[ "${rc}" -eq 0 ] && [ "$(token_count)" = "0" ] && ok "RED no harness in the chain (Claude desktop app only): no token" || no "RED no harness in the chain: no token (rc=${rc})"

for name in codex opencode gemini agy cursor-agent; do
	clear_orders
	payload 'push it' "${REPO}" | FAKE_PS_TABLE="8001|1|/opt/bin/${name}|Mon Jan  5 01:02:03 2026" FAKE_PS_HEAD=8001 PATH="${STUB}:${PATH}" "${HOOK}" >/dev/null 2>&1
	got="$(python3 -c 'import glob,json,sys; d=json.load(open(glob.glob(sys.argv[1]+"/*.json")[0])); print(d["harness_comm"])' "${ORDERS}" 2>/dev/null)"
	[ "${got}" = "${name}" ] && ok "GREEN harness basename ${name} is recognized" || no "GREEN harness basename ${name} is recognized (got ${got})"
done
# Real Muse launcher execs `muse-bin-<version>` (truncated to 15 chars on Linux).
for name in muse-bin-1.4.25-R9361.1 muse-bin-1.4.25; do
	clear_orders
	payload 'push it' "${REPO}" | FAKE_PS_TABLE="8011|1|/Users/x/.local/bin/${name}|Mon Jan  5 01:02:03 2026" FAKE_PS_HEAD=8011 PATH="${STUB}:${PATH}" "${MUSE_HOOK}" >/dev/null 2>&1
	got="$(python3 -c 'import glob,json,sys; d=json.load(open(glob.glob(sys.argv[1]+"/*.json")[0])); print(d["harness_comm"])' "${ORDERS}" 2>/dev/null)"
	[ "${got}" = "${name}" ] && ok "GREEN real Muse binary ${name} is recognized" || no "GREEN real Muse binary ${name} is recognized (got ${got})"
done
# Nested claude under real Muse binary must not mint.
clear_orders
payload 'push it' "${REPO}" | FAKE_PS_TABLE="8021|8022|${CLAUDE_COMM}|Mon Jan  5 01:02:03 2026
8022|1|/Users/x/.local/bin/muse-bin-1.4.25-R9361.1|Mon Jan  5 01:00:00 2026" FAKE_PS_HEAD=8021 PATH="${STUB}:${PATH}" "${HOOK}" >/dev/null 2>&1
[ "$(token_count)" = "0" ] && ok "RED nested claude under muse-bin-* mints nothing" || no "RED nested claude under muse-bin-* mints nothing"
# Antigravity Desktop GUI runs language_server under Antigravity.app (or Antigravity parent on Linux).
clear_orders
AGY_GUI="8031|8032|/Applications/Antigravity.app/Contents/Resources/bin/language_server|Mon Jan  5 01:02:03 2026
8032|1|/Applications/Antigravity.app/Contents/MacOS/Antigravity|Mon Jan  5 01:00:00 2026"
payload 'push it' "${REPO}" | FAKE_PS_TABLE="${AGY_GUI}" FAKE_PS_HEAD=8031 PATH="${STUB}:${PATH}" "${HOOK}" >/dev/null 2>&1
[ "$(token_count)" = "1" ] && ok "GREEN Antigravity Desktop language_server mints once (Antigravity parent not nested)" || no "GREEN Antigravity Desktop language_server mints once"
clear_orders
AGY_LINUX="8033|8034|language_server|Mon Jan  5 01:02:03 2026
8034|1|Antigravity|Mon Jan  5 01:00:00 2026"
payload 'push it' "${REPO}" | FAKE_PS_TABLE="${AGY_LINUX}" FAKE_PS_HEAD=8033 PATH="${STUB}:${PATH}" "${HOOK}" >/dev/null 2>&1
[ "$(token_count)" = "1" ] && ok "GREEN Antigravity Linux language_server under Antigravity parent mints" || no "GREEN Antigravity Linux language_server under Antigravity parent mints"
clear_orders
payload 'push it' "${REPO}" | FAKE_PS_TABLE="8035|1|/usr/local/bin/language_server|Mon Jan  5 01:02:03 2026" FAKE_PS_HEAD=8035 PATH="${STUB}:${PATH}" "${HOOK}" >/dev/null 2>&1
[ "$(token_count)" = "0" ] && ok "RED non-Antigravity language_server is not a harness" || no "RED non-Antigravity language_server is not a harness"
clear_orders
payload 'push it' "${REPO}" | FAKE_PS_TABLE="8036|8031|${CLAUDE_COMM}|Mon Jan  5 01:03:00 2026
${AGY_GUI}" FAKE_PS_HEAD=8036 PATH="${STUB}:${PATH}" "${HOOK}" >/dev/null 2>&1
[ "$(token_count)" = "0" ] && ok "RED nested claude under Antigravity Desktop mints nothing" || no "RED nested claude under Antigravity Desktop mints nothing"
for name in Claude claude-helper Codex node Antigravity; do
	clear_orders
	payload 'push it' "${REPO}" | FAKE_PS_TABLE="8001|1|/opt/bin/${name}|Mon Jan  5 01:02:03 2026" FAKE_PS_HEAD=8001 PATH="${STUB}:${PATH}" "${HOOK}" >/dev/null 2>&1
	[ "$(token_count)" = "0" ] && ok "RED basename ${name} is not a harness" || no "RED basename ${name} is not a harness"
done

# --- ps failure, bad scope, bad input, opt-out: exit 0, no token --------------
clear_orders
payload 'push it' "${REPO}" | FAKE_PS_FAIL=1 PATH="${STUB}:${PATH}" "${HOOK}" >/dev/null 2>&1
rc=$?
[ "${rc}" -eq 0 ] && [ "$(token_count)" = "0" ] && ok "RED ps failure: no token, exit 0" || no "RED ps failure: no token, exit 0 (rc=${rc})"

NOGIT="${WORK}/not-a-repo"
mkdir -p "${NOGIT}"
payload 'push it' "${NOGIT}" | FAKE_PS_TABLE="${CHAIN_CLAUDE}" FAKE_PS_HEAD=5001 PATH="${STUB}:${PATH}" "${HOOK}" >/dev/null 2>&1
rc=$?
[ "${rc}" -eq 0 ] && [ -z "$(ls -A "${NOGIT}")" ] && ok "RED non-git cwd: no token, exit 0" || no "RED non-git cwd: no token, exit 0 (rc=${rc})"

OTHER="${WORK}/unrelated-repo"
mkdir -p "${OTHER}"
git -C "${OTHER}" init -q
payload 'push it' "${OTHER}" | FAKE_PS_TABLE="${CHAIN_CLAUDE}" FAKE_PS_HEAD=5001 PATH="${STUB}:${PATH}" "${HOOK}" >/dev/null 2>&1
rc=$?
[ "${rc}" -eq 0 ] && [ ! -e "${OTHER}/.git/eshu-review" ] && ok "RED repo outside the Eshu family: no token, exit 0" || no "RED repo outside the Eshu family: no token (rc=${rc})"

clear_orders
# The hook exits before reading stdin on this path: feed it a here-string, since a
# pipe writer would die of SIGPIPE.
KIT_OWNER_ORDER_MINT_OFF=1 FAKE_PS_TABLE="${CHAIN_CLAUDE}" FAKE_PS_HEAD=5001 PATH="${STUB}:${PATH}" "${HOOK}" >/dev/null 2>&1 <<<"$(payload 'push it' "${REPO}")"
rc=$?
[ "${rc}" -eq 0 ] && [ "$(token_count)" = "0" ] && ok "RED KIT_OWNER_ORDER_MINT_OFF=1: no token" || no "RED KIT_OWNER_ORDER_MINT_OFF=1: no token (rc=${rc})"

for junk in '' 'not json' '[]' '{"prompt":"push it"}' '{"prompt":42,"cwd":"/"}' '{"cwd":"/x"}'; do
	out="$(printf '%s' "${junk}" | FAKE_PS_TABLE="${CHAIN_CLAUDE}" FAKE_PS_HEAD=5001 PATH="${STUB}:${PATH}" "${HOOK}" 2>&1)"
	[ $? -eq 0 ] && [ -z "${out}" ] && ok "GREEN unparseable stdin '${junk}'" || no "GREEN unparseable stdin '${junk}' (out=${out})"
done
out="$(PATH="/nonexistent" /bin/bash "${HOOK}" 2>&1 <<<"$(payload 'push it' "${REPO}")")"
[ $? -eq 0 ] && ok "GREEN missing python3 fails open" || no "GREEN missing python3 fails open"

# A mint under env -i looks ps up on the PATH it is given (there is no absolute-path
# fallback); with that PATH set the hook must still mint.
clear_orders
payload 'push it' "${REPO}" | env -i HOME="${HOME}" PATH="${STUB}:/usr/bin:/bin" FAKE_PS_TABLE="${CHAIN_CLAUDE}" FAKE_PS_HEAD=5001 "${HOOK}" >/dev/null 2>&1
[ "$(token_count)" = "1" ] && ok "GREEN env -i run still mints" || no "GREEN env -i run still mints"

# --- cwd forms: subdirectory and linked worktree resolve to the common dir -----
clear_orders
git -C "${REPO}" add .agent-kit-version
git -C "${REPO}" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q -m "pin the kit"
git -C "${REPO}" worktree add -q "${WORK}/wt" -b feat/x
mkdir -p "${WORK}/wt/deep"
payload 'push it' "${WORK}/wt/deep" | FAKE_PS_TABLE="${CHAIN_CLAUDE}" FAKE_PS_HEAD=5001 PATH="${STUB}:${PATH}" "${HOOK}" >/dev/null 2>&1
[ "$(token_count)" = "1" ] && ok "GREEN linked-worktree subdirectory writes under the shared git common dir" || no "GREEN linked-worktree cwd writes under the common dir"
[ ! -e "${REPO}/.git/worktrees/wt/eshu-review" ] && ok "GREEN no token under the per-worktree git dir" || no "GREEN no token under the per-worktree git dir"
clear_orders
run 'push it' "${REPO}/sub"
[ "$(token_count)" = "1" ] && ok "GREEN repo subdirectory cwd" || no "GREEN repo subdirectory cwd"

# --- Muse wrapper ----------------------------------------------------------------
clear_orders
payload 'push it' "${REPO}" | FAKE_PS_TABLE="${CHAIN_CLAUDE}" FAKE_PS_HEAD=5001 PATH="${STUB}:${PATH}" "${MUSE_HOOK}" >/dev/null 2>&1
[ "$(token_count)" = "1" ] && ok "GREEN muse wrapper mints" || no "GREEN muse wrapper mints"
printf 'garbage' | "${MUSE_HOOK}" >/dev/null 2>&1
[ $? -eq 0 ] && ok "GREEN muse wrapper fails open on garbage" || no "GREEN muse wrapper fails open on garbage"

# --- the mint never overwrites an existing token ---------------------------------------
# Force the first random id to collide with a token that already exists and check the
# sentinel survives and the new token lands under a different id.
CLASH="${WORK}/clash"
mkdir -p "${CLASH}"
python3 -I - "${KIT}/hooks/lib/owner-order-mint.py" "${CLASH}" <<'PYEOF' && ok "GREEN a colliding id is never overwritten (link, not rename)" || no "GREEN a colliding id is never overwritten (link, not rename)"
import importlib.util, os, sys
sys.dont_write_bytecode = True  # keep __pycache__ out of the checkout
spec = importlib.util.spec_from_file_location("mint", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
common = sys.argv[2]
orders = os.path.join(common, "eshu-review", "owner-orders")
os.makedirs(orders, mode=0o700)
first = bytes(range(16))
sentinel = os.path.join(orders, first.hex() + ".json")
open(sentinel, "w").write("SENTINEL")
real = os.urandom
queue = [first]
mod.os.urandom = lambda n: queue.pop(0) if queue else real(n)
tid = mod.write_token(common, {"id": ""})
assert tid and tid != first.hex(), tid
assert open(sentinel).read() == "SENTINEL", "existing token was overwritten"
assert os.path.exists(os.path.join(orders, tid + ".json"))
assert not [n for n in os.listdir(orders) if n.endswith(".tmp")], os.listdir(orders)
PYEOF

# --- registration ----------------------------------------------------------------
python3 - "${KIT}/hooks/hooks.json" "${KIT}/hooks/muse/hooks.json" <<'PYEOF' && ok "GREEN hooks.json and muse/hooks.json register owner-order-mint on UserPromptSubmit" || no "GREEN hooks.json and muse/hooks.json register owner-order-mint on UserPromptSubmit"
import json, sys
for path in sys.argv[1:]:
    entries = json.load(open(path))["hooks"]["UserPromptSubmit"]
    cmds = [h["command"] for e in entries for h in e["hooks"]]
    assert any("owner-order-mint.sh" in c for c in cmds), path
    assert any("goal-refresh.sh" in c for c in cmds), path
PYEOF
python3 - "${KIT}/hooks/muse/hooks.json" <<'PYEOF' && ok "GREEN muse registration uses the git-toplevel wrapper pattern" || no "GREEN muse registration uses the git-toplevel wrapper pattern"
import json, sys
cmds = [h["command"] for e in json.load(open(sys.argv[1]))["hooks"]["UserPromptSubmit"] for h in e["hooks"]]
want = 'r=$(git rev-parse --show-toplevel 2>/dev/null) || exit 0; exec "$r/.muse/hooks/owner-order-mint.sh"'
assert want in cmds, cmds
PYEOF

printf '\n%d passed, %d failed\n' "${PASS}" "${FAIL}"
[ "${FAIL}" -eq 0 ]
