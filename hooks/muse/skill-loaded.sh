#!/usr/bin/env bash
# .muse/hooks/skill-loaded.sh -- Muse Code PostToolUse hook (read_skill).
#
# Envelope contract, recorded live from `muse exec` (see hooks/README.md,
# Muse Code section): Muse invokes skills through the
# `read_skill` tool with the id at `tool_input.name`, where Claude uses the
# `Skill` tool with `tool_input.skill`. The translation below fills `skill`
# from `name` when it is absent (the sibling also keeps a `name` fallback),
# then delegates to .claude/hooks/skill-loaded.sh so the marker convention
# (`/tmp/claude-skill-loaded-<sid12>-<id>`) stays shared across harnesses.
set -uo pipefail

# shellcheck source=hooks/muse/lib/muse-root.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/muse-root.sh"

CLAUDE_HOOK="$(muse_core_hook skill-loaded.sh 2>/dev/null || true)"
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
if isinstance(ti, dict) and not ti.get("skill") and ti.get("name"):
    ti["skill"] = ti["name"]
print(json.dumps(d))
' 2>/dev/null)" || translated="${payload}"

kit_muse_prepare "skill-loaded.sh" "${payload}"
[ $? -eq 3 ] && exit 0
[ -x "${CLAUDE_HOOK}" ] || exit 0
# Telemetry from the shared sibling attributes to muse through this.
export KIT_HARNESS=muse
printf '%s' "${translated}" | exec "${CLAUDE_HOOK}"
