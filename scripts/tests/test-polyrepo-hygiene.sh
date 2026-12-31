#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# Automated regression test verifying zero legacy sprint codes or deleted
# monolith paths remain under skills/, rules/, or templates/, plus hermetic
# RED/GREEN coverage of the scanner itself.
set -euo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

python3 - "${KIT_DIR}" <<'PY'
import pathlib
import re
import sys
import tempfile

root = pathlib.Path(sys.argv[1])
passed = 0
failed = 0

BANNED_SPRINT_RE = re.compile(
    r"\b(?:B-\d+|C-\d+|PR-[A-Z]\d+|R-\d+|[Ii]f[a\u00e1]\s*[Pp]\d+|[Ii]f[a\u00e1]|[Oo]d[u\u00f9]|rc-\d+)\b"
)
BANNED_MONOLITH_RE = re.compile(
    r"(?:go/internal/collector/|go/cmd/api(?:/|\b)|go/cmd/mcp-server(?:/|\b)|sdk/go/factschema|sdk/go/collector)"
)

# Self-test fixtures inside publish/scripts intentionally carry synthetic examples.
EXEMPT_PREFIXES = (
    "skills/eshu/publish/scripts/test-check-shape.sh",
    "skills/eshu/publish/scripts/testdata/",
)


def ok(msg: str) -> None:
    global passed
    print(f"ok - {msg}")
    passed += 1


def no(msg: str) -> None:
    global failed
    print(f"not ok - {msg}")
    failed += 1


def scan_tree(base: pathlib.Path) -> tuple[list[str], list[str]]:
    sprint_hits: list[str] = []
    monolith_hits: list[str] = []
    for top in ("skills", "rules", "templates"):
        top_dir = base / top
        if not top_dir.is_dir():
            continue
        for p in sorted(top_dir.rglob("*")):
            if not p.is_file():
                continue
            rel = p.relative_to(base).as_posix()
            if any(rel == ex or rel.startswith(ex) for ex in EXEMPT_PREFIXES):
                continue
            try:
                text = p.read_text(encoding="utf-8")
            except UnicodeDecodeError:
                continue
            for lineno, line in enumerate(text.splitlines(), 1):
                for m in BANNED_SPRINT_RE.finditer(line):
                    sprint_hits.append(f"{rel}:{lineno}: {m.group(0)}")
                for m in BANNED_MONOLITH_RE.finditer(line):
                    monolith_hits.append(f"{rel}:{lineno}: {m.group(0)}")
    return sprint_hits, monolith_hits


# 1. Live kit tree checks.
sprint_hits, monolith_hits = scan_tree(root)
if not sprint_hits:
    ok("zero banned sprint codes remain under skills/, rules/, templates/")
else:
    no("banned sprint codes found:\n  " + "\n  ".join(sprint_hits[:20]))

if not monolith_hits:
    ok("zero deleted monolith paths remain under skills/, rules/, templates/")
else:
    no("deleted monolith paths found:\n  " + "\n  ".join(monolith_hits[:20]))

# 2. Skill and rule replacements are in place.
if not (root / "skills/eshu/golden-corpus-rigor").exists() and (
    root / "skills/eshu/e2e-integration-rigor/SKILL.md"
).is_file():
    ok("golden-corpus-rigor replaced by e2e-integration-rigor")
else:
    no("expected golden-corpus-rigor removed and e2e-integration-rigor/SKILL.md present")

if not (root / "rules/golden-corpus.md").exists() and (
    root / "rules/e2e-and-contracts.md"
).is_file():
    ok("rules/golden-corpus.md replaced by rules/e2e-and-contracts.md")
else:
    no("expected rules/golden-corpus.md removed and rules/e2e-and-contracts.md present")

# 3. O(1) Future Collector onboarding checklist exists in contract-rigor.
contract_md = (root / "skills/eshu/contract-rigor/SKILL.md").read_text(encoding="utf-8")
if (
    "Adding a New Collector" in contract_md
    and "templates/collector" in contract_md
    and "fixturepack" in contract_md
    and "go-collector-ci.yml" in contract_md
):
    ok("contract-rigor documents the O(1) new-collector onboarding checklist")
else:
    no("contract-rigor missing O(1) new-collector onboarding checklist items")

# 4. Hermetic RED/GREEN checks on synthetic trees.
with tempfile.TemporaryDirectory() as td:
    tmp = pathlib.Path(td)
    (tmp / "skills/eshu/demo").mkdir(parents=True)
    (tmp / "rules").mkdir(parents=True)
    (tmp / "templates").mkdir(parents=True)

    (tmp / "skills/eshu/demo/SKILL.md").write_text(
        "# Demo\nRun B-7 and update Odù fixture in go/internal/collector/aws/.\n",
        encoding="utf-8",
    )
    (tmp / "rules/demo.md").write_text(
        "Check sdk/go/factschema and Ifa P3.\n",
        encoding="utf-8",
    )
    red_sprint, red_mono = scan_tree(tmp)
    if len(red_sprint) >= 3 and len(red_mono) >= 2:
        ok("RED: scanner catches synthetic sprint codes and monolith paths")
    else:
        no(f"RED: expected >=3 sprint and >=2 monolith hits, got {red_sprint} / {red_mono}")

    (tmp / "skills/eshu/demo/SKILL.md").write_text(
        "# Demo\nRun the Conformance Suite and End-to-End Integration Suite against the Expected Snapshot.\n",
        encoding="utf-8",
    )
    (tmp / "rules/demo.md").write_text(
        "Check eshu-sdk/factschema and the Determinism Matrix.\n",
        encoding="utf-8",
    )
    green_sprint, green_mono = scan_tree(tmp)
    if not green_sprint and not green_mono:
        ok("GREEN: clean plain-English polyrepo text passes scanner")
    else:
        no(f"GREEN: unexpected hits: {green_sprint} / {green_mono}")

print(f"\npolyrepo-hygiene: {passed} passed, {failed} failed")
sys.exit(0 if failed == 0 else 1)
PY
