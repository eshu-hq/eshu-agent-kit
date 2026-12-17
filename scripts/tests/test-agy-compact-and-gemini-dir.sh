#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# Regression suite for:
#   1. agy_global_peer() under custom `--gemini-dir` (e.g. T3 Code's isolated
#      Antigravity userdata dir) so repo hooks do NOT silently stand down when
#      the active `--gemini-dir/config/hooks.json` is absent or untrusted.
#   2. hooks/agy/on-compact.sh PreInvocation compaction detector watching
#      transcriptPath for new CHECKPOINT records.
set -uo pipefail

kit="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
work="$(mktemp -d)"
sid="agyc0001-0000-0000-0000-000000000001"
sid12="${sid:0:12}"
trap 'rm -rf "${work}"; rm -f /tmp/claude-skill-loaded-agyc0001-000-*' EXIT
unset KIT_GLOBAL_HOOK KIT_HARNESS ESHU_SKILLS_TELEMETRY_OFF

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
check() {
	local d="$1"
	shift
	if "$@"; then ok "$d"; else no "$d"; fi
}

cases=0
fresh() {
	cases=$((cases + 1))
	B="${work}/c${cases}"
	export HOME="${B}/home" XDG_DATA_HOME="${B}/xdg" XDG_CONFIG_HOME="${B}/cfg" TMPDIR="${B}/tmp"
	R="${B}/repo"
	mkdir -p "${HOME}" "${XDG_DATA_HOME}" "${XDG_CONFIG_HOME}" "${TMPDIR}" "${R}"
	git -C "${R}" init -q
	printf 'v0.0.0-test\n' >"${R}/.agent-kit-version"
	LOG="${XDG_DATA_HOME}/eshu-agent-kit/skills-usage.jsonl"
	rm -f /tmp/claude-skill-loaded-agyc0001-000-*
}

inst() { "${kit}/install.sh" "$@" </dev/null >/dev/null 2>&1; }

hook_cmd() { # <repo> <wrapper-base>
	python3 -c '
import json, sys
doc = json.load(open(sys.argv[1] + "/.agents/hooks.json"))["eshu-agent-kit"]
for groups in doc.values():
    for g in groups:
        for h in g.get("hooks", [g]):
            if "/" + sys.argv[2] + ".sh" in h["command"]:
                print(h["command"]); raise SystemExit(0)
raise SystemExit(1)
' "$1" "$2"
}

events() {
	[ -f "${LOG}" ] && wc -l <"${LOG}" | tr -d ' ' || echo 0
}

