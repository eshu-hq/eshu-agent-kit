#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# .muse/hooks/goal-refresh.sh -- Muse Code UserPromptSubmit hook.
# Delegates to core goal-refresh.sh AND checks Muse's session-state sidecar for
# any pending post-compaction Re-Anchor Card (set by PreCompact) or multi-day
# drift Compass Pulse, merging into one UserPromptSubmit additionalContext JSON.
set -uo pipefail

# shellcheck source=hooks/muse/lib/muse-root.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/muse-root.sh"

CORE_HOOK="$(muse_core_hook goal-refresh.sh)" || exit 0
payload="$(cat)"
kit_muse_prepare "goal-refresh.sh" "${payload}"
[ $? -eq 3 ] && exit 0

goal_out="$(printf '%s' "${payload}" | "${CORE_HOOK}" 2>/dev/null)" || goal_out=""

drift_text=""
CORE_LIB="$(muse_core_lib_dir 2>/dev/null || true)"
if [ -n "${CORE_LIB}" ] && [ -f "${CORE_LIB}/harness-paths.sh" ] && [ -f "${CORE_LIB}/session-state.py" ]; then
	# shellcheck disable=SC1091
	. "${CORE_LIB}/harness-paths.sh" 2>/dev/null || true
	# shellcheck disable=SC1091
	. "${CORE_LIB}/goal-issues.sh" 2>/dev/null || true
	parsed="$(printf '%s' "${payload}" | python3 -I -B -c '
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    raise SystemExit(0)
if isinstance(d, dict):
    print(str(d.get("session_id") or ""))
    print(str(d.get("cwd") or ""))
' 2>/dev/null)" || parsed=""
	sid="${parsed%%$'\n'*}"
	cwd="${parsed#*$'\n'}"
	if [ -n "${sid}" ]; then
		[ -n "${cwd}" ] || cwd="$PWD"
		sdir="$(kit_state_dir "${sid}")"
		gfile=""
		declare -F gi_resolve_goal_file >/dev/null 2>&1 && gfile="$(gi_resolve_goal_file "${sid}" "${cwd}" 2>/dev/null || true)"
		gargs=()
		[ -n "${gfile}" ] && gargs=(--goal-file "${gfile}")
		drift_text="$(python3 -I -B "${CORE_LIB}/session-state.py" check-drift "${sdir}" "${cwd}" muse ${gargs[@]+"${gargs[@]}"} 2>/dev/null || true)"
	fi
fi

if [ -z "${drift_text}" ]; then
	[ -n "${goal_out}" ] && printf '%s\n' "${goal_out}"
	exit 0
fi

GOAL_OUT="${goal_out}" DRIFT_TEXT="${drift_text}" python3 -I -B -c '
import json, os
graw = os.environ.get("GOAL_OUT", "").strip()
drift = os.environ.get("DRIFT_TEXT", "").strip()
gctx = ""
if graw:
    try:
        gctx = (json.loads(graw).get("hookSpecificOutput") or {}).get("additionalContext") or ""
    except ValueError:
        gctx = ""
parts = [p for p in (drift, gctx.strip()) if p]
if parts:
    print(json.dumps({"hookSpecificOutput": {
        "hookEventName": "UserPromptSubmit",
        "additionalContext": "\n\n".join(parts),
    }}))
'
exit 0
