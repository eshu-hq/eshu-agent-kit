#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# Enforces CONTRIBUTING.md suite registration:
#   - Every scripts/tests/test-*.sh and hooks/tests/test-*.sh (excluding declared
#     sourced helpers) MUST appear in scripts/run-tests.sh.
#   - Every suite listed in scripts/run-tests.sh MUST exist on disk.
set -euo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

python3 - "${KIT_DIR}" <<'EOF'
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1])
runner = root / "scripts" / "run-tests.sh"

# Declared sourced helpers (not standalone suites; sourced by parent suites).
SOURCED_HELPERS = {
    "hooks/tests/test-goal-continue-hook-cases.sh",
    "hooks/tests/test-goal-continue-hook-budget-cases.sh",
    "hooks/tests/test-goal-targets-sidecar-cases.sh",
}

text = runner.read_text(encoding="utf-8")
m = re.search(r"(?ms)^suites=\(\n(.*?)\n\)", text)
if not m:
    print("not ok - could not locate suites=(...) array in scripts/run-tests.sh", file=sys.stderr)
    sys.exit(1)

listed = []
for raw in m.group(1).splitlines():
    entry = raw.strip()
    if not entry or entry.startswith("#"):
        continue
    listed.append(entry)

listed_set = set(listed)
passed = 0
failed = 0


def ok(msg: str) -> None:
    global passed
    print(f"ok - {msg}")
    passed += 1


def no(msg: str) -> None:
    global failed
    print(f"not ok - {msg}")
    failed += 1


# 1. Every suite listed in scripts/run-tests.sh exists on disk and is unique.
missing = [s for s in listed if not (root / s).is_file()]
if missing:
    for s in missing:
        no(f"listed suite exists on disk: {s}")
else:
    ok(f"all {len(listed)} listed suites in scripts/run-tests.sh exist on disk")

dups = sorted({s for s in listed if listed.count(s) > 1})
if dups:
    for s in dups:
        no(f"duplicate entry in scripts/run-tests.sh: {s}")
else:
    ok("no duplicate entries in scripts/run-tests.sh")

# 2. Declared sourced helpers actually exist and are not listed as standalone suites.
for helper in sorted(SOURCED_HELPERS):
    hp = root / helper
    if not hp.is_file():
        no(f"declared sourced helper exists on disk: {helper}")
    elif helper in listed_set:
        no(f"declared sourced helper is not listed as standalone suite: {helper}")
    else:
        ok(f"declared sourced helper accounted for: {helper}")

# 3. Every scripts/tests/test-*.sh and hooks/tests/test-*.sh (except helpers) is registered.
on_disk = []
for rel_dir in ("scripts/tests", "hooks/tests"):
    for p in sorted((root / rel_dir).glob("test-*.sh")):
        rel = p.relative_to(root).as_posix()
        if rel in SOURCED_HELPERS:
            continue
        on_disk.append(rel)

unregistered = [s for s in on_disk if s not in listed_set]
if unregistered:
    for s in unregistered:
        no(f"standalone test suite registered in scripts/run-tests.sh: {s}")
else:
    ok(f"all {len(on_disk)} standalone suites under scripts/tests and hooks/tests are registered")

print(f"\nsuite-registration: {passed} passed, {failed} failed")
sys.exit(0 if failed == 0 else 1)
EOF
