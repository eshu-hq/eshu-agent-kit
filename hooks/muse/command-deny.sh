#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# .muse/hooks/command-deny.sh -- Muse Code PreToolUse hook (bash).
# Delegates to .claude/hooks/command-deny.sh with KIT_HARNESS=muse. The Muse
# payload carries the command at `tool_input.command` and the checkout at
# `cwd`, as Claude's does. It has no `agent_id`, so the subagent make rule
# stays inert here. The per-call `CLAUDE_HOOK_ALLOW=1` override is command
# text, not environment (Muse hooks run with a cleared environment).
set -uo pipefail

# shellcheck source=hooks/muse/lib/muse-root.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/muse-root.sh"

CLAUDE_HOOK="$(muse_core_hook command-deny.sh 2>/dev/null || true)"
[ -x "${CLAUDE_HOOK}" ] || exit 0
payload="$(cat)"
kit_muse_prepare "command-deny.sh" "${payload}"
[ $? -eq 3 ] && exit 0
export KIT_HARNESS=muse
printf '%s' "${payload}" | exec "${CLAUDE_HOOK}"
