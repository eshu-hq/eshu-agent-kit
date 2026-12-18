#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# End-to-end behavioural suite for harness-scoped paths and Waves 1-3:
#   - Harness directory boundaries (agy artifactDirectoryPath/scratch, muse XDG_STATE_HOME)
#   - Wave 1: agy SessionStart, PreInvocation goal-refresh, PostToolUse outbox drain,
#             agy PLANNER_RESPONSE progress counting, agy/muse shell skill-nudge,
#             Muse PreCompact silent snapshot -> post-compaction delivery
#   - Wave 2: sidecar session-state.json, Re-Anchor Card (goal + workspace +
#             DERIVED constraints + pre-compact skills), mid-turn compaction note,
#             debounced drift Compass Pulse, and step-TTL skill expiration
#   - Wave 3: command-intent skill gating (gh pr create, resolveReviewThread, git tag v*)
set -uo pipefail

kit="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
unset CLAUDE_GOAL_FILE KIT_GOAL_FILE CLAUDE_GOAL_OFF CLAUDE_GOAL_CONSENT CLAUDE_GOAL_MAX_NUDGES \
	KIT_GLOBAL_HOOK KIT_HARNESS KIT_STATE_DIR KIT_SKILL_TTL_STEPS KIT_SKILL_TTL_SECS \
	KIT_DRIFT_STEPS KIT_DRIFT_GAP_SECS KIT_INTENT_NUDGE_OFF CLAUDE_HOOK_ALLOW ESHU_SKILLS_TELEMETRY_OFF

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

export HOME="${work}/home"
export XDG_DATA_HOME="${work}/xdg-data"
export XDG_CONFIG_HOME="${work}/xdg-cfg"
export XDG_STATE_HOME="${work}/xdg-state"
export TMPDIR="${work}/tmp"
mkdir -p "${HOME}" "${XDG_DATA_HOME}" "${XDG_CONFIG_HOME}" "${XDG_STATE_HOME}" "${TMPDIR}"

repo="${work}/repo"
mkdir -p "${repo}/.agents/skills/eshu-code-review" \
	"${repo}/.agents/skills/eshu-executor-preflight" \
	"${repo}/.agents/skills/resolve-review-threads" \
	"${repo}/.agents/skills/eshu-release" \
	"${repo}/.agents/skills/golang-engineering" \
	"${repo}/.agents/skills/issue-driver"
for sk in eshu-code-review eshu-executor-preflight resolve-review-threads eshu-release golang-engineering issue-driver; do
	printf '# %s\n' "${sk}" >"${repo}/.agents/skills/${sk}/SKILL.md"
done
printf 'v0.0.0-test\n' >"${repo}/.agent-kit-version"
git -C "${repo}" init -q -b feat/continuity
git -C "${repo}" config user.name "Dev Tester"
git -C "${repo}" config user.email "dev@example.com"
printf 'package main\n' >"${repo}/main.go"
git -C "${repo}" add main.go
git -C "${repo}" commit -q -m "init"
"${kit}/install.sh" --hooks --repo "${repo}" </dev/null >/dev/null 2>&1

# Seed a show-me-your-work decisions.tsv with one active and one superseded DERIVED constraint.
art_dir="${work}/agy-artifacts"
agy_sdir="${art_dir}/scratch/agent-kit"
mkdir -p "${agy_sdir}"
cat >"${repo}/decisions.tsv" <<'TSV'
ts	phase	decision	why	evidence	result
2026-12-17T00:00:00Z	constraint	DERIVED: never push to main directly	branch protection	AGENTS.md:8	active
2026-12-17T00:01:00Z	constraint	DERIVED: old retired rule	obsolete	commit abc	active
2026-12-17T00:02:00Z	constraint	DERIVED: old retired rule	replaced	commit def	superseded
TSV

agy_sid="agywave1-0000-0000-0000-000000000001"
agy_tr="${work}/agy-transcript.jsonl"
: >"${agy_tr}"

