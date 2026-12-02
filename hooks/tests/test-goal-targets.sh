#!/usr/bin/env bash
# Hermetic tests for mechanical DONE targets (hooks/lib/goal-targets.{sh,py},
# goal-continue.sh, goal-refresh.sh, goal-issues.sh, codex/goal-continue.sh).
set -uo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CONTINUE_HOOK="${KIT_DIR}/hooks/goal-continue.sh"
REFRESH_HOOK="${KIT_DIR}/hooks/goal-refresh.sh"

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

export HOME="${work}/home"
export TMPDIR="${work}/tmp"
export XDG_CONFIG_HOME="${work}/xdg"
export XDG_DATA_HOME="${work}/xdg-data"
mkdir -p "${HOME}/.claude" "${TMPDIR}" "${XDG_CONFIG_HOME}" "${XDG_DATA_HOME}"
unset CLAUDE_GOAL_FILE CLAUDE_GOAL_OFF CLAUDE_GOAL_CONSENT CLAUDE_GOAL_MAX_NUDGES
unset CLAUDE_GOAL_CHECKS_FILE CLAUDE_GOAL_TARGET_CALL_TIMEOUT CLAUDE_GOAL_TARGET_TOTAL_TIMEOUT

passed=0
failed=0
ok() {
	printf 'ok - %s\n' "$1"
	passed=$((passed + 1))
}
no() {
	printf 'not ok - %s\n' "$1"
	failed=$((failed + 1))
}

assert_allow() { # label out
	if [ -z "$2" ]; then
		ok "$1"
	else
		no "$1 (expected allow, got: $2)"
	fi
}

assert_one_block() { # label out [substr]
	local label="$1" out="$2" sub="${3:-}"
	if OUT="${out}" SUB="${sub}" python3 -c '
import json, os
raw = os.environ["OUT"].strip()
lines = [l for l in raw.splitlines() if l.strip()]
assert len(lines) == 1, "expected 1 JSON line, got %d" % len(lines)
obj = json.loads(lines[0])
assert obj.get("decision") == "block", obj
sub = os.environ["SUB"]
reason = obj.get("reason", "")
if sub:
    assert sub in reason, "missing %r in %r" % (sub, reason)
' 2>/dev/null; then
		ok "${label}"
	else
		no "${label} (got: ${out})"
	fi
}

# Set up a hermetic git repo with a bare remote for branch/git:clean/git:pushed.
bare="${work}/remote.git"
repo="${work}/repo"
git init -q --bare "${bare}"
git init -q -b main "${repo}"
git -C "${repo}" config user.email "test@example.com"
git -C "${repo}" config user.name "Test User"
git -C "${repo}" remote add origin "${bare}"
printf 'init\n' >"${repo}/README.md"
git -C "${repo}" add README.md
git -C "${repo}" commit -q -m "initial"
git -C "${repo}" push -q -u origin main
mkdir -p "${repo}/.claude"
printf '.claude/\n' >>"${repo}/.git/info/exclude"

# Hermetic stub `gh` controlled by env vars.
stub_bin="${work}/bin"
mkdir -p "${stub_bin}"
gh_log="${work}/gh.calls"
cat <<'EOF' >"${stub_bin}/gh"
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${GH_LOG_FILE:-/dev/null}"
if [ -n "${GH_SLEEP:-}" ]; then
	sleep "${GH_SLEEP}"
fi
if [ "${GH_FAIL:-0}" = "1" ]; then
	printf 'gh stub error\n' >&2
	exit 1
fi
case "$1" in
pr) printf '{"state":"%s"}\n' "${GH_PR_STATE:-MERGED}" ;;
issue) printf '{"state":"%s"}\n' "${GH_ISSUE_STATE:-CLOSED}" ;;
*) exit 1 ;;
esac
EOF
chmod +x "${stub_bin}/gh"

