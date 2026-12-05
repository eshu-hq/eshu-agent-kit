#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/scheduled-prompt-guard.sh - PreToolUse hook for the tools that hand the
# agent's own text back to a session as a prompt: ScheduleWakeup, CronCreate,
# RemoteTrigger, the desktop scheduled-task tools, and start_session.
#
# owner-order-mint.sh turns a `push it` line in a prompt the OWNER typed into a
# one-push order. A prompt the agent schedules or starts a session with is text the agent wrote,
# so one with a line the mint grammar would accept is refused here (exit 2, one
# stderr line naming the owner). The grammar lives in lib/owner-order-mint.py
# (--scheduled-guard); every string anywhere in tool_input is checked, so the
# tool's field names do not matter.
#
# Eshu-family repos only, like the mint. Fail-open: exits 0 on missing python3,
# unparseable stdin, or KIT_OWNER_ORDER_MINT_OFF=1. CLAUDE_HOOK_ALLOW=1 does not
# waive it: an agent could type that prefix itself.
set -uo pipefail

[ "${KIT_OWNER_ORDER_MINT_OFF:-0}" = "1" ] && exit 0
command -v python3 >/dev/null 2>&1 || exit 0
helper="$(dirname "${BASH_SOURCE[0]}")/lib/owner-order-mint.py"
[ -f "${helper}" ] || exit 0

python3 -I "${helper}" --scheduled-guard
rc=$?
[ "${rc}" -eq 2 ] && exit 2
exit 0