agy_run_hook() { # <wrapper-base> <json-payload>
	out="$(cd "${repo}/.agents" && printf '%s' "$2" | bash "${repo}/.agy/hooks/$1.sh" 2>/dev/null)"
	rc=$?
}

# --- 1. agy harness-scoped paths + PreInvocation goal-refresh + SessionStart ---
agy_run_hook session-start "$(printf '{"conversationId":"%s","cwd":"%s","artifactDirectoryPath":"%s","hookEventName":"SessionStart"}' "${agy_sid}" "${repo}" "${art_dir}")"
check "agy SessionStart injects bootstrap anchor when DERIVED constraints exist" python3 -c '
import json, sys
msg = json.loads(sys.stdin.read())["injectSteps"][0]["systemMessage"]["systemMessage"]
assert "SESSION BOOTSTRAP" in msg and "DERIVED: never push to main directly" in msg and "old retired rule" not in msg, msg
' <<<"${out}"

agy_run_hook goal-refresh "$(printf '{"conversationId":"%s","cwd":"%s","artifactDirectoryPath":"%s","hookEventName":"PreInvocation","invocationNum":0,"initialNumSteps":1,"lastUserInput":"/goal Ship Waves 1-3 cleanly"}' "${agy_sid}" "${repo}" "${art_dir}")"
check "agy goal-refresh writes active-goal inside artifactDirectoryPath/scratch (not .claude/)" test -f "${agy_sdir}/active-goal" -a ! -e "${repo}/.claude/active-goal.${agy_sid}"
check "agy goal-refresh injects ACTIVE GOAL via injectSteps on invocationNum=0" python3 -c '
import json, sys
msg = json.loads(sys.stdin.read())["injectSteps"][0]["systemMessage"]["systemMessage"]
assert "ACTIVE GOAL" in msg and "Ship Waves 1-3 cleanly" in msg, msg
' <<<"${out}"

# Repeat PreInvocation with same prompt & invocationNum=1 -> deduped (neutral).
agy_run_hook goal-refresh "$(printf '{"conversationId":"%s","cwd":"%s","artifactDirectoryPath":"%s","hookEventName":"PreInvocation","invocationNum":1,"initialNumSteps":1,"lastUserInput":"/goal Ship Waves 1-3 cleanly"}' "${agy_sid}" "${repo}" "${art_dir}")"
check "agy goal-refresh dedupes intra-turn invocationNum=1" test "${rc}" -eq 0 -a -z "${out}"

# --- 2. agy PostToolUse outbox -> PreInvocation drain ---
agy_run_hook pr-watch-nudge "$(printf '{"conversationId":"%s","cwd":"%s","artifactDirectoryPath":"%s","hookEventName":"PostToolUse","toolCall":{"name":"run_command","args":{"CommandLine":"gh pr create"}},"toolResult":"https://github.com/eshu-hq/eshu/pull/901\\n"}' "${agy_sid}" "${repo}" "${art_dir}")"
check "agy PostToolUse pr-watch-nudge returns empty neutral output" test "${rc}" -eq 0 -a -z "${out}"
agy_run_hook goal-refresh "$(printf '{"conversationId":"%s","cwd":"%s","artifactDirectoryPath":"%s","hookEventName":"PreInvocation","invocationNum":2,"initialNumSteps":5,"lastUserInput":"/goal Ship Waves 1-3 cleanly"}' "${agy_sid}" "${repo}" "${art_dir}")"
check "agy PreInvocation drains queued pr-watch-nudge via injectSteps" python3 -c '
import json, sys
msg = json.loads(sys.stdin.read())["injectSteps"][0]["systemMessage"]["systemMessage"]
assert "eshu-hq/eshu#901" in msg and "--exit-on-event 901" in msg, msg
' <<<"${out}"

