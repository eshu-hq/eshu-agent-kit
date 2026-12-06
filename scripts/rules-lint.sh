#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# scripts/rules-lint.sh - lint kit rule files under rules/*.md.
#
# Usage: bash scripts/rules-lint.sh [ROOT_DIR]
# Exit 0 with "OK rules-lint passed" when clean, 1 with per-file reasons otherwise.
#
# Checks every rules/*.md except rules/README.md:
#   1. Line 1 is "---" and YAML frontmatter defines a non-empty `paths:` list.
#   2. File is <= 25 lines ("Rules point; they never restate").
#   3. No relative markdown links escaping rules/ (`](../`), which dangle once
#      install.sh --rules symlinks rules/*.md into <repo>/.claude/rules/.
set -euo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT_DIR="${1:-${KIT_DIR}}"

python3 - "${ROOT_DIR}" <<'EOF'
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1])
rules_dir = root / "rules"

if not rules_dir.is_dir():
    print(f"FAIL rules-lint: rules directory not found: {rules_dir}", file=sys.stderr)
    sys.exit(1)

rule_files = sorted(
    p for p in rules_dir.rglob("*.md")
    if p.relative_to(root).as_posix() != "rules/README.md"
)

if not rule_files:
    print(f"FAIL rules-lint: no rule files found under {rules_dir}", file=sys.stderr)
    sys.exit(1)

errs = []

for md in rule_files:
    rel = md.relative_to(root).as_posix()
    text = md.read_text(encoding="utf-8", errors="replace")
    lines = text.splitlines()

    # 1. Line 1 is "---" and YAML frontmatter defines a non-empty paths: list.
    if not lines or lines[0] != "---":
        errs.append(f'{rel}: line 1 must be "---" (YAML frontmatter required)')
    else:
        end_idx = None
        for idx in range(1, len(lines)):
            if lines[idx] == "---":
                end_idx = idx
                break
        if end_idx is None:
            errs.append(f'{rel}: unclosed YAML frontmatter (missing closing "---")')
        else:
            fm = lines[1:end_idx]
            paths = []
            in_paths = False
            paths_indent = 0
            for fl in fm:
                stripped = fl.strip()
                if not stripped or stripped.startswith("#"):
                    continue
                indent = len(fl) - len(fl.lstrip(" \t"))
                m = re.match(r"^[ \t]*paths[ \t]*:(.*)$", fl)
                if m:
                    rest = m.group(1).strip()
                    fm_flow = re.match(r"^\[([^\]]*)\]", rest)
                    if fm_flow:
                        for part in fm_flow.group(1).split(","):
                            item = part.strip().strip('"').strip("'").strip()
                            if item:
                                paths.append(item)
                        in_paths = False
                    elif not rest or rest.startswith("#"):
                        in_paths = True
                        paths_indent = indent
                    else:
                        in_paths = False
                    continue
                if in_paths:
                    if re.match(r"^[ \t]*[A-Za-z_][A-Za-z0-9_-]*[ \t]*:", fl) and indent <= paths_indent:
                        in_paths = False
                        continue
                    lm = re.match(r"^[ \t]*-[ \t]*(.*)$", fl)
                    if lm and indent >= paths_indent:
                        item = lm.group(1).strip()
                        if item and not item.startswith("#"):
                            item = item.strip('"').strip("'").strip()
                            if item:
                                paths.append(item)
                    elif indent <= paths_indent:
                        in_paths = False
            if not paths:
                errs.append(f'{rel}: YAML frontmatter must define a non-empty "paths:" list')

    # 2. File is <= 25 lines.
    if len(lines) > 25:
        errs.append(f'{rel}: {len(lines)} lines exceeds 25-line cap ("Rules point; they never restate")')

    # 3. No relative markdown links escaping rules/ (`](../`).
    for idx, line in enumerate(lines, 1):
        if re.search(r"\]\(\.\./", line):
            errs.append(
                f"{rel}:{idx}: relative markdown link escapes rules/ "
                "(dangles once install.sh --rules symlinks into .claude/rules/)"
            )

if errs:
    for err in errs:
        print(f"FAIL rules-lint: {err}", file=sys.stderr)
    sys.exit(1)

print("OK rules-lint passed")
EOF
