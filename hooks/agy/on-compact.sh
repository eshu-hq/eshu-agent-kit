#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# .agy/hooks/on-compact.sh -- Antigravity (agy) PreInvocation compaction detector.
#
# agy has no PreCompact/PostCompact lifecycle event, so this PreInvocation
# wrapper watches transcriptPath for new CHECKPOINT entries. When the count
# advances, it delegates to .claude/hooks/on-compact.sh (clearing stale
# skill-loaded markers) and injects the compaction reminder as a systemMessage.
set -uo pipefail

# shellcheck source=hooks/agy/lib/agy-root.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/agy-root.sh" 2>/dev/null || {
	exit 0
}
agy_run on-compact on-compact PreInvocation