# --- 3. agy skill-loaded -> CHECKPOINT Re-Anchor Card -> marker cleared + paths resolved ---
agy_run_hook skill-loaded "$(printf '{"conversationId":"%s","cwd":"%s","artifactDirectoryPath":"%s","stepIdx":10,"hookEventName":"PostToolUse","toolCall":{"name":"read_file","args":{"Path":"%s/.agents/skills/issue-driver/SKILL.md"}}}' "${agy_sid}" "${repo}" "${art_dir}" "${repo}")"
agy_run_hook skill-loaded "$(printf '{"conversationId":"%s","cwd":"%s","artifactDirectoryPath":"%s","stepIdx":11,"hookEventName":"PostToolUse","toolCall":{"name":"read_file","args":{"Path":"%s/.agents/skills/golang-engineering/SKILL.md"}}}' "${agy_sid}" "${repo}" "${art_dir}" "${repo}")"
check "agy skill-loaded writes inside artifactDirectoryPath/scratch/agent-kit/skills" test -f "${agy_sdir}/skills/issue-driver" -a -f "${agy_sdir}/skills/golang-engineering" -a ! -e "/tmp/claude-skill-loaded-${agy_sid:0:12}-issue-driver"

# Step TTL check: loaded at step 11; passes at step 40, expires at step 70 with KIT_SKILL_TTL_STEPS=50.
KIT_SKILL_TTL_STEPS=50 agy_run_hook skill-nudge "$(printf '{"conversationId":"%s","cwd":"%s","artifactDirectoryPath":"%s","stepIdx":40,"hookEventName":"PreToolUse","toolCall":{"name":"edit_file","args":{"Path":"%s/main.go"}}}' "${agy_sid}" "${repo}" "${art_dir}" "${repo}")"
check "agy skill marker within KIT_SKILL_TTL_STEPS passes" test "${rc}" -eq 0 -a -z "${out}"
KIT_SKILL_TTL_STEPS=50 agy_run_hook skill-nudge "$(printf '{"conversationId":"%s","cwd":"%s","artifactDirectoryPath":"%s","stepIdx":70,"hookEventName":"PreToolUse","toolCall":{"name":"edit_file","args":{"Path":"%s/main.go"}}}' "${agy_sid}" "${repo}" "${art_dir}" "${repo}")"
check "agy skill marker past KIT_SKILL_TTL_STEPS forces reload" python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
assert d["decision"] == "deny" and "golang-engineering" in d["reason"], d
' <<<"${out}"

# Trigger real CHECKPOINT in transcript -> rich Re-Anchor Card!
printf '{"step_index":25,"type":"CHECKPOINT","status":"DONE","content":"summary"}\n' >>"${agy_tr}"
agy_run_hook on-compact "$(printf '{"conversationId":"%s","cwd":"%s","artifactDirectoryPath":"%s","transcriptPath":"%s","hookEventName":"PreInvocation","invocationNum":3,"initialNumSteps":26,"lastUserInput":"keep going"}' "${agy_sid}" "${repo}" "${art_dir}" "${agy_tr}")"
check "agy CHECKPOINT emits Re-Anchor Card with goal, branch, DERIVED constraints, and pre-compact skills" python3 -c '
import json, sys
msg = json.loads(sys.stdin.read())["injectSteps"][0]["systemMessage"]["systemMessage"]
assert "CONTEXT WAS COMPACTED" in msg, msg
assert "Tool discipline:" in msg, msg
assert "branch=feat/continuity" in msg, msg
assert "Ship Waves 1-3 cleanly" in msg, msg
assert "DERIVED: never push to main directly" in msg, msg
assert "issue-driver" in msg and "golang-engineering" in msg and "read_file" in msg, msg
' <<<"${out}"
check "agy CHECKPOINT clears markers in harness state dir" test ! -e "${agy_sdir}/skills/golang-engineering" -a ! -e "${agy_sdir}/skills/issue-driver"