sid="gt-$$"
stop_payload() { # sid pid cwd
	printf '{"session_id":"%s","prompt_id":"%s","stop_hook_active":false,"cwd":"%s","hook_event_name":"Stop"}' \
		"$1" "$2" "$3"
}
prompt_payload() { # sid cwd prompt
	printf '{"session_id":"%s","prompt_id":"p1","cwd":"%s","prompt":"%s","hook_event_name":"UserPromptSubmit"}' \
		"$1" "$2" "$3"
}
run_stop() { # sid pid cwd [goal_file_override]
	local p
	p="$(stop_payload "$1" "$2" "$3")"
	if [ -n "${4:-}" ]; then
		printf '%s' "${p}" | PATH="${stub_bin}:${PATH}" GH_LOG_FILE="${gh_log}" \
			CLAUDE_GOAL_FILE="$4" bash "${CONTINUE_HOOK}" 2>"${work}/last.err"
	else
		printf '%s' "${p}" | PATH="${stub_bin}:${PATH}" GH_LOG_FILE="${gh_log}" \
			bash "${CONTINUE_HOOK}" 2>"${work}/last.err"
	fi
}

# ── 1. Backward compatibility (no TARGETS:) ─────────────────────────────────
g_plain="${repo}/.claude/active-goal.${sid}"
printf 'DONE\nSESSION: %s\nPlain finished goal.\n' "${sid}" >"${g_plain}"
assert_allow "DONE with no TARGETS: allows stop" "$(run_stop "${sid}" p1 "${repo}")"

# ── 2. All 4 DONE layouts (including normal retired-tombstone lookup) ───────
printf 'ok\n' >"${repo}/artifact.txt"
rm -f "${repo}/missing.txt"
g_override="${work}/override-goal"

# Layout A: DONE above SESSION + TARGETS (normal .claude/active-goal.<sid>)
printf 'DONE\nSESSION: %s\nTARGETS: file:missing.txt\nWork.\n' "${sid}" >"${g_plain}"
assert_one_block "layout A (DONE/SESSION/TARGETS) tombstone blocks on missing file" \
	"$(run_stop "${sid}" p2 "${repo}")" "file:missing.txt"
printf 'DONE\nSESSION: %s\nTARGETS: file:artifact.txt\nWork.\n' "${sid}" >"${g_plain}"
assert_allow "layout A (DONE/SESSION/TARGETS) tombstone allows on passing file" \
	"$(run_stop "${sid}" p3 "${repo}")"

# Layout B: SESSION + TARGETS above DONE (normal tombstone AND override)
printf 'SESSION: %s\nTARGETS: file:missing.txt\nDONE\nWork.\n' "${sid}" >"${g_plain}"
assert_one_block "layout B (SESSION/TARGETS/DONE) tombstone blocks" \
	"$(run_stop "${sid}" p4 "${repo}")" "file:missing.txt"
printf 'SESSION: %s\nTARGETS: file:artifact.txt\nDONE\nWork.\n' "${sid}" >"${g_plain}"
assert_allow "layout B (SESSION/TARGETS/DONE) tombstone allows" \
	"$(run_stop "${sid}" p5 "${repo}")"
printf 'SESSION: %s\nTARGETS: file:missing.txt\nDONE\nWork.\n' "${sid}" >"${g_override}"
assert_one_block "layout B via CLAUDE_GOAL_FILE blocks" \
	"$(run_stop "${sid}" p6 "${repo}" "${g_override}")" "file:missing.txt"

# Layout C: TARGETS above DONE
printf 'TARGETS: file:missing.txt\nDONE\nWork.\n' >"${g_plain}"
assert_one_block "layout C (TARGETS/DONE) tombstone blocks" \
	"$(run_stop "${sid}" p7 "${repo}")" "file:missing.txt"
printf 'TARGETS: file:artifact.txt\nDONE\nWork.\n' >"${g_override}"
assert_allow "layout C (TARGETS/DONE) override allows" \
	"$(run_stop "${sid}" p8 "${repo}" "${g_override}")"

# Layout D: DONE above TARGETS + multi-line case-insensitive union
printf 'DONE\ntargets: file:artifact.txt\nTARGETS: file:missing.txt\nWork.\n' >"${g_plain}"
assert_one_block "layout D (DONE/multi-line TARGETS) blocks on second target" \
	"$(run_stop "${sid}" p9 "${repo}")" "file:missing.txt"

