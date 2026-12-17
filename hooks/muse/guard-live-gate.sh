#!/usr/bin/env bash
# .muse/hooks/guard-live-gate.sh -- Muse Code PreToolUse hook (bash).
#
# Envelope contract, recorded live from `muse exec` (see hooks/README.md,
# Muse Code section): the Muse payload carries the command at
# `tool_input.command` and the checkout at `cwd`, both under the same names
# as Claude's, so no translation is needed. Delegates to
# .claude/hooks/guard-live-gate.sh. The per-call `CLAUDE_HOOK_ALLOW=1`
# override keeps its name: it is command text, not environment (Muse hooks
# run with a cleared environment -- exported variables do not survive).
set -uo pipefail

# shellcheck source=hooks/muse/lib/muse-root.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/muse-root.sh"

CLAUDE_HOOK="$(muse_core_hook guard-live-gate.sh 2>/dev/null || true)"
[ -x "${CLAUDE_HOOK}" ] || exit 0
payload="$(cat)"
kit_muse_prepare "guard-live-gate.sh" "${payload}"
[ $? -eq 3 ] && exit 0
printf '%s' "${payload}" | exec "${CLAUDE_HOOK}"
