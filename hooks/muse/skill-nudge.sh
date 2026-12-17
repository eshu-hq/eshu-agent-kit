#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# .muse/hooks/skill-nudge.sh -- Muse Code PreToolUse hook (write_file, edit_file, bash).
# Translates `tool_input.path` -> `file_path` for edit tools, forwards `bash`
# payloads for Bash file-write checks and Wave 3 command-intent skill gating,
# and surfaces any pending mid-turn post-compaction Re-Anchor note on block.
set -uo pipefail

# shellcheck source=hooks/muse/lib/muse-root.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/muse-root.sh"

CORE_HOOK="$(muse_core_hook skill-nudge.sh)" || exit 0
payload="$(cat)"

translated="$(printf '%s' "${payload}" | python3 -I -B -c '
import json, sys
raw = sys.stdin.read()
try:
    d = json.loads(raw)
except Exception:
    print(raw, end="")
    raise SystemExit(0)
if isinstance(d, dict):
    ti = d.get("tool_input")
    if isinstance(ti, dict) and not ti.get("file_path") and ti.get("path"):
        p = ti["path"]
        if not p.startswith("/") and d.get("cwd"):
            p = d["cwd"].rstrip("/") + "/" + p
        ti["file_path"] = p
print(json.dumps(d))
' 2>/dev/null)" || translated="${payload}"

kit_muse_prepare "skill-nudge.sh" "${payload}"
[ $? -eq 3 ] && exit 0

err_tmp="$(mktemp 2>/dev/null)" || exec "${CORE_HOOK}" <<<"${translated}"
printf '%s' "${translated}" | "${CORE_HOOK}" 2>"${err_tmp}"
rc=$?
if [ "${rc}" -eq 2 ]; then
	cat "${err_tmp}" >&2
	CORE_LIB="$(muse_core_lib_dir 2>/dev/null || true)"
	if [ -n "${CORE_LIB}" ] && [ -f "${CORE_LIB}/harness-paths.sh" ] && [ -f "${CORE_LIB}/session-state.py" ]; then
		# shellcheck disable=SC1091
		. "${CORE_LIB}/harness-paths.sh" 2>/dev/null || true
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
			note="$(python3 -I -B "${CORE_LIB}/session-state.py" pending-note "$(kit_state_dir "${sid}")" "${cwd:-$PWD}" muse --clear 2>/dev/null || true)"
			[ -n "${note}" ] && printf '\n%s\n' "${note}" >&2
		fi
	fi
fi
rm -f "${err_tmp}" 2>/dev/null || true
exit "${rc}"
