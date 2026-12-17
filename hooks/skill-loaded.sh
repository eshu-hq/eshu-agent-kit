#!/bin/bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# skill-loaded.sh — PostToolUse hook for the Skill / read_skill / read_file
# SKILL.md load event. Records loaded skills inside the active harness's own
# state directory (and updates session-state.json for compaction snapshots and
# step/age TTL checks). Never blocks.
set -u

HOOK_DIR="$(dirname "${BASH_SOURCE[0]}")"
# shellcheck source=hooks/lib/skills-insights-events.sh
# shellcheck disable=SC1091
. "${HOOK_DIR}/lib/skills-insights-events.sh" 2>/dev/null || true
# shellcheck source=hooks/lib/harness-paths.sh
# shellcheck disable=SC1091
. "${HOOK_DIR}/lib/harness-paths.sh" 2>/dev/null || true

INPUT=$(cat)
command -v python3 >/dev/null 2>&1 || exit 0

PARSED=$(printf '%s' "$INPUT" | python3 -I -B -c '
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    raise SystemExit(0)
if not isinstance(d, dict):
    raise SystemExit(0)
sid = str(d.get("session_id") or "na")
step = d.get("step_idx")
ti = d.get("tool_input") or {}
name = ""
if isinstance(ti, dict):
    for key in ("skill", "skill_name", "name"):
        v = ti.get(key)
        if isinstance(v, str) and v.strip():
            name = v.strip().split(":")[-1]
            break
print(sid)
print(name)
print("" if step is None else str(step))
' 2>/dev/null)

SID_FULL="${PARSED%%$'\n'*}"
REST="${PARSED#*$'\n'}"
NAME="${REST%%$'\n'*}"
STEP="${REST#*$'\n'}"
[ "$REST" = "$NAME" ] && STEP=""

[ -n "${SID_FULL:-}" ] && [ -n "${NAME:-}" ] || exit 0
SAFE=$(printf '%s' "$NAME" | tr -cd 'a-zA-Z0-9-' | cut -c1-40)
[ -n "$SAFE" ] || exit 0

SID12="$(kit_sid12 "${SID_FULL}")"
STATE_DIR="$(kit_state_dir "${SID_FULL}")"
STEP_ARGS=()
case "${STEP:-}" in
'' | *[!0-9]*) ;;
*) STEP_ARGS=(--step "${STEP}") ;;
esac

if [ -f "${HOOK_DIR}/lib/session-state.py" ]; then
	python3 -I -B "${HOOK_DIR}/lib/session-state.py" record-skill "${STATE_DIR}" "${SAFE}" ${STEP_ARGS[@]+"${STEP_ARGS[@]}"} 2>/dev/null || true
else
	mkdir -p "${STATE_DIR}/skills" 2>/dev/null || true
	touch "${STATE_DIR}/skills/${SAFE}" 2>/dev/null || true
fi

# Backward compat for Claude-native callers/tests that inspect /tmp/claude-skill-loaded-*.
if [ "$(kit_harness)" = "claude" ] && [ -z "${KIT_STATE_DIR:-}" ] && [ -n "${SID12:-}" ]; then
	touch "/tmp/claude-skill-loaded-${SID12}-${SAFE}" 2>/dev/null || true
fi

command -v si_event >/dev/null 2>&1 && si_event "skill-load" "${SID12:-na}" "skill=${SAFE}"
exit 0
