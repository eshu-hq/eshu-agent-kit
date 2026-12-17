#!/bin/bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# on-compact.sh — SessionStart (compact|resume) / PreCompact / agy CHECKPOINT
# hook. Invalidates loaded-skill markers inside the active harness's own state
# directory, snapshots pre-compaction skills into session-state.json, and emits
# a compact Re-Anchor Card (active goal, verified workspace anchor, DERIVED
# constraints, and harness-accurate reload commands).
#
# Set KIT_COMPACT_MODE=pre (used by Muse PreCompact) to snapshot + clear markers
# and set `compacted_pending=true` silently so the next post-compaction hook
# delivers the Re-Anchor Card AFTER the summarizer runs.
set -u

HOOK_DIR="$(dirname "${BASH_SOURCE[0]}")"
# shellcheck source=hooks/lib/harness-paths.sh
# shellcheck disable=SC1091
. "${HOOK_DIR}/lib/harness-paths.sh" 2>/dev/null || true
# shellcheck source=hooks/lib/goal-issues.sh
# shellcheck disable=SC1091
. "${HOOK_DIR}/lib/goal-issues.sh" 2>/dev/null || true

INPUT=$(cat)
command -v python3 >/dev/null 2>&1 || exit 0

PARSED=$(printf '%s' "$INPUT" | python3 -I -B -c '
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    d = {}
if not isinstance(d, dict):
    d = {}
print(str(d.get("session_id") or ""))
print(str(d.get("cwd") or ""))
print("" if d.get("checkpoint_step") is None else str(d.get("checkpoint_step")))
' 2>/dev/null)

SID_FULL="${PARSED%%$'\n'*}"
REST="${PARSED#*$'\n'}"
CWD="${REST%%$'\n'*}"
CP_STEP="${REST#*$'\n'}"
[ "$REST" = "$CWD" ] && CP_STEP=""
[ -n "${CWD:-}" ] || CWD="$PWD"

HARNESS="$(kit_harness)"
SID12="$(kit_sid12 "${SID_FULL}")"
STATE_DIR="$(kit_state_dir "${SID_FULL:-na}")"
MODE="${KIT_COMPACT_MODE:-post}"

GOAL_FILE=""
if [ -n "${SID_FULL:-}" ] && declare -F gi_resolve_goal_file >/dev/null 2>&1; then
	GOAL_FILE="$(gi_resolve_goal_file "${SID_FULL}" "${CWD}" 2>/dev/null || true)"
fi

# Also clear legacy /tmp/claude-skill-loaded-* when in Claude mode or when a
# legacy marker exists for this session id.
LEGACY_ARGS=()
[ -n "${SID12:-}" ] && LEGACY_ARGS=(--legacy-sid12 "${SID12}")
CP_ARGS=()
case "${CP_STEP:-}" in
'' | *[!0-9]*) ;;
*) CP_ARGS=(--checkpoint "${CP_STEP}") ;;
esac
GOAL_ARGS=()
[ -n "${GOAL_FILE:-}" ] && GOAL_ARGS=(--goal-file "${GOAL_FILE}")

ANCHOR=""
if [ -f "${HOOK_DIR}/lib/session-state.py" ]; then
	ANCHOR="$(python3 -I -B "${HOOK_DIR}/lib/session-state.py" on-compact \
		"${STATE_DIR}" "${CWD}" "${HARNESS}" \
		--mode "${MODE}" ${CP_ARGS[@]+"${CP_ARGS[@]}"} ${GOAL_ARGS[@]+"${GOAL_ARGS[@]}"} ${LEGACY_ARGS[@]+"${LEGACY_ARGS[@]}"} 2>/dev/null || true)"
elif [ -n "${SID12:-}" ]; then
	rm -f "${STATE_DIR}/skills/"* "/tmp/claude-skill-loaded-${SID12}-"* 2>/dev/null || true
fi

[ "${MODE}" = "pre" ] && exit 0
[ -n "${ANCHOR}" ] || exit 0

ANCHOR_TEXT="${ANCHOR}" python3 -I -B -c '
import json, os
print(json.dumps({"hookSpecificOutput": {
    "hookEventName": "SessionStart",
    "additionalContext": os.environ["ANCHOR_TEXT"],
}}))
'
exit 0
