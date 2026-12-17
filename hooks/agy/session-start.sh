#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# .agy/hooks/session-start.sh -- Antigravity (agy) SessionStart hook.
# Initializes harness-scoped sidecar state and injects a compact bootstrap
# anchor when an active goal or DERIVED constraints already exist.
set -uo pipefail

# shellcheck source=hooks/agy/lib/agy-root.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/agy-root.sh" 2>/dev/null || {
	exit 0
}
agy_run session-start session-start SessionStart
