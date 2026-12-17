#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# .muse/hooks/on-compact.sh -- Muse Code SessionStart + PreCompact hook.
#
#   PreCompact                   -> KIT_COMPACT_MODE=pre: snapshot active skills
#                                   and workspace into Muse's state dir, clear
#                                   markers, set compacted_pending=true, exit 0
#                                   silently (the next post-compaction hook
#                                   delivers the Re-Anchor Card AFTER compaction).
#   SessionStart, source=startup -> emit bootstrap anchor ONLY when an active
#                                   goal or DERIVED constraints already exist;
#                                   otherwise silent.
#   SessionStart, other/resume   -> KIT_COMPACT_MODE=post: clear markers and
#                                   emit Re-Anchor Card with `read_skill` hints.
set -uo pipefail

# shellcheck source=hooks/muse/lib/muse-root.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/muse-root.sh"

payload="$(cat)"
command -v python3 >/dev/null 2>&1 || exit 0
[ -n "${payload}" ] || exit 0

route="$(printf '%s' "${payload}" | python3 -I -B -c '
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    print("silent")
    raise SystemExit(0)
if not isinstance(d, dict):
    print("silent")
    raise SystemExit(0)
event = d.get("hook_event_name") or ""
if event == "PreCompact":
    print("pre")
elif event == "SessionStart":
    print("startup" if (d.get("source") or "") == "startup" else "post")
else:
    print("silent")
' 2>/dev/null)" || route="silent"

[ "${route}" != "silent" ] || exit 0
kit_muse_prepare "on-compact.sh" "${payload}"
[ $? -eq 3 ] && exit 0

if [ "${route}" = "startup" ]; then
	CORE_LIB="$(muse_core_lib_dir 2>/dev/null || true)"
	[ -n "${CORE_LIB}" ] && [ -f "${CORE_LIB}/harness-paths.sh" ] && [ -f "${CORE_LIB}/session-state.py" ] || exit 0
	# shellcheck disable=SC1091
	. "${CORE_LIB}/harness-paths.sh" 2>/dev/null || exit 0
	# shellcheck disable=SC1091
	. "${CORE_LIB}/goal-issues.sh" 2>/dev/null || true
	parsed="$(printf '%s' "${payload}" | python3 -I -B -c '
import json, sys
d = json.load(sys.stdin)
print(str(d.get("session_id") or ""))
print(str(d.get("cwd") or ""))
' 2>/dev/null)" || exit 0
	sid="${parsed%%$'\n'*}"
	cwd="${parsed#*$'\n'}"
	[ -n "${sid}" ] || exit 0
	[ -n "${cwd}" ] || cwd="$PWD"
	sdir="$(kit_state_dir "${sid}")"
	gfile=""
	declare -F gi_resolve_goal_file >/dev/null 2>&1 && gfile="$(gi_resolve_goal_file "${sid}" "${cwd}" 2>/dev/null || true)"
	gargs=()
	[ -n "${gfile}" ] && gargs=(--goal-file "${gfile}")
	anchor="$(python3 -I -B "${CORE_LIB}/session-state.py" build-anchor "${sdir}" "${cwd}" muse --reason start ${gargs[@]+"${gargs[@]}"} 2>/dev/null || true)"
	[ -n "${anchor}" ] || exit 0
	ANCHOR="${anchor}" python3 -I -B -c '
import json, os
print(json.dumps({"hookSpecificOutput": {"hookEventName": "SessionStart", "additionalContext": os.environ["ANCHOR"]}}))
'
	exit 0
fi

CORE_HOOK="$(muse_core_hook on-compact.sh)" || exit 0
export KIT_COMPACT_MODE="${route}"
printf '%s' "${payload}" | exec "${CORE_HOOK}"