# Run a hook command directly under an ancestor whose argv carries `--gemini-dir <dir>`.
run_with_gemini_dir() { # <gemini-dir> <wrapper-base> <payload>
	local gdir="$1" name="$2" payload="$3" cmd
	cmd="$(hook_cmd "${R}" "${name}")"
	out="$(python3 -c '
import subprocess, sys
# argv: [script, "--gemini-dir", gdir, cmd, cwd, payload]
p = subprocess.run(["sh", "-c", sys.argv[3]], cwd=sys.argv[4], input=sys.argv[5],
                   stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
sys.stdout.write(p.stdout)
sys.exit(p.returncode)
' --gemini-dir "${gdir}" "${cmd}" "${R}/.agents" "${payload}")"
	rc=$?
}

run_on_compact() { # <repo> <payload>
	local repo_dir="$1" payload="$2" cmd
	cmd="$(hook_cmd "${repo_dir}" on-compact)"
	out="$(cd "${repo_dir}/.agents" && printf '%s' "${payload}" | sh -c "${cmd}" 2>/dev/null)"
	rc=$?
}

# --- Part 1: agy_global_peer with custom --gemini-dir ---
fresh
inst --hooks --repo "${R}"
inst --hooks --global agy
read_pl="$(printf '{"conversationId":"%s","cwd":"%s","hookEventName":"PostToolUse","toolCall":{"name":"read_file","args":{"Path":"/w/skills/publish/SKILL.md"}}}' "${sid}" "${R}")"

# 1a. Custom --gemini-dir WITHOUT config/hooks.json (T3 Code default): repo copy MUST fire.
t3_dir="${B}/t3-gemini"
mkdir -p "${t3_dir}/config"
run_with_gemini_dir "${t3_dir}" skill-loaded "${read_pl}"
check "custom --gemini-dir missing hooks.json: repo copy fires (no blackout)" test "${rc}" -eq 0 -a "$(events)" = 1 -a -f "/tmp/claude-skill-loaded-${sid12}-publish"

# 1b. Custom --gemini-dir with config/hooks.json symlinked to an untrusted file: repo copy MUST still fire.
evil="${B}/evil-hooks.json"
cp "${HOME}/.gemini/config/hooks.json" "${evil}"
ln -s "${evil}" "${t3_dir}/config/hooks.json"
run_with_gemini_dir "${t3_dir}" skill-loaded "${read_pl}"
check "custom --gemini-dir symlinked to untrusted file: repo copy still fires" test "${rc}" -eq 0 -a "$(events)" = 2

# 1c. Custom --gemini-dir with config/hooks.json symlinked to ~/.gemini/config/hooks.json: repo copy stands down.
rm -f "${t3_dir}/config/hooks.json"
ln -s "${HOME}/.gemini/config/hooks.json" "${t3_dir}/config/hooks.json"
run_with_gemini_dir "${t3_dir}" skill-loaded "${read_pl}"
check "custom --gemini-dir symlinked to ~/.gemini/config/hooks.json: repo copy stands down" test "${rc}" -eq 0 -a "$(events)" = 2

# 1d. Custom --gemini-dir with regular matching config/hooks.json: repo copy stands down.
rm -f "${t3_dir}/config/hooks.json"
cp "${HOME}/.gemini/config/hooks.json" "${t3_dir}/config/hooks.json"
run_with_gemini_dir "${t3_dir}" skill-loaded "${read_pl}"
check "custom --gemini-dir with matching regular hooks.json: repo copy stands down" test "${rc}" -eq 0 -a "$(events)" = 2

# 1e. Custom --gemini-dir passed as --gemini-dir=<path> (equals form) missing hooks.json: repo copy fires.
t3_eq="${B}/t3-eq"
mkdir -p "${t3_eq}/config"
cmd_sl="$(hook_cmd "${R}" skill-loaded)"
out="$(python3 -c '
import subprocess, sys
p = subprocess.run(["sh", "-c", sys.argv[2]], cwd=sys.argv[3], input=sys.argv[4],
                   stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
sys.stdout.write(p.stdout)
sys.exit(p.returncode)
' "--gemini-dir=${t3_eq}" "${cmd_sl}" "${R}/.agents" "${read_pl}")"
check "custom --gemini-dir=<path> missing hooks.json: repo copy fires" test "$(events)" = 3

# --- Part 2: agy PreInvocation on-compact.sh ---
fresh
inst --hooks --repo "${R}"
tr_file="${B}/transcript.jsonl"
cp_pl() {
	printf '{"conversationId":"%s","cwd":"%s","workspacePaths":["%s"],"transcriptPath":"%s","hookEventName":"PreInvocation","invocationNum":%s,"initialNumSteps":10,"lastUserInput":"continue"}' \
		"${sid}" "${R}" "${R}" "${tr_file}" "$1"
}

# 2a. Missing transcriptPath file -> neutral, markers untouched.
touch "/tmp/claude-skill-loaded-${sid12}-golang-engineering"
run_on_compact "${R}" "$(cp_pl 0)"
check "missing transcript file is neutral" test "${rc}" -eq 0 -a -z "${out}"
check "missing transcript leaves loaded skill marker intact" test -f "/tmp/claude-skill-loaded-${sid12}-golang-engineering"

# 2b. Transcript with normal steps and a GENERIC step mentioning CHECKPOINT in text -> neutral.
cat >"${tr_file}" <<'JSONL'
{"step_index":0,"type":"USER_INPUT","content":"hello"}
{"step_index":1,"type":"GENERIC","content":"output mentioned \"CHECKPOINT\" in prose"}
JSONL
run_on_compact "${R}" "$(cp_pl 0)"
check "transcript without type=CHECKPOINT is neutral" test "${rc}" -eq 0 -a -z "${out}"
check "non-CHECKPOINT mention does not clear skill marker" test -f "/tmp/claude-skill-loaded-${sid12}-golang-engineering"

# 2c. First real CHECKPOINT arrives -> clears stale markers and injects systemMessage.
printf '{"step_index":2,"type":"CHECKPOINT","content":"summary 1"}\n' >>"${tr_file}"
run_on_compact "${R}" "$(cp_pl 1)"
check "first CHECKPOINT exits 0 and emits injectSteps systemMessage" python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
msg = d["injectSteps"][0]["systemMessage"]["systemMessage"]
assert "CONTEXT WAS COMPACTED" in msg and "read_file" in msg, msg
' <<<"${out}"
check "first CHECKPOINT clears stale /tmp/claude-skill-loaded marker" test ! -e "/tmp/claude-skill-loaded-${sid12}-golang-engineering"

# 2d. Subsequent PreInvocation at same CHECKPOINT count -> neutral (deduped).
touch "/tmp/claude-skill-loaded-${sid12}-postgres-rigor"
run_on_compact "${R}" "$(cp_pl 2)"
check "repeated PreInvocation at same checkpoint count is neutral" test "${rc}" -eq 0 -a -z "${out}"
check "repeated PreInvocation keeps newly reloaded skill marker" test -f "/tmp/claude-skill-loaded-${sid12}-postgres-rigor"

# 2e. Second CHECKPOINT arrives -> fires again and clears newly loaded marker.
printf '{"step_index":9,"type":"CHECKPOINT","content":"summary 2"}\n' >>"${tr_file}"
run_on_compact "${R}" "$(cp_pl 0)"
check "second CHECKPOINT injects compaction reminder again" python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
assert "CONTEXT WAS COMPACTED" in d["injectSteps"][0]["systemMessage"]["systemMessage"]
' <<<"${out}"
check "second CHECKPOINT clears newly loaded skill marker" test ! -e "/tmp/claude-skill-loaded-${sid12}-postgres-rigor"

# 2f. Non-kit repo (no .agent-kit-version): still clears stale markers, emits neutral empty output.
rm -f "${R}/.agent-kit-version"
touch "/tmp/claude-skill-loaded-${sid12}-architect"
printf '{"step_index":15,"type":"CHECKPOINT","content":"summary 3"}\n' >>"${tr_file}"
run_on_compact "${R}" "$(cp_pl 0)"
check "non-kit checkout emits neutral output on CHECKPOINT" test "${rc}" -eq 0 -a -z "${out}"
check "non-kit checkout still clears stale skill marker" test ! -e "/tmp/claude-skill-loaded-${sid12}-architect"

printf '\n%s passed, %s failed\n' "${passed}" "${failed}"
[ "${failed}" -eq 0 ]
