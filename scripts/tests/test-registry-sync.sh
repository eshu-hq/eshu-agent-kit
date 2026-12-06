#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# Verifies skills/registry.md stays in sync with skills/core/* and skills/eshu/*
# inside valid contiguous Markdown tables (header + separator + contiguous rows)
# with no dangling table rows outside a table, plus hermetic RED/GREEN tests.
set -euo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

python3 - "${KIT_DIR}" <<'EOF'
import pathlib, re, sys, tempfile

root = pathlib.Path(sys.argv[1])
passed = failed = 0
FENCE_RE = re.compile(r"^\s*(?:```|~~~)")
SEP_CELL_RE = re.compile(r"^\s*:?-+:?\s*$")


def report(cond: bool, ok_msg: str, fail_msg: str = "") -> None:
    global passed, failed
    if cond:
        print(f"ok - {ok_msg}")
        passed += 1
    else:
        print(f"not ok - {fail_msg or ok_msg}")
        failed += 1


def is_pipe_row(line: str) -> bool:
    s = line.strip()
    return s.startswith("|") and s.endswith("|") and s.count("|") >= 2


def is_sep_row(line: str) -> bool:
    if not is_pipe_row(line):
        return False
    cells = line.strip().strip("|").split("|")
    return len(cells) > 0 and all(SEP_CELL_RE.match(c) for c in cells)


def parse_cells(line: str) -> list[str]:
    return [c.strip().strip("`") for c in line.strip().strip("|").split("|")]


def validate_registry(registry_path: pathlib.Path, skills_root: pathlib.Path) -> tuple[list[str], list[str]]:
    dangling: list[str] = []
    valid_rows: list[tuple[list[str], int | None]] = []
    blocks: list[list[tuple[int, str]]] = []
    current: list[tuple[int, str]] = []
    in_fence = False

    for idx, line in enumerate(registry_path.read_text(encoding="utf-8").splitlines(), 1):
        if FENCE_RE.match(line):
            in_fence = not in_fence
            if current:
                blocks.append(current)
                current = []
            continue
        if not in_fence and is_pipe_row(line):
            current.append((idx, line))
        elif current:
            blocks.append(current)
            current = []
    if current:
        blocks.append(current)

    for block in blocks:
        if len(block) < 2 or is_sep_row(block[0][1]) or not is_sep_row(block[1][1]):
            dangling.extend(f"line {ln}: dangling table row: {txt.strip()}" for ln, txt in block)
            continue
        header = [c.lower() for c in parse_cells(block[0][1])]
        layer_idx = header.index("layer") if "layer" in header else None
        for ln, txt in block[2:]:
            if is_sep_row(txt):
                dangling.append(f"line {ln}: unexpected separator row: {txt.strip()}")
                continue
            valid_rows.append((parse_cells(txt), layer_idx))

    missing: list[str] = []
    skill_count = 0
    for layer in ("core", "eshu"):
        layer_dir = skills_root / layer
        if not layer_dir.is_dir():
            continue
        for skill_md in sorted(layer_dir.glob("*/SKILL.md")):
            skill_count += 1
            name = skill_md.parent.name
            found = any(
                name in cells and (layer_idx is None or (layer_idx < len(cells) and cells[layer_idx] == layer))
                for cells, layer_idx in valid_rows
            )
            if not found:
                missing.append(f"{layer}/{name}")
    if skill_count == 0:
        missing.append("<no skills discovered under skills/core/* or skills/eshu/*>")
    return dangling, missing, skill_count


registry = root / "skills" / "registry.md"
skills_root = root / "skills"
repo_dangling, repo_missing, skill_count = validate_registry(registry, skills_root)

report(
    not repo_dangling,
    "skills/registry.md has no dangling Markdown table rows",
    "skills/registry.md dangling rows:\n" + "\n".join(repo_dangling),
)
report(
    skill_count > 0 and not repo_missing,
    f"all {skill_count} skills under skills/core/* and skills/eshu/* appear in valid registry table",
    "skills missing from valid registry table: " + ", ".join(repo_missing),
)

with tempfile.TemporaryDirectory() as td:
    tmp = pathlib.Path(td)
    tmp_skills = tmp / "skills"
    for layer in ("core", "eshu"):
        for skill_md in (skills_root / layer).glob("*/SKILL.md"):
            dest = tmp_skills / layer / skill_md.parent.name / "SKILL.md"
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_text("---\nname: stub\n---\n", encoding="utf-8")
    (tmp_skills / "core" / "debug-first").mkdir(parents=True, exist_ok=True)
    (tmp_skills / "core" / "debug-first" / "SKILL.md").write_text("---\nname: debug-first\n---\n", encoding="utf-8")

    orig_text = registry.read_text(encoding="utf-8")
    bad_reg = tmp / "registry-dangling.md"
    bad_reg.write_text(orig_text.rstrip("\n") + "\n\n| — | debug-first | core | added |\n", encoding="utf-8")
    d_err, m_err, _ = validate_registry(bad_reg, tmp_skills)
    report(
        bool(d_err) and "core/debug-first" in m_err,
        "RED: dangling row appended below prose paragraph is caught",
        f"RED: expected dangling + missing error, got dangling={d_err} missing={m_err}",
    )

    empty_skills = tmp / "empty-skills"
    empty_skills.mkdir()
    _, m_empty, c_empty = validate_registry(registry, empty_skills)
    report(
        c_empty == 0 and bool(m_empty),
        "RED: zero discovered skills fails instead of passing vacuously",
        f"RED: expected zero-skill error, got count={c_empty} missing={m_empty}",
    )

    anchor = "| — | show-me-your-work | core | added |"
    good_reg = tmp / "registry-valid.md"
    good_reg.write_text(
        orig_text.replace(anchor, anchor + "\n| — | debug-first | core | added |", 1),
        encoding="utf-8",
    )
    d_ok, m_ok, c_ok = validate_registry(good_reg, tmp_skills)
    report(
        d_ok == [] and m_ok == [] and c_ok > 0,
        "GREEN: row inserted inside contiguous Markdown table passes",
        f"GREEN: expected clean pass, got dangling={d_ok} missing={m_ok} count={c_ok}",
    )

print(f"\nregistry-sync: {passed} passed, {failed} failed")
sys.exit(0 if failed == 0 else 1)
EOF
