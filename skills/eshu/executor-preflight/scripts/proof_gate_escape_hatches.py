#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# proof_gate_escape_hatches.py - exact-only 1-to-1 multiset carried-line Go
# escape-hatch checker for proof_gate.py. A removed (-) escape-hatch line can
# cancel an added (+) escape-hatch line of the same kind only when their
# stripped line text (line.strip()) is byte-for-byte identical.

import os
import re
import sys

sys.dont_write_bytecode = True
_SCRIPT_DIR = os.path.dirname(os.path.realpath(__file__))
if _SCRIPT_DIR not in sys.path:
    sys.path.insert(0, _SCRIPT_DIR)

import proof_gate_parity as gate_parity  # noqa: E402

RE_STRING_LIT = re.compile(r'"(?:\\.|[^"\\])*"|`[^`]*`|\'(?:\\.|[^\'\\])*\'')
RE_T_SKIP = re.compile(r"\bt\.Skipf?\s*\(")
RE_TIME_SLEEP = re.compile(r"\btime\.Sleep\s*\(")
RE_NOLINT = re.compile(r"//\s*nolint\b")
RE_NOSEC = re.compile(r"(?://|/\*)\s*#nosec\b")


def _split_lf(text):
    lines = text.split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    return [ln[:-1] if ln.endswith("\r") else ln for ln in lines]


def _non_skip_kinds(no_str, code_only):
    kinds = []
    if RE_TIME_SLEEP.search(code_only):
        kinds.append("time.Sleep(")
    if RE_NOLINT.search(no_str):
        kinds.append("//nolint")
    if RE_NOSEC.search(no_str):
        kinds.append("#nosec")
    return kinds


def check_escape_hatches_from_diff(file_diffs, repo_dir=None, read_head_fn=None):
    removed_counts, added, head_cache = {}, [], {}
    for rel, fdiff in file_diffs.items():
        low = rel.lower()
        if not low.endswith(".go") or "testdata/" in low or low.startswith("testdata/"):
            continue
        cur_line = 0
        for raw in _split_lf(fdiff):
            if raw.startswith("@@ "):
                m = re.search(r"\+(\d+)", raw)
                cur_line = int(m.group(1)) if m else 0
                continue
            if raw.startswith(("---", "+++")):
                continue
            if raw.startswith(" "):
                cur_line += 1
                continue
            if raw.startswith("-"):
                line, exact = raw[1:], raw[1:].strip()
                no_comment = gate_parity.strip_go_line_comments(line)
                no_str = RE_STRING_LIT.sub('""', line)
                code_only = RE_STRING_LIT.sub('""', no_comment)
                if RE_T_SKIP.search(code_only):
                    removed_counts[("t.Skip(", exact)] = removed_counts.get(("t.Skip(", exact), 0) + 1
                for kind in _non_skip_kinds(no_str, code_only):
                    removed_counts[(kind, exact)] = removed_counts.get((kind, exact), 0) + 1
                continue
            if not raw.startswith("+"):
                continue
            line, lineno, exact = raw[1:], cur_line, raw[1:].strip()
            cur_line += 1
            no_comment = gate_parity.strip_go_line_comments(line)
            no_str = RE_STRING_LIT.sub('""', line)
            code_only = RE_STRING_LIT.sub('""', no_comment)
            if RE_T_SKIP.search(line):
                if rel not in head_cache:
                    raw_head = read_head_fn(repo_dir, rel) if (repo_dir and read_head_fn) else None
                    head_cache[rel] = _split_lf(raw_head) if raw_head is not None else None
                if gate_parity.line_has_unwaived_t_skip(line, rel, lineno, head_cache[rel]):
                    added.append((rel, lineno, "t.Skip(", exact))
            for kind in _non_skip_kinds(no_str, code_only):
                added.append((rel, lineno, kind, exact))

    by_loc, has_nosec = {}, False
    for rel, lineno, kind, exact in added:
        rem = removed_counts.get((kind, exact), 0)
        if rem > 0:
            removed_counts[(kind, exact)] = rem - 1
            continue
        by_loc.setdefault((rel, lineno), []).append(kind)
        if kind == "#nosec":
            has_nosec = True

    if by_loc:
        hits = [f"{rel}:{lineno}: added {', '.join(found)}" for (rel, lineno), found in by_loc.items()]
        bad_files = sorted({rel for rel, _ in by_loc})
        reread = [".agents/skills/golang-engineering/SKILL.md"]
        if has_nosec:
            reread.append(".agents/skills/security-scan-gates/SKILL.md")
        return {
            "name": "added-escape-hatches",
            "status": "FAIL",
            "detail": "; ".join(hits[:5]) + (f" (+{len(hits) - 5} more)" if len(hits) > 5 else ""),
            "files": bad_files,
            "reread": reread,
        }
    return {"name": "added-escape-hatches", "status": "PASS", "detail": "no added Go escape hatches"}