# Blank lines inside the leading metadata block cannot bypass TARGETS:.
printf 'DONE\n\nSESSION: %s\nTARGETS: file:missing.txt\nWork.\n' "${sid}" >"${g_plain}"
assert_one_block "blank line between DONE and SESSION/TARGETS still blocks" \
	"$(run_stop "${sid}" p9b "${repo}")" "file:missing.txt"
printf '\nDONE\nTARGETS: file:missing.txt\nWork.\n' >"${g_plain}"
assert_one_block "leading blank line before DONE/TARGETS still blocks" \
	"$(run_stop "${sid}" p9c "${repo}")" "file:missing.txt"
printf 'SESSION: %s\n   \nTARGETS: file:missing.txt\nDONE\nWork.\n' "${sid}" >"${g_plain}"
assert_one_block "whitespace line between SESSION and TARGETS/DONE still blocks" \
	"$(run_stop "${sid}" p9d "${repo}")" "file:missing.txt"

# Active unfinished goal echoes targets cleanly and writes nothing to stderr.
printf 'SESSION: %s\nTARGETS: file:artifact.txt, git:clean\nFinish work.\n' "${sid}" >"${g_plain}"
out="$(run_stop "${sid}" p10 "${repo}")"
assert_one_block "unfinished goal echoes active targets" "${out}" "DONE TARGETS"
if printf '%s' "${out}" | grep -q 'TARGETS: file:artifact.txt'; then
	no "unfinished goal strips TARGETS: header line from body"
else
	ok "unfinished goal strips TARGETS: header line from body"
fi
if [ ! -s "${work}/last.err" ]; then
	ok "unfinished goal with TARGETS: writes nothing to stderr"
else
	no "unfinished goal with TARGETS: writes nothing to stderr (got: $(cat "${work}/last.err"))"
fi

# ── 3. Body-mention negatives ───────────────────────────────────────────────
sid_body="${sid}-body"
g_body="${repo}/.claude/active-goal.${sid_body}"
printf 'dirty\n' >"${repo}/dirty.tmp"
printf 'DONE\n\nOrdinary body line.\nTARGETS: git:clean\n' >"${g_body}"
assert_allow "body TARGETS: after blank + ordinary line is ignored on DONE" \
	"$(run_stop "${sid_body}" p11 "${repo}")"

printf 'DONE\nSESSION: %s\nSESSION: second-body\nTARGETS: git:clean\n' "${sid_body}" >"${g_body}"
assert_allow "body TARGETS: after 2nd SESSION: is ignored on DONE" \
	"$(run_stop "${sid_body}" p12 "${repo}")"

printf 'SESSION: %s\nOrdinary line.\nTARGETS: git:clean\n' "${sid_body}" >"${g_body}"
out="$(run_stop "${sid_body}" p13 "${repo}")"
assert_one_block "body TARGETS: survives verbatim in quoted goal" "${out}" "TARGETS: git:clean"
rm -f "${repo}/dirty.tmp" "${g_body}"

# ── 4. Target kind positive/negative pairs ──────────────────────────────────
# 4a. file:
: >"${repo}/empty.txt"
mkdir -p "${repo}/subdir"
printf 'secret\n' >"${work}/outside.txt"
ln -sf "${work}/outside.txt" "${repo}/escape-link"
printf 'DONE\nTARGETS: file:empty.txt\n' >"${g_override}"
assert_one_block "file: rejects empty file" "$(run_stop "${sid}" f1 "${repo}" "${g_override}")" "empty"
printf 'DONE\nTARGETS: file:subdir\n' >"${g_override}"
assert_one_block "file: rejects directory" "$(run_stop "${sid}" f2 "${repo}" "${g_override}")" "regular file"
printf 'DONE\nTARGETS: file:escape-link\n' >"${g_override}"
assert_one_block "file: rejects symlink escaping cwd" "$(run_stop "${sid}" f3 "${repo}" "${g_override}")" "escapes"
printf 'DONE\nTARGETS: file:../outside.txt\n' >"${g_override}"
assert_one_block "file: rejects .. traversal" "$(run_stop "${sid}" f4 "${repo}" "${g_override}")" "disallowed"
printf 'DONE\nTARGETS: file:/etc/passwd\n' >"${g_override}"
assert_one_block "file: rejects absolute path" "$(run_stop "${sid}" f5 "${repo}" "${g_override}")" "disallowed"
printf 'DONE\nTARGETS: file:.claude/active-goal.%s\n' "${sid}" >"${g_override}"
assert_one_block "file: rejects .claude/active-goal* control file" "$(run_stop "${sid}" f6 "${repo}" "${g_override}")" "control file"
rm -rf "${repo}/empty.txt" "${repo}/subdir" "${repo}/escape-link" "${repo}/artifact.txt"

