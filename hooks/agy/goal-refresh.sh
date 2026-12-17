#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# .agy/hooks/goal-refresh.sh -- Antigravity (agy) PreInvocation hook.
# Restates active goals once per user prompt, drains queued PostToolUse outbox
# notices, and emits debounced multi-day drift Compass Pulses via injectSteps.
set -uo pipefail

# shellcheck source=hooks/agy/lib/agy-root.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/agy-root.sh" 2>/dev/null || {
	exit 0
}
agy_run goal-refresh goal-refresh PreInvocation
