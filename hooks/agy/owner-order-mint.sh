#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# .agy/hooks/owner-order-mint.sh -- Antigravity (agy) PreInvocation hook.
set -uo pipefail

# shellcheck source=hooks/agy/lib/agy-root.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/agy-root.sh" 2>/dev/null || {
	exit 0
}
agy_run owner-order-mint owner-order-mint PreInvocation
