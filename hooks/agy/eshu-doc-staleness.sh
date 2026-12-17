#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# .agy/hooks/eshu-doc-staleness.sh -- Antigravity (agy) PostToolUse hook (edit_file|write_file).
set -uo pipefail

# shellcheck source=hooks/agy/lib/agy-root.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/agy-root.sh" 2>/dev/null || {
	exit 0
}
agy_run eshu-doc-staleness eshu-doc-staleness PostToolUse