# --- 4. agy drift Compass Pulse after >= KIT_DRIFT_STEPS ---
KIT_DRIFT_STEPS=20 agy_run_hook goal-refresh "$(printf '{"conversationId":"%s","cwd":"%s","artifactDirectoryPath":"%s","hookEventName":"PreInvocation","invocationNum":4,"initialNumSteps":60,"lastUserInput":"keep going"}' "${agy_sid}" "${repo}" "${art_dir}")"
check "agy PreInvocation emits debounced SESSION COMPASS on step drift" python3 -c '
import json, sys
msg = json.loads(sys.stdin.read())["injectSteps"][0]["systemMessage"]["systemMessage"]
assert "SESSION COMPASS" in msg and "Ship Waves 1-3 cleanly" in msg, msg
' <<<"${out}"
KIT_DRIFT_STEPS=20 agy_run_hook goal-refresh "$(printf '{"conversationId":"%s","cwd":"%s","artifactDirectoryPath":"%s","hookEventName":"PreInvocation","invocationNum":5,"initialNumSteps":65,"lastUserInput":"keep going"}' "${agy_sid}" "${repo}" "${art_dir}")"
check "agy SESSION COMPASS debounces immediately after firing" test "${rc}" -eq 0 -a -z "${out}"

# --- 5. agy goal-progress counts PLANNER_RESPONSE tool_calls across >3 stops ---
blocked_stops=0
for i in 1 2 3 4 5; do
	printf '{"step_index":%d,"type":"PLANNER_RESPONSE","tool_calls":[{"name":"run_command","args":{"CommandLine":"echo %d"}}]}\n' "$((100 + i))" "${i}" >>"${agy_tr}"
	agy_run_hook goal-continue "$(printf '{"conversationId":"%s","cwd":"%s","artifactDirectoryPath":"%s","transcriptPath":"%s","hookEventName":"Stop","terminationReason":"NO_TOOL_CALL","continuationActive":true}' "${agy_sid}" "${repo}" "${art_dir}" "${agy_tr}")"
	grep -q '"decision": "continue"' <<<"${out}" && blocked_stops=$((blocked_stops + 1))
done
check "agy goal-continue counts PLANNER_RESPONSE tool_calls as progress (5/5 stops continued)" test "${blocked_stops}" -eq 5

# --- 6. Wave 1 + Wave 3: agy run_command skill-nudge (Bash file writes + command-intent gating) ---
agy_run_hook skill-nudge "$(printf '{"conversationId":"%s","cwd":"%s","artifactDirectoryPath":"%s","hookEventName":"PreToolUse","toolCall":{"name":"run_command","args":{"CommandLine":"sed -i.bak s/a/b/ %s/main.go"}}}' "${agy_sid}" "${repo}" "${art_dir}" "${repo}")"
check "agy run_command skill-nudge blocks sed -i edit to main.go without golang-engineering" python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
assert d["decision"] == "deny" and "golang-engineering" in d["reason"], d
' <<<"${out}"

agy_run_hook skill-nudge "$(printf '{"conversationId":"%s","cwd":"%s","artifactDirectoryPath":"%s","hookEventName":"PreToolUse","toolCall":{"name":"run_command","args":{"CommandLine":"gh pr create --fill"}}}' "${agy_sid}" "${repo}" "${art_dir}")"
check "Wave 3 agy run_command blocks gh pr create until code-review + executor-preflight load" python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
assert d["decision"] == "deny" and "eshu-code-review" in d["reason"] and "eshu-executor-preflight" in d["reason"], d
' <<<"${out}"

agy_run_hook skill-nudge "$(printf '{"conversationId":"%s","cwd":"%s","artifactDirectoryPath":"%s","hookEventName":"PreToolUse","toolCall":{"name":"run_command","args":{"CommandLine":"gh --repo o/r pr create --title x"}}}' "${agy_sid}" "${repo}" "${art_dir}")"
check "Wave 3 blocks gh --repo o/r pr create despite leading global flag" python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
assert d["decision"] == "deny" and "eshu-code-review" in d["reason"] and "eshu-executor-preflight" in d["reason"], d
' <<<"${out}"

agy_run_hook skill-nudge "$(printf '{"conversationId":"%s","cwd":"%s","artifactDirectoryPath":"%s","hookEventName":"PreToolUse","toolCall":{"name":"run_command","args":{"CommandLine":"gh pr create --help"}}}' "${agy_sid}" "${repo}" "${art_dir}")"
check "Wave 3 allows gh pr create --help" test "${rc}" -eq 0 -a -z "${out}"

