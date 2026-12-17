#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# .muse/hooks/scheduled-prompt-guard.sh -- Muse Code PreToolUse hook.
set -uo pipefail

# shellcheck source=hooks/muse/lib/muse-root.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/muse-root.sh"

CORE_HOOK="$(muse_core_hook scheduled-prompt-guard.sh)" || exit 0
payload="$(cat)"
kit_muse_prepare "scheduled-prompt-guard.sh" "${payload}"
[ $? -eq 3 ] && exit 0
printf '%s' "${payload}" | exec "${CORE_HOOK}"
