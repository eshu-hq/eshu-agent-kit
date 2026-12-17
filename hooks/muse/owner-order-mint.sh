#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# .muse/hooks/owner-order-mint.sh -- Muse Code UserPromptSubmit hook (no
# matcher). The Muse payload carries `session_id`, `cwd` and `prompt` under the
# same names as Claude's, so no translation is needed. This wrapper resolves the
# sibling by wrapper location (invocation cwd may be any subdirectory) and
# delegates to .claude/hooks/owner-order-mint.sh.
set -uo pipefail

# shellcheck source=hooks/muse/lib/muse-root.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/muse-root.sh"

CLAUDE_HOOK="$(muse_core_hook owner-order-mint.sh 2>/dev/null || true)"
[ -x "${CLAUDE_HOOK}" ] || exit 0
payload="$(cat)"
kit_muse_prepare "owner-order-mint.sh" "${payload}"
[ $? -eq 3 ] && exit 0
export KIT_HARNESS=muse
printf '%s' "${payload}" | exec "${CLAUDE_HOOK}"