# 4b. branch:
git -C "${repo}" checkout -q -b feat/demo
printf 'DONE\nTARGETS: branch:feat/demo\n' >"${g_override}"
assert_allow "branch: passes on matching branch" "$(run_stop "${sid}" b1 "${repo}" "${g_override}")"
printf 'DONE\nTARGETS: branch:main\n' >"${g_override}"
assert_one_block "branch: fails on mismatched branch" "$(run_stop "${sid}" b2 "${repo}" "${g_override}")" "expected 'main'"
printf 'DONE\nTARGETS: branch:-bad\n' >"${g_override}"
assert_one_block "branch: rejects leading dash" "$(run_stop "${sid}" b3 "${repo}" "${g_override}")" "disallowed"
printf 'DONE\nTARGETS: branch:a..b\n' >"${g_override}"
assert_one_block "branch: rejects double dot" "$(run_stop "${sid}" b4 "${repo}" "${g_override}")" "disallowed"

# 4c. git:clean and git:pushed
printf 'DONE\nTARGETS: git:clean\n' >"${g_override}"
assert_allow "git:clean passes on clean tree" "$(run_stop "${sid}" g1 "${repo}" "${g_override}")"
printf 'x\n' >"${repo}/untracked.txt"
assert_one_block "git:clean fails on untracked file" "$(run_stop "${sid}" g2 "${repo}" "${g_override}")" "uncommitted"
rm -f "${repo}/untracked.txt"

printf 'DONE\nTARGETS: git:pushed\n' >"${g_override}"
assert_one_block "git:pushed fails with no upstream" "$(run_stop "${sid}" g3 "${repo}" "${g_override}")" "upstream"
git -C "${repo}" push -q -u origin feat/demo
assert_allow "git:pushed passes when HEAD matches upstream" "$(run_stop "${sid}" g4 "${repo}" "${g_override}")"
printf 'next\n' >>"${repo}/README.md"
git -C "${repo}" commit -q -am "ahead"
assert_one_block "git:pushed fails when ahead of upstream" "$(run_stop "${sid}" g5 "${repo}" "${g_override}")" "does not match upstream"
git -C "${repo}" push -q

# 4d. pr: and issue:
: >"${gh_log}"
printf 'DONE\nTARGETS: pr:42=merged, pr:org/app#9=open, issue:org/app#7=closed\n' >"${g_override}"
out="$(GH_PR_STATE=MERGED GH_ISSUE_STATE=CLOSED run_stop "${sid}" gh1 "${repo}" "${g_override}")"
assert_one_block "pr: fails when state mismatches expected" "${out}" "expected 'open'"
printf 'DONE\nTARGETS: pr:org/app#42=merged, issue:org/app#7=closed\n' >"${g_override}"
assert_allow "pr: and issue: pass when stub gh matches" \
	"$(GH_PR_STATE=MERGED GH_ISSUE_STATE=CLOSED run_stop "${sid}" gh2 "${repo}" "${g_override}")"
if grep -q -- '-R org/app' "${gh_log}"; then
	ok "pr:/issue: passes -R owner/repo to gh"
else
	no "pr:/issue: passes -R owner/repo to gh"
fi
assert_one_block "pr: fails closed on gh error" \
	"$(GH_FAIL=1 run_stop "${sid}" gh3 "${repo}" "${g_override}")" "gh pr view failed"