agy_run_hook skill-loaded "$(printf '{"conversationId":"%s","cwd":"%s","artifactDirectoryPath":"%s","hookEventName":"PostToolUse","toolCall":{"name":"read_file","args":{"Path":"%s/.agents/skills/eshu-code-review/SKILL.md"}}}' "${agy_sid}" "${repo}" "${art_dir}" "${repo}")"
agy_run_hook skill-loaded "$(printf '{"conversationId":"%s","cwd":"%s","artifactDirectoryPath":"%s","hookEventName":"PostToolUse","toolCall":{"name":"read_file","args":{"Path":"%s/.agents/skills/eshu-executor-preflight/SKILL.md"}}}' "${agy_sid}" "${repo}" "${art_dir}" "${repo}")"
agy_run_hook skill-nudge "$(printf '{"conversationId":"%s","cwd":"%s","artifactDirectoryPath":"%s","hookEventName":"PreToolUse","toolCall":{"name":"run_command","args":{"CommandLine":"gh pr create --fill"}}}' "${agy_sid}" "${repo}" "${art_dir}")"
check "Wave 3 allows gh pr create after loading required skills" test "${rc}" -eq 0 -a -z "${out}"

agy_run_hook skill-nudge "$(printf '{"conversationId":"%s","cwd":"%s","artifactDirectoryPath":"%s","hookEventName":"PreToolUse","toolCall":{"name":"run_command","args":{"CommandLine":"gh -R o/r api graphql -f query=\\"mutation { resolveReviewThread(input:{threadId:\\\\\\"T1\\\\\\"}) { thread { isResolved } } }\\""}}}' "${agy_sid}" "${repo}" "${art_dir}")"
check "Wave 3 blocks resolveReviewThread (including with -R global flag) until resolve-review-threads loads" python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
assert d["decision"] == "deny" and "resolve-review-threads" in d["reason"], d
' <<<"${out}"

agy_run_hook skill-nudge "$(printf '{"conversationId":"%s","cwd":"%s","artifactDirectoryPath":"%s","hookEventName":"PreToolUse","toolCall":{"name":"run_command","args":{"CommandLine":"git tag v1.2.3"}}}' "${agy_sid}" "${repo}" "${art_dir}")"
check "Wave 3 blocks git tag v1.2.3 until eshu-release loads" python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
assert d["decision"] == "deny" and "eshu-release" in d["reason"], d
' <<<"${out}"

agy_run_hook skill-nudge "$(printf '{"conversationId":"%s","cwd":"%s","artifactDirectoryPath":"%s","hookEventName":"PreToolUse","toolCall":{"name":"run_command","args":{"CommandLine":"git --no-pager tag v1.2.3"}}}' "${agy_sid}" "${repo}" "${art_dir}")"
check "Wave 3 blocks git --no-pager tag v1.2.3 despite leading global flag" python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
assert d["decision"] == "deny" and "eshu-release" in d["reason"], d
' <<<"${out}"

agy_run_hook skill-nudge "$(printf '{"conversationId":"%s","cwd":"%s","artifactDirectoryPath":"%s","hookEventName":"PreToolUse","toolCall":{"name":"run_command","args":{"CommandLine":"git tag -l"}}}' "${agy_sid}" "${repo}" "${art_dir}")"
check "Wave 3 allows git tag -l" test "${rc}" -eq 0 -a -z "${out}"

# --- 7. Muse harness-scoped paths + PreCompact silent snapshot -> post-compact Re-Anchor ---
muse_sid="musewave-0000-0000-0000-000000000001"
muse_sdir="${XDG_STATE_HOME}/muse/agent-kit/${muse_sid}"

printf '{"hook_event_name":"UserPromptSubmit","prompt":"/goal Finish Muse continuity","session_id":"%s","cwd":"%s"}' "${muse_sid}" "${repo}" |
	bash "${repo}/.muse/hooks/goal-refresh.sh" >/dev/null 2>&1
