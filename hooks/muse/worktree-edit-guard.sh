#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# .muse/hooks/worktree-edit-guard.sh -- Muse Code PreToolUse hook (write_file,
# edit_file). Muse names the edited file `tool_input.path` where Claude uses
# `tool_input.file_path`, and the path may be relative to the payload `cwd`.
# The translation fills `file_path` from `path` (joined onto `cwd` when
# relative), then delegates to .claude/hooks/worktree-edit-guard.sh. `path` is
# the field Muse edits; a payload carrying both fields that name different
# files is refused (exit 2), so the guard never judges one file while Muse
# writes another. Fail-open is inherited: without python3 the payload passes
# through raw.
#
# Overrides on Muse: Muse hooks run with a cleared environment, so
# KIT_WORKTREE_GUARD_OFF, CLAUDE_HOOK_ALLOW, and KIT_REQUIRE_WORKTREE set in
# the session have no effect here. The marker's exempt path prefixes
# (.agents/require-worktree) are the only override; deleting the marker is the
# other way out.
set -uo pipefail

# shellcheck source=hooks/muse/lib/muse-root.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/muse-root.sh"

CLAUDE_HOOK="$(muse_core_hook worktree-edit-guard.sh 2>/dev/null || true)"
payload="$(cat)"

translated="$(printf '%s' "${payload}" | python3 -c '
import json, sys
raw = sys.stdin.read()
try:
    d = json.loads(raw)
except Exception:
    print(raw, end="")
    raise SystemExit(0)
ti = d.get("tool_input")
if isinstance(ti, dict) and ti.get("path"):
    p = ti["path"]
    if isinstance(p, str) and not p.startswith("/") and d.get("cwd"):
        p = d["cwd"].rstrip("/") + "/" + p
    fp = ti.get("file_path")
    if fp and fp != p:
        raise SystemExit(3)
    ti["file_path"] = p
print(json.dumps(d))
' 2>/dev/null)"
translate_rc=$?
[ "${translate_rc}" -eq 0 ] || translated="${payload}"

kit_muse_prepare "worktree-edit-guard.sh" "${payload}"
[ $? -eq 3 ] && exit 0
[ -x "${CLAUDE_HOOK}" ] || exit 0
if [ "${translate_rc}" -eq 3 ]; then
	printf 'worktree-edit-guard: the edit names two different files (tool_input.path and tool_input.file_path); send one so the guard and the editor see the same path.\n' >&2
	exit 2
fi
export KIT_HARNESS=muse
printf '%s' "${translated}" | exec "${CLAUDE_HOOK}"
