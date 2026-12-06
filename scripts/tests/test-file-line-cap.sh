#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# Enforces the 500-line file cap across all tracked *.sh, *.py, and *.md files
# (excluding testdata/ fixtures) and verifies the checker with hermetic RED and
# GREEN synthetic cases.
set -euo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

python3 - "${KIT_DIR}" <<'EOF'
import pathlib
import subprocess
import sys
import tempfile

CAP = 500
root = pathlib.Path(sys.argv[1])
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


def is_testdata(rel: str) -> bool:
    return rel.startswith("testdata/") or "/testdata/" in rel


def check_cap(entries: list[tuple[str, pathlib.Path]], cap: int = CAP) -> list[str]:
    violations: list[str] = []
    for rel, path in entries:
        if is_testdata(rel) or not path.is_file():
            continue
        lines = sum(1 for _ in path.open(encoding="utf-8", errors="replace"))
        if lines > cap:
            violations.append(f"{rel}:{lines}")
    return violations


# 0. Pin CAP independently so mutating CAP fails immediately.
if CAP == 500:
    ok("CAP is pinned to 500 lines")
else:
    no(f"expected CAP == 500, got {CAP}")

# 1. All tracked *.sh, *.py, *.md files in the repo satisfy the 500-line cap.
tracked = subprocess.run(
    ["git", "-C", str(root), "ls-files", "*.sh", "*.py", "*.md"],
    capture_output=True,
    text=True,
    check=True,
).stdout.splitlines()

repo_entries = [(rel, root / rel) for rel in tracked]
repo_violations = check_cap(repo_entries)
if repo_violations:
    for item in repo_violations:
        no(f"tracked file exceeds {CAP}-line cap: {item}")
else:
    checked = sum(1 for rel, p in repo_entries if not is_testdata(rel) and p.is_file())
    ok(f"all {checked} tracked *.sh/*.py/*.md files are <= {CAP} lines")

# 2. Hermetic RED/GREEN self-checks in a temporary directory using literal
# line counts (501/500/550) so mutating CAP cannot mask regressions.
with tempfile.TemporaryDirectory() as td:
    tmp = pathlib.Path(td)
    over_sh = tmp / "over.sh"
    over_sh.write_text("echo x\n" * 501, encoding="utf-8")
    over_md = tmp / "over.md"
    over_md.write_text("line\n" * 501, encoding="utf-8")

    red = check_cap([("over.sh", over_sh), ("over.md", over_md)])
    if red == ["over.sh:501", "over.md:501"]:
        ok("RED: 501-line synthetic .sh and .md files are flagged")
    else:
        no(f"RED: expected 501-line files flagged, got {red}")

    exact_sh = tmp / "exact.sh"
    exact_sh.write_text("echo x\n" * 500, encoding="utf-8")
    exact_md = tmp / "exact.md"
    exact_md.write_text("line\n" * 500, encoding="utf-8")
    fixture = tmp / "testdata" / "big.md"
    fixture.parent.mkdir(parents=True, exist_ok=True)
    fixture.write_text("line\n" * 550, encoding="utf-8")

    green = check_cap(
        [
            ("exact.sh", exact_sh),
            ("exact.md", exact_md),
            ("testdata/big.md", fixture),
        ]
    )
    if green == []:
        ok("GREEN: 500-line files and testdata/ fixtures pass")
    else:
        no(f"GREEN: expected 0 violations, got {green}")

print(f"\nfile-line-cap: {passed} passed, {failed} failed")
sys.exit(0 if failed == 0 else 1)
EOF
