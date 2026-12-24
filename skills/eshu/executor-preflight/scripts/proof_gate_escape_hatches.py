#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# proof_gate_escape_hatches.py - carried-line-aware Go escape-hatch checker for
# proof_gate.py. Uses strict 1-to-1 multiset consumption across removed (-) and
# added (+) diff lines so moved/renamed lines carrying an existing escape hatch
# pass while any net-new escape hatch fails closed.

import os
import re
import sys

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


def _mask_go_line(line):
    """Return (no_str, code_only) preserving exact character offsets of line."""
    no_str, code_only = [], []
    i, n = 0, len(line)
    while i < n:
        ch = line[i]
        if ch in ('"', "'"):
            j = i + 1
            while j < n:
                if line[j] == "\\" and j + 1 < n:
                    j += 2
                    continue
                if line[j] == ch:
                    j += 1
                    break
                j += 1
            pad = " " * (j - i)
            no_str.append(pad)
            code_only.append(pad)
            i = j
        elif ch == "`":
            end = line.find("`", i + 1)
            if end == -1:
                no_str.append(ch)
                code_only.append(ch)
                i += 1
                continue
            j = end + 1
            pad = " " * (j - i)
            no_str.append(pad)
            code_only.append(pad)
            i = j
        elif line.startswith("//", i):
            no_str.append(line[i:])
            code_only.append(" " * (n - i))
            break
        elif line.startswith("/*", i):
            end = line.find("*/", i + 2)
            j = n if end == -1 else end + 2
            no_str.append(line[i:j])
            code_only.append(" " * (j - i))
            i = j
        else:
            no_str.append(ch)
            code_only.append(ch)
            i += 1
    return "".join(no_str), "".join(code_only)


def _extract_call_expr(line, start_idx):
    open_idx = line.find("(", start_idx)
    if open_idx == -1:
        return None
    depth, in_q, i, n = 0, "", open_idx, len(line)
    while i < n:
        ch = line[i]
        if in_q:
            if in_q in ('"', "'") and ch == "\\" and i + 1 < n:
                i += 2
                continue
            if ch == in_q:
                in_q = ""
        elif ch in ('"', "'", "`"):
            in_q = ch
        elif ch == "(":
            depth += 1
        elif ch == ")":
            depth -= 1
            if depth == 0:
                return line[start_idx : i + 1].strip()
        i += 1
    return None


def _extract_nosec_key(line, match):
    idx = line.find("#nosec", match.start())
    if idx == -1:
        return None
    tail = line[idx:].strip()
    rest = tail[len("#nosec") :].strip()
    if rest.endswith("*/"):
        rest = rest[:-2].strip()
    return tail if rest else None


def _extract_nolint_key(line, match):
    tail = line[match.start() :].strip()
    rest = line[match.end() :].strip()
    return tail if rest else None


# Directive-tail keys handle identifier export-casing renames on moved lines via
# strict 1-to-1 multiset consumption (t.Skip( stays exact-line-only, no laundering).
def _consume(pool, used_removed, key):
    bucket = pool.get(key)
    while bucket:
        ridx = bucket.pop()
        if not used_removed[ridx]:
            used_removed[ridx] = True
            return True
    return False


def check_escape_hatches_from_diff(file_diffs, repo_dir=None, read_head_fn=None):
    removed, added, head_cache = [], [], {}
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
            if raw.startswith("+++") or raw.startswith("---"):
                continue
            if raw.startswith(" "):
                cur_line += 1
                continue
            if raw.startswith("-"):
                line = raw[1:]
                exact = line.strip()
                no_str, code_only = _mask_go_line(line)
                m = RE_T_SKIP.search(code_only)
                if m:
                    removed.append(("t.Skip(", exact, None))
                m = RE_TIME_SLEEP.search(code_only)
                if m:
                    removed.append(("time.Sleep(", exact, _extract_call_expr(line, m.start())))
                m = RE_NOLINT.search(no_str)
                if m:
                    removed.append(("//nolint", exact, _extract_nolint_key(line, m)))
                m = RE_NOSEC.search(no_str)
                if m:
                    removed.append(("#nosec", exact, _extract_nosec_key(line, m)))
                continue
            if not raw.startswith("+"):
                continue
            line, lineno = raw[1:], cur_line
            cur_line += 1
            exact = line.strip()
            no_str, code_only = _mask_go_line(line)
            m = RE_T_SKIP.search(line)
            if m:
                if rel not in head_cache:
                    raw_head = read_head_fn(repo_dir, rel) if (repo_dir and read_head_fn) else None
                    head_cache[rel] = _split_lf(raw_head) if raw_head is not None else None
                if gate_parity.line_has_unwaived_t_skip(line, rel, lineno, head_cache[rel]):
                    added.append((rel, lineno, "t.Skip(", exact, None))
            m = RE_TIME_SLEEP.search(code_only)
            if m:
                added.append((rel, lineno, "time.Sleep(", exact, _extract_call_expr(line, m.start())))
            m = RE_NOLINT.search(no_str)
            if m:
                added.append((rel, lineno, "//nolint", exact, _extract_nolint_key(line, m)))
            m = RE_NOSEC.search(no_str)
            if m:
                added.append((rel, lineno, "#nosec", exact, _extract_nosec_key(line, m)))

    used_removed = [False] * len(removed)
    by_exact, by_dir = {}, {}
    for idx, (kind, exact, dir_key) in enumerate(removed):
        by_exact.setdefault((kind, exact), []).append(idx)
        if dir_key is not None:
            by_dir.setdefault((kind, dir_key), []).append(idx)

    matched_added = [False] * len(added)
    for aidx, (_rel, _lineno, kind, exact, _dir_key) in enumerate(added):
        if _consume(by_exact, used_removed, (kind, exact)):
            matched_added[aidx] = True
    for aidx, (_rel, _lineno, kind, _exact, dir_key) in enumerate(added):
        if matched_added[aidx] or dir_key is None:
            continue
        if _consume(by_dir, used_removed, (kind, dir_key)):
            matched_added[aidx] = True

    by_loc, has_nosec = {}, False
    for aidx, (rel, lineno, kind, _exact, _dir_key) in enumerate(added):
        if matched_added[aidx]:
            continue
        by_loc.setdefault((rel, lineno), []).append(kind)
        if kind == "#nosec":
            has_nosec = True

    hits, bad_files = [], set()
    for (rel, lineno), found in by_loc.items():
        bad_files.add(rel)
        hits.append(f"{rel}:{lineno}: added {', '.join(found)}")

    if hits:
        reread = [".agents/skills/golang-engineering/SKILL.md"]
        if has_nosec:
            reread.append(".agents/skills/security-scan-gates/SKILL.md")
        return {
            "name": "added-escape-hatches",
            "status": "FAIL",
            "detail": "; ".join(hits[:5]) + (f" (+{len(hits) - 5} more)" if len(hits) > 5 else ""),
            "files": sorted(bad_files),
            "reread": reread,
        }
    return {"name": "added-escape-hatches", "status": "PASS", "detail": "no added Go escape hatches"}