# 4e. check: (allowlist trust boundary)
checks_file="${XDG_CONFIG_HOME}/agent-kit/goal-checks.json"
mkdir -p "$(dirname "${checks_file}")"
cat <<'EOF' >"${checks_file}"
{
  "ok-check": ["python3", "-c", "raise SystemExit(0)"],
  "fail-check": ["python3", "-c", "import sys; sys.stderr.write('boom'); raise SystemExit(2)"],
  "slow-check": ["python3", "-c", "import time; time.sleep(5)"],
  "bad-entry": "not-a-list"
}
EOF
chmod 600 "${checks_file}"
printf 'DONE\nTARGETS: check:ok-check\n' >"${g_override}"
assert_allow "check: passes with owner-only XDG allowlist" "$(run_stop "${sid}" c1 "${repo}" "${g_override}")"
printf 'DONE\nTARGETS: check:fail-check\n' >"${g_override}"
assert_one_block "check: blocks on non-zero exit" "$(run_stop "${sid}" c2 "${repo}" "${g_override}")" "exited 2"
printf 'DONE\nTARGETS: check:missing-name\n' >"${g_override}"
assert_one_block "check: blocks on unlisted name" "$(run_stop "${sid}" c3 "${repo}" "${g_override}")" "not found in allowlist"
printf 'DONE\nTARGETS: check:bad-entry\n' >"${g_override}"
assert_one_block "check: blocks on non-list allowlist entry" "$(run_stop "${sid}" c4 "${repo}" "${g_override}")" "non-empty list"

chmod 664 "${checks_file}"
printf 'DONE\nTARGETS: check:ok-check\n' >"${g_override}"
assert_one_block "check: rejects group-writable allowlist" "$(run_stop "${sid}" c5 "${repo}" "${g_override}")" "group/world-writable"
chmod 600 "${checks_file}"

assert_one_block "check: rejects missing CLAUDE_GOAL_CHECKS_FILE" \
	"$(CLAUDE_GOAL_CHECKS_FILE="${work}/nope.json" run_stop "${sid}" c6 "${repo}" "${g_override}")" "missing"
assert_one_block "check: rejects relative CLAUDE_GOAL_CHECKS_FILE" \
	"$(CLAUDE_GOAL_CHECKS_FILE="relative-checks.json" run_stop "${sid}" c6b "${repo}" "${g_override}")" "absolute"

cp "${checks_file}" "${repo}/in-repo-checks.json"
chmod 600 "${repo}/in-repo-checks.json"
assert_one_block "check: rejects allowlist inside repo cwd" \
	"$(CLAUDE_GOAL_CHECKS_FILE="${repo}/in-repo-checks.json" run_stop "${sid}" c7 "${repo}" "${g_override}")" "working directory"
ln -sf "${checks_file}" "${repo}/in-repo-link.json"
assert_one_block "check: rejects symlink allowlist inside repo cwd" \
	"$(CLAUDE_GOAL_CHECKS_FILE="${repo}/in-repo-link.json" run_stop "${sid}" c8 "${repo}" "${g_override}")" "working directory"
rm -f "${repo}/in-repo-checks.json" "${repo}/in-repo-link.json"

# ── 5. Security / injection negatives + zero execution + no counter touch ───
pwn="${work}/pwned"
rm -f "${pwn}"
: >"${gh_log}"
for bad in \
	"pr:1=merged; touch ${pwn}" \
	"\$(touch ${pwn})" \
	"cmd:true" \
	"" \
	"pr:1=merged, "; do
	printf 'DONE\nTARGETS: %s\n' "${bad}" >"${g_override}"
	out="$(run_stop "${sid}" sec1 "${repo}" "${g_override}")"
	rc=$?
	[ "${rc}" -eq 0 ] || no "hook exits 0 on malformed TARGETS (${bad})"
	assert_one_block "rejects malformed/injection TARGETS (${bad:-<empty>})" "${out}"
done
if [ ! -e "${pwn}" ] && [ ! -s "${gh_log}" ]; then
	ok "zero command or gh execution on malformed/injection TARGETS"
else
	no "zero command or gh execution on malformed/injection TARGETS"
fi
if [ ! -e "${TMPDIR}/claude-goal-nudge-${sid}-sec1" ]; then
	ok "TARGETS refusal never creates or touches no-progress nudge counter"
else
	no "TARGETS refusal never creates or touches no-progress nudge counter"