check "Muse goal-refresh writes active-goal inside XDG_STATE_HOME/muse (not .claude/)" test -f "${muse_sdir}/active-goal" -a ! -e "${repo}/.claude/active-goal.${muse_sid}"

printf '{"hook_event_name":"PostToolUse","tool_name":"read_skill","tool_input":{"name":"golang-engineering"},"session_id":"%s","cwd":"%s"}' "${muse_sid}" "${repo}" |
	bash "${repo}/.muse/hooks/skill-loaded.sh" >/dev/null 2>&1
check "Muse skill-loaded writes inside XDG_STATE_HOME/muse/agent-kit/<sid>/skills" test -f "${muse_sdir}/skills/golang-engineering" -a ! -e "/tmp/claude-skill-loaded-${muse_sid:0:12}-golang-engineering"

pre_out="$(printf '{"hook_event_name":"PreCompact","session_id":"%s","cwd":"%s"}' "${muse_sid}" "${repo}" | bash "${repo}/.muse/hooks/on-compact.sh" 2>/dev/null)"
check "Muse PreCompact snapshots silently (no bogus pre-compaction SessionStart JSON)" test -z "${pre_out}"
check "Muse PreCompact clears loaded skill markers" test ! -e "${muse_sdir}/skills/golang-engineering"

# Next UserPromptSubmit after PreCompact delivers Re-Anchor Card with read_skill + active goal + DERIVED constraints.
post_out="$(printf '{"hook_event_name":"UserPromptSubmit","prompt":"continue","session_id":"%s","cwd":"%s"}' "${muse_sid}" "${repo}" | bash "${repo}/.muse/hooks/goal-refresh.sh" 2>/dev/null)"
check "Muse post-PreCompact UserPromptSubmit delivers Re-Anchor Card with read_skill and DERIVED constraints" python3 -c '
import json, sys
ctx = json.loads(sys.stdin.read())["hookSpecificOutput"]["additionalContext"]
assert "CONTEXT WAS COMPACTED" in ctx, ctx
assert "read_skill" in ctx and "golang-engineering" in ctx, ctx
assert "Finish Muse continuity" in ctx, ctx
assert "DERIVED: never push to main directly" in ctx, ctx
' <<<"${post_out}"

# Mid-turn compaction in Muse: PreCompact followed immediately by PreToolUse edit surfaces Re-Anchor note on block!
printf '{"hook_event_name":"PreCompact","session_id":"%s","cwd":"%s"}' "${muse_sid}" "${repo}" | bash "${repo}/.muse/hooks/on-compact.sh" >/dev/null 2>&1
mid_err="$(printf '{"hook_event_name":"PreToolUse","tool_name":"edit_file","tool_input":{"path":"main.go"},"session_id":"%s","cwd":"%s"}' "${muse_sid}" "${repo}" | bash "${repo}/.muse/hooks/skill-nudge.sh" 2>&1 >/dev/null)"
mid_rc=$?
check "Muse mid-turn PreCompact + PreToolUse blocks edit and surfaces Re-Anchor note" test "${mid_rc}" -eq 2 && grep -q "CONTEXT WAS COMPACTED" <<<"${mid_err}" && grep -q "read_skill" <<<"${mid_err}"

# Muse bash skill-nudge blocks Wave 3 `git tag v2.0.0` until eshu-release loads.
mtag_err="$(printf '{"hook_event_name":"PreToolUse","tool_name":"bash","tool_input":{"command":"git tag v2.0.0"},"session_id":"%s","cwd":"%s"}' "${muse_sid}" "${repo}" | bash "${repo}/.muse/hooks/skill-nudge.sh" 2>&1 >/dev/null)"
mtag_rc=$?
check "Muse bash skill-nudge enforces Wave 3 git tag v2.0.0 with read_skill hint" test "${mtag_rc}" -eq 2 && grep -q "eshu-release" <<<"${mtag_err}" && grep -q "call read_skill" <<<"${mtag_err}"

printf '\nharness-continuity-waves: %s passed, %s failed\n' "${passed}" "${failed}"
[ "${failed}" -eq 0 ]
