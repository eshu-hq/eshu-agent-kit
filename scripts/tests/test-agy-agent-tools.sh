#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# Regression tests for Antigravity (agy) agent frontmatter tool declarations.
# Omitting `tools:` in .agy/agents/*.md falls back to a small read-only default
# set without edit_file, write_file, or run_command, breaking write roles like
# develop-eshu and develop-eshu-deep.
set -euo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
passed=0
failed=0

ok() {
	printf 'ok - %s\n' "$1"
	passed=$((passed + 1))
}

no() {
	printf 'not ok - %s\n' "$1" >&2
	failed=$((failed + 1))
}

if python3 "${KIT_DIR}/agents/agent-roles.py" check >/dev/null; then
	ok "agent-roles.py check passes"
else
	no "agent-roles.py check failed"
fi

if python3 - "${KIT_DIR}" <<'PY'; then
import json
import re
import sys
from pathlib import Path

root = Path(sys.argv[1])
manifest = json.loads((root / "agents" / "roles.json").read_text())
raw = manifest["roles"]

def resolve_access(name):
    spec = dict(raw[name])
    if "access" in spec:
        return spec["access"]
    return resolve_access(spec["base"])

write_required = {"read_file", "edit_file", "write_file", "run_command", "manage_task"}
read_required = {"read_file", "run_command", "manage_task"}
read_forbidden = {"edit_file", "write_file"}

errors = []
write_count = 0
read_count = 0

for name in sorted(raw):
    access = resolve_access(name)
    path = root / ".agy" / "agents" / f"{name}.md"
    if not path.is_file():
        errors.append(f"missing {path}")
        continue
    text = path.read_text()
    m = re.match(r"^---\n(.*?)\n---\n", text, re.S)
    if not m:
        errors.append(f"{name}: missing YAML frontmatter")
        continue
    fm = m.group(1)
    tm = re.search(r"(?m)^tools:\s*\[([^\]]*)\]\s*$", fm)
    if not tm:
        errors.append(f"{name}: missing explicit tools: list in frontmatter")
        continue
    tools = {t.strip() for t in tm.group(1).split(",") if t.strip()}
    if access == "write":
        write_count += 1
        missing = sorted(write_required - tools)
        if missing:
            errors.append(f"{name} (write): missing tools {missing}")
    else:
        read_count += 1
        missing = sorted(read_required - tools)
        if missing:
            errors.append(f"{name} (read): missing tools {missing}")
        forbidden = sorted(read_forbidden & tools)
        if forbidden:
            errors.append(f"{name} (read): must not grant {forbidden}")

if write_count == 0 or read_count == 0:
    errors.append(f"unexpected role counts: write={write_count} read={read_count}")

if errors:
    for e in errors:
        print(e, file=sys.stderr)
    sys.exit(1)
PY
	ok "all .agy/agents/*.md declare explicit tools matching access=write/read"
else
	no "one or more .agy/agents/*.md have invalid or missing tools:"
fi

printf '\nagy-agent-tools: %d passed, %d failed\n' "${passed}" "${failed}"
[ "${failed}" -eq 0 ]
