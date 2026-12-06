#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/codex/skill-nudge.sh - Adapt Codex PreToolUse events to the shared
# skill-nudge.sh hook with KIT_HARNESS=codex (#133).
set -uo pipefail

repo_root="$(git rev-parse --show-toplevel 2>/dev/null)" || exit 0
core_hook="${repo_root}/.claude/hooks/skill-nudge.sh"
[ -x "${core_hook}" ] || exit 0
command -v python3 >/dev/null 2>&1 || exit 0

export KIT_HARNESS=codex
payload="$(cat)"
[ -n "${payload}" ] || exit 0

normalized="$(CODEX_REPO_ROOT="${repo_root}" printf '%s' "${payload}" | CODEX_REPO_ROOT="${repo_root}" python3 -c '
import json, os, re, shlex, sys

try:
    d = json.load(sys.stdin)
except Exception:
    raise SystemExit(0)
if not isinstance(d, dict):
    raise SystemExit(0)

sid = str(d.get("session_id") or d.get("thread_id") or "").strip()
tname = str(d.get("tool_name") or d.get("name") or "")
ti = d.get("tool_input")
if isinstance(ti, str):
    try:
        ti = json.loads(ti)
    except Exception:
        ti = {"input": ti}
if not isinstance(ti, dict):
    ti = {}

out_ti = dict(ti)
fp = out_ti.get("file_path") or out_ti.get("path") or out_ti.get("Path") or out_ti.get("target_file") or ""
patch_paths = []
if not fp and tname == "apply_patch":
    raw = str(out_ti.get("input") or out_ti.get("patch") or "")
    for m in re.finditer(r"^\*\*\* (?:(?:Update|Add|Delete) File|Move to):\s*(.+)$", raw, re.MULTILINE):
        p = m.group(1).strip()
        if p:
            patch_paths.append(p)
if not out_ti.get("command") and isinstance(out_ti.get("cmd"), str):
    out_ti["command"] = out_ti["cmd"]
# Codex `shell` passes argv as a list (["bash", "-lc", "..."]). Quote it back
# into one shell string so a ">" inside one argument stays text and a
# `bash -lc` script is unwrapped like any other.
argv = out_ti.get("command")
if isinstance(argv, list) and argv and all(isinstance(a, str) for a in argv):
    out_ti["command"] = shlex.join(argv)

mapped_tool = {
    "apply_patch": "Edit",
    "edit_file": "Edit",
    "write_file": "Write",
    "exec": "Bash",
    "exec_command": "Bash",
    "shell": "Bash",
}.get(tname, tname)

# A shell command resolves its relative paths against the directory Codex ran
# it in: workdir on the tool call, else the payload cwd, else the repo root.
cwd = str(out_ti.get("workdir") or out_ti.get("cwd") or d.get("cwd") or "")
root = os.environ.get("CODEX_REPO_ROOT") or ""
if cwd and not os.path.isabs(cwd) and root:
    cwd = os.path.join(root, cwd)

targets = patch_paths if patch_paths else [fp]
for target in targets:
    ti_copy = dict(out_ti)
    if target:
        if root and not os.path.isabs(target):
            target = os.path.join(root, target)
        ti_copy["file_path"] = target
    out = {
        "hook_event_name": "PreToolUse",
        "tool_name": mapped_tool,
        "session_id": sid,
        "tool_input": ti_copy,
    }
    if cwd:
        out["cwd"] = cwd
    print(json.dumps(out, separators=(",", ":")))
' 2>/dev/null)"

[ -n "${normalized}" ] || exit 0
while IFS= read -r line; do
	[ -n "${line}" ] || continue
	printf '%s' "${line}" | bash "${core_hook}" || exit $?
done <<<"${normalized}"