fi
if grep -q '^goal-continue: DONE refused; failed TARGETS:' "${work}/last.err"; then
	ok "TARGETS refusal writes one-line audit summary to stderr"
else
	no "TARGETS refusal writes one-line audit summary to stderr"
fi

# ── 6. Timeout & Codex <= 2.0s budget ───────────────────────────────────────
printf 'DONE\nTARGETS: pr:1=merged\n' >"${g_override}"
t0="$(python3 -c 'import time; print(time.monotonic())')"
out="$(GH_SLEEP=5 CLAUDE_GOAL_TARGET_TOTAL_TIMEOUT=0.3 run_stop "${sid}" to1 "${repo}" "${g_override}")"
dt="$(T0="${t0}" python3 -c 'import os, time; print("%.2f" % (time.monotonic() - float(os.environ["T0"])))')"
assert_one_block "slow gh times out fail-closed (${dt}s)" "${out}" "timed out"

printf 'DONE\nTARGETS: check:slow-check\n' >"${g_override}"
out="$(CLAUDE_GOAL_TARGET_TOTAL_TIMEOUT=0.3 run_stop "${sid}" to2 "${repo}" "${g_override}")"
assert_one_block "slow check times out fail-closed" "${out}" "timed out"

printf 'DONE\nTARGETS: pr:1=merged\n' >"${g_override}"
for bad_to in nan inf 0 -5; do
	out="$(GH_SLEEP=5 CLAUDE_GOAL_TARGET_CALL_TIMEOUT="${bad_to}" CLAUDE_GOAL_TARGET_TOTAL_TIMEOUT=0.25 \
		run_stop "${sid}" "to-${bad_to}" "${repo}" "${g_override}")"
	assert_one_block "non-finite/non-positive CALL_TIMEOUT=${bad_to} falls back and times out fail-closed" "${out}" "timed out"
done

# Codex wrapper installed into a fresh repo must complete well under 2.0s.
codex_repo="${work}/codex-repo"
mkdir -p "${codex_repo}"
git -C "${codex_repo}" init -q -b main
bash "${KIT_DIR}/install.sh" --hooks --repo "${codex_repo}" </dev/null >/dev/null 2>&1
printf 'DONE\nSESSION: %s\nTARGETS: pr:1=merged\n' "${sid}" >"${codex_repo}/.claude/active-goal.${sid}"
t0="$(python3 -c 'import time; print(time.monotonic())')"
codex_out="$(
	cd "${codex_repo}" &&
		printf '{"session_id":"%s","turn_id":"t1","stop_hook_active":false,"cwd":"%s","last_assistant_message":"done"}' \
			"${sid}" "${codex_repo}" |
		PATH="${stub_bin}:${PATH}" GH_SLEEP=5 bash "${codex_repo}/.codex/hooks/goal-continue.sh" 2>/dev/null
)"
dt_ok="$(T0="${t0}" python3 -c 'import os, time; dt = time.monotonic() - float(os.environ["T0"]); print("ok" if dt < 2.0 else f"slow:{dt:.2f}")')"
assert_one_block "Codex wrapper fails closed on slow TARGETS" "${codex_out}"
if [ "${dt_ok}" = "ok" ]; then
	ok "Codex wrapper finishes under 2.0s budget"
else
	no "Codex wrapper finishes under 2.0s budget (${dt_ok})"
fi

# ── 7. Interaction with gi_done_gate ────────────────────────────────────────
sid_gi="${sid}-gi"
g_inter="${repo}/.claude/active-goal.${sid_gi}"
ledger="${g_inter}.issues"
printf 'org/app#99 2026-12-01T00:00:00Z open\n' >"${ledger}"
printf 'DONE\nSESSION: %s\nTARGETS: file:does-not-exist\n' "${sid_gi}" >"${g_inter}"
out="$(GH_ISSUE_STATE=OPEN run_stop "${sid_gi}" gi1 "${repo}")"
assert_one_block "failing TARGETS + open issue emits ONE JSON (targets only)" "${out}" "file:does-not-exist"
if printf '%s' "${out}" | grep -q 'org/app#99'; then
	no "failing TARGETS short-circuits gi_done_gate"
else
	ok "failing TARGETS short-circuits gi_done_gate"
fi

printf 'DONE\nSESSION: %s\nTARGETS: git:clean\n' "${sid_gi}" >"${g_inter}"
out="$(GH_ISSUE_STATE=OPEN run_stop "${sid_gi}" gi2 "${repo}")"
assert_one_block "passing TARGETS + open issue still blocks via gi_done_gate" "${out}" "org/app#99"

out="$(GH_ISSUE_STATE=CLOSED run_stop "${sid_gi}" gi3 "${repo}")"
assert_allow "passing TARGETS + closed issue allows DONE" "${out}"
rm -f "${g_inter}" "${ledger}" "${ledger}.lock"

# ── 8. Refresh parity (goal-refresh.sh + goal-refresh-note.py) ──────────────
: >"${gh_log}"
g_ref="${repo}/.claude/active-goal.${sid}"
g_shared="${repo}/.claude/active-goal"
rm -f "${g_ref}" "${g_shared}"

# Exercise owns_goal_file's while loop on the SHARED file (not goal_write):
# owned when SESSION matches beneath TARGETS:, refused when SESSION is another.
printf 'TARGETS: pr:1=merged, git:clean\nSESSION: %s\nShip the change.\n' "${sid}" >"${g_shared}"
printf '%s' "$(prompt_payload "${sid}" "${repo}" "/goal consent push")" |
	PATH="${stub_bin}:${PATH}" GH_LOG_FILE="${gh_log}" bash "${REFRESH_HOOK}" >/dev/null 2>&1
if grep -q '^TARGETS: pr:1=merged, git:clean$' "${g_shared}" && grep -q '^CONSENT: push$' "${g_shared}"; then
	ok "goal-refresh owns_goal_file allows /goal consent on shared goal with TARGETS: above SESSION:"
else
	no "goal-refresh owns_goal_file allows /goal consent on shared goal (got: $(cat "${g_shared}"))"
fi

printf 'TARGETS: pr:1=merged\nSESSION: other-session\nOther work.\n' >"${g_shared}"
printf '%s' "$(prompt_payload "${sid}" "${repo}" "/goal consent push")" |
	PATH="${stub_bin}:${PATH}" GH_LOG_FILE="${gh_log}" bash "${REFRESH_HOOK}" >/dev/null 2>&1
if ! grep -q '^CONSENT:' "${g_shared}" && grep -q '^SESSION: other-session$' "${g_shared}"; then
	ok "goal-refresh owns_goal_file refuses /goal consent when SESSION: beneath TARGETS: is another session"
else
	no "goal-refresh owns_goal_file refuses foreign shared goal (got: $(cat "${g_shared}"))"
fi
rm -f "${g_shared}"

printf 'TARGETS: pr:1=merged, git:clean\nSESSION: %s\nShip the change.\n' "${sid}" >"${g_ref}"
printf '%s' "$(prompt_payload "${sid}" "${repo}" "/goal consent push")" |
	PATH="${stub_bin}:${PATH}" GH_LOG_FILE="${gh_log}" bash "${REFRESH_HOOK}" >/dev/null 2>&1
if grep -q '^TARGETS: pr:1=merged, git:clean$' "${g_ref}" && grep -q '^CONSENT: push$' "${g_ref}"; then
	ok "goal-refresh preserves TARGETS: on /goal consent for per-session goal"
else
	no "goal-refresh preserves TARGETS: on /goal consent (got: $(cat "${g_ref}"))"
fi

ref_out="$(printf '%s' "$(prompt_payload "${sid}" "${repo}" "keep going")" |
	PATH="${stub_bin}:${PATH}" GH_LOG_FILE="${gh_log}" bash "${REFRESH_HOOK}" 2>/dev/null)"
if OUT="${ref_out}" python3 -c '
import json, os
ctx = json.loads(os.environ["OUT"])["hookSpecificOutput"]["additionalContext"]
assert "MECHANICAL DONE TARGETS (verified by Stop hook before DONE is accepted): pr:1=merged, git:clean" in ctx, ctx
assert "TARGETS: pr:1=merged" not in ctx, ctx
assert "Ship the change." in ctx, ctx
' 2>/dev/null; then
	ok "goal-refresh strips TARGETS: from body and appends MECHANICAL DONE TARGETS:"
else
	no "goal-refresh strips TARGETS: and appends MECHANICAL DONE TARGETS: (got: ${ref_out})"
fi
if [ ! -s "${gh_log}" ]; then
	ok "goal-refresh makes zero network/gh calls"
else
	no "goal-refresh makes zero network/gh calls"
fi

printf 'SESSION: %s\nTARGETS: git:clean\nDONE\nShipped.\n' "${sid}" >"${g_ref}"
ref_done="$(printf '%s' "$(prompt_payload "${sid}" "${repo}" "next")" | bash "${REFRESH_HOOK}" 2>/dev/null)"
assert_allow "goal-refresh treats SESSION/TARGETS/DONE as retired" "${ref_done}"

# ── 9. Tamper-evident sidecar protection ────────────────────────────────────
sid_t="${sid}-tamper"
g_t="${repo}/.claude/active-goal.${sid_t}"
printf 'SESSION: %s\nTARGETS: file:ta.txt, file:tb.txt\nFinish both.\n' "${sid_t}" >"${g_t}"
run_stop "${sid_t}" t1 "${repo}" >/dev/null
printf 'DONE\nSESSION: %s\nFinish both.\n' "${sid_t}" >"${g_t}"
assert_one_block "tamper: stripping TARGETS: before DONE still blocks" \
	"$(run_stop "${sid_t}" t2 "${repo}")" "removed or weakened"
printf 'ok\n' >"${repo}/ta.txt"
printf 'DONE\nSESSION: %s\nTARGETS: file:ta.txt\nFinish both.\n' "${sid_t}" >"${g_t}"
assert_one_block "tamper: weakening TARGETS: (dropping tb.txt) still blocks" \
	"$(run_stop "${sid_t}" t3 "${repo}")" "file:tb.txt"
printf 'ok\n' >"${repo}/tb.txt"
printf 'DONE\nSESSION: %s\nTARGETS: file:ta.txt, file:tb.txt\nFinish both.\n' "${sid_t}" >"${g_t}"
assert_allow "tamper: restoring satisfied TARGETS: allows DONE and clears sidecar" \
	"$(run_stop "${sid_t}" t4 "${repo}")"
printf '%s' "$(prompt_payload "${sid_t}" "${repo}" "/goal Plain next goal")" | bash "${REFRESH_HOOK}" >/dev/null 2>&1
printf 'DONE\nSESSION: %s\nPlain next goal\n' "${sid_t}" >"${g_t}"
assert_allow "tamper: subsequent /goal without TARGETS: is not falsely blocked" \
	"$(run_stop "${sid_t}" t5 "${repo}")"
rm -f "${repo}/ta.txt" "${repo}/tb.txt" "${g_t}"

# /goal clear removes sidecar so human abort is never stuck.
sid_clr="${sid}-clr"
g_clr="${repo}/.claude/active-goal.${sid_clr}"
printf 'SESSION: %s\nTARGETS: file:missing.txt\nAbortable.\n' "${sid_clr}" >"${g_clr}"
printf '%s' "$(prompt_payload "${sid_clr}" "${repo}" "keep going")" | bash "${REFRESH_HOOK}" >/dev/null 2>&1
printf '%s' "$(prompt_payload "${sid_clr}" "${repo}" "/goal clear")" | bash "${REFRESH_HOOK}" >/dev/null 2>&1
assert_allow "tamper: /goal clear removes recorded sidecar" "$(run_stop "${sid_clr}" t6 "${repo}")"
rm -f "${g_clr}"

# shellcheck source=hooks/tests/test-goal-targets-sidecar-cases.sh
. "${KIT_DIR}/hooks/tests/test-goal-targets-sidecar-cases.sh"
[ "${goal_targets_sidecar_cases_loaded:-0}" -eq 1 ] &&
	ok "the sourced sidecar-cases file loaded" || no "the sourced sidecar-cases file loaded"

printf '\ngoal-targets: %d passed, %d failed\n' "${passed}" "${failed}"
[ "${failed}" -eq 0 ]
