#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# proof_gate_dsn_guard.py - strict Go ESHU_*_DSN t.Skip guard analyzer for
# proof_gate.py. Strips file-wide Go comments and raw backtick strings before
# checking enclosing `if` guards and requires a positive emptiness check on the
# exact referenced ESHU_*_DSN variable with no != inversion or unconditional ||.

import re

RE_GO_DQ = re.compile(r'"(?:\\[^\n]|[^"\\\n])*"')
RE_GO_SQ = re.compile(r"'(?:\\[^\n]|[^'\\\n])*'")

# Strict _DSN boundary: ESHU_POSTGRES_DSN, ESHU_POSTGRES_TEST_DSN, ESHU_DSN (not ESHU_INVENTEDDSN).
RE_DSN_SKIP_CALL = re.compile(
    r'^t\.Skipf?\(\s*["`](?:[^"`]*\b(?i:set|requires?)\s+[^"`]*\b(ESHU_(?:[A-Z0-9]+_)*DSN)\b'
    r'|[^"`]*\b(ESHU_(?:[A-Z0-9]+_)*DSN)\b[^"`]*\b(?i:is\s+not\s+set|not\s+set|unset|empty|skipping)\b)[^"`]*["`]\s*\)$'
)
RE_T_SKIP_START = re.compile(r"\bt\.Skipf?\s*\(")
RE_IF_HEADER = re.compile(r"^\s*if\b")
RE_FUNC_HEADER = re.compile(r"^\s*func\b")
RE_ASSIGN_STMT = re.compile(
    r"^\s*(?:var\s+)?([A-Za-z_][A-Za-z0-9_]*(?:\s*,\s*[A-Za-z_][A-Za-z0-9_]*)?)\s*(?:[A-Za-z0-9_.*\[\]]+\s+)?(:?=)\s*(.+?)\s*$"
)


def strip_go_line_comments(line):
    """Strip // and /* ... */ comments outside Go string/rune literals preserving offsets."""
    out, i, n = [], 0, len(line)
    while i < n:
        ch = line[i]
        if ch in ('"', "'"):
            m = (RE_GO_DQ if ch == '"' else RE_GO_SQ).match(line, i)
            if not m:
                out.append(line[i:])
                break
            out.append(m.group(0))
            i = m.end()
        elif ch == "`":
            end = line.find("`", i + 1)
            if end == -1:
                out.append(line[i:])
                break
            out.append(line[i : end + 1])
            i = end + 1
        elif line.startswith("//", i):
            break
        elif line.startswith("/*", i):
            end = line.find("*/", i + 2)
            if end == -1:
                break
            out.append(" " * (end + 2 - i))
            i = end + 2
        else:
            out.append(ch)
            i += 1
    return "".join(out)


def _strip_go_comments_and_raw_strings(src):
    """Blank // comments, /* ... */ block comments, and non-empty `...` raw strings preserving offsets/newlines."""
    out, i, n = [], 0, len(src)
    while i < n:
        ch = src[i]
        if ch in ('"', "'"):
            m = (RE_GO_DQ if ch == '"' else RE_GO_SQ).match(src, i)
            if not m:
                out.append(ch)
                i += 1
            else:
                out.append(m.group(0))
                i = m.end()
        elif ch == "`":
            end = src.find("`", i + 1)
            if end == -1:
                out.extend("\n" if c == "\n" else " " for c in src[i:])
                break
            if end == i + 1:
                out.append("``")
            else:
                out.extend("\n" if c == "\n" else " " for c in src[i : end + 1])
            i = end + 1
        elif src.startswith("//", i):
            j = src.find("\n", i + 2)
            end = n if j == -1 else j
            out.append(" " * (end - i))
            i = end
        elif src.startswith("/*", i):
            end = src.find("*/", i + 2)
            stop = n if end == -1 else end + 2
            out.extend("\n" if c == "\n" else " " for c in src[i:stop])
            i = stop
        else:
            out.append(ch)
            i += 1
    return "".join(out)


def _extract_t_skip_calls(code_line):
    """Extract every t.Skip(...) / t.Skipf(...) call outside string literals on code_line."""
    calls, i, n = [], 0, len(code_line)
    while i < n:
        ch = code_line[i]
        if ch in ('"', "'"):
            m = (RE_GO_DQ if ch == '"' else RE_GO_SQ).match(code_line, i)
            i = m.end() if m else n
            continue
        if ch == "`":
            end = code_line.find("`", i + 1)
            i = end + 1 if end != -1 else n
            continue
        m = RE_T_SKIP_START.match(code_line, i)
        if m and (i == 0 or not (code_line[i - 1].isalnum() or code_line[i - 1] == "_")):
            j = m.end()
            depth = 1
            while j < n and depth > 0:
                cj = code_line[j]
                if cj in ('"', "'"):
                    sm = (RE_GO_DQ if cj == '"' else RE_GO_SQ).match(code_line, j)
                    j = sm.end() if sm else n
                    continue
                if cj == "`":
                    end = code_line.find("`", j + 1)
                    j = end + 1 if end != -1 else n
                    continue
                if cj == "(":
                    depth += 1
                elif cj == ")":
                    depth -= 1
                j += 1
            calls.append((m.start(), code_line[m.start() : j]))
            i = j
            continue
        i += 1
    return calls


def _split_top_level(expr, sep):
    parts, start, i, n, depth, slen = [], 0, 0, len(expr), 0, len(sep)
    while i < n:
        ch = expr[i]
        if ch in ('"', "'"):
            m = (RE_GO_DQ if ch == '"' else RE_GO_SQ).match(expr, i)
            i = m.end() if m else i + 1
            continue
        if depth == 0 and expr.startswith(sep, i):
            parts.append(expr[start:i])
            i += slen
            start = i
            continue
        if ch in "([{":
            depth += 1
        elif ch in ")]}":
            depth = max(0, depth - 1)
        i += 1
    parts.append(expr[start:])
    return parts


def _unwrap_outer_parens(expr):
    s = expr.strip()
    while len(s) >= 2 and s[0] == "(" and s[-1] == ")":
        depth, i, n, wraps = 0, 0, len(s), True
        while i < n:
            ch = s[i]
            if ch in ('"', "'"):
                m = (RE_GO_DQ if ch == '"' else RE_GO_SQ).match(s, i)
                i = m.end() if m else i + 1
                continue
            if ch == "(":
                depth += 1
            elif ch == ")":
                depth -= 1
                if depth == 0 and i < n - 1:
                    wraps = False
                    break
            i += 1
        if not wraps or depth != 0:
            break
        s = s[1:-1].strip()
    return s


def _update_dsn_vars(stmt, dsn_var, val_vars, ok_vars):
    m = RE_ASSIGN_STMT.match(stmt)
    if not m:
        return
    lhs = [tok.strip() for tok in m.group(1).split(",")]
    rhs = m.group(3).strip()
    prev_vals = set(val_vars)
    for name in lhs:
        val_vars.discard(name)
        ok_vars.discard(name)
    de = re.escape(dsn_var)
    if re.fullmatch(rf'os\.LookupEnv\(\s*"{de}"\s*\)', rhs):
        if len(lhs) == 2:
            if lhs[0] != "_":
                val_vars.add(lhs[0])
            if lhs[1] != "_":
                ok_vars.add(lhs[1])
        return
    if re.fullmatch(rf'os\.Getenv\(\s*"{de}"\s*\)|strings\.TrimSpace\(\s*os\.Getenv\(\s*"{de}"\s*\)\s*\)', rhs):
        if len(lhs) == 1 and lhs[0] != "_":
            val_vars.add(lhs[0])
        return
    tm = re.fullmatch(r"strings\.TrimSpace\(\s*([A-Za-z_][A-Za-z0-9_]*)\s*\)", rhs)
    if tm and tm.group(1) in prev_vals and len(lhs) == 1 and lhs[0] != "_":
        val_vars.add(lhs[0])


def _cond_implies_dsn_empty(cond, dsn_var, val_vars, ok_vars):
    s = _unwrap_outer_parens(cond)
    if not s:
        return False
    or_parts = _split_top_level(s, "||")
    if len(or_parts) > 1:
        return all(_cond_implies_dsn_empty(p, dsn_var, val_vars, ok_vars) for p in or_parts)
    and_parts = _split_top_level(s, "&&")
    if len(and_parts) > 1:
        return any(_cond_implies_dsn_empty(p, dsn_var, val_vars, ok_vars) for p in and_parts)
    de = re.escape(dsn_var)
    raw_env = rf'os\.Getenv\(\s*"{de}"\s*\)'
    exprs = [raw_env, rf"strings\.TrimSpace\(\s*{raw_env}\s*\)"]
    for v in sorted(val_vars):
        ve = re.escape(v)
        exprs.extend((ve, rf"strings\.TrimSpace\(\s*{ve}\s*\)"))
    vp = "(?:" + "|".join(exprs) + ")"
    if re.fullmatch(
        rf'(?:{vp}\s*==\s*(?:""|``)|(?:""|``)\s*==\s*{vp}|len\(\s*{vp}\s*\)\s*==\s*0|0\s*==\s*len\(\s*{vp}\s*\))',
        s,
    ):
        return True
    for ok in sorted(ok_vars):
        oe = re.escape(ok)
        if re.fullmatch(rf"(?:!\s*{oe}|{oe}\s*==\s*false|false\s*==\s*{oe}|{oe}\s*!=\s*true|true\s*!=\s*{oe})", s):
            return True
    return False


def _if_guards_dsn_var(if_line, prev_lines, dsn_var):
    m = RE_IF_HEADER.match(if_line)
    if not m:
        return False
    rest = if_line[m.end() :]
    brace_parts = _split_top_level(rest, "{")
    if len(brace_parts) < 2:
        return False
    header = brace_parts[0].strip()
    semi_parts = _split_top_level(header, ";")
    if len(semi_parts) > 2:
        return False
    val_vars, ok_vars = set(), set()
    for ln in prev_lines:
        _update_dsn_vars(ln, dsn_var, val_vars, ok_vars)
    if len(semi_parts) == 2:
        _update_dsn_vars(semi_parts[0], dsn_var, val_vars, ok_vars)
        cond = semi_parts[1].strip()
    else:
        cond = semi_parts[0].strip()
    return _cond_implies_dsn_empty(cond, dsn_var, val_vars, ok_vars)


def _collect_prev_lines(clean_lines, end_idx):
    prev = []
    for idx in range(end_idx - 1, max(-1, end_idx - 5), -1):
        ln = clean_lines[idx]
        if RE_FUNC_HEADER.match(ln):
            break
        prev.append(ln)
    prev.reverse()
    return prev


def _has_enclosing_dsn_if_guard(code_line, call_start, lineno, head_lines, dsn_var):
    clean_lines = _strip_go_comments_and_raw_strings("\n".join(head_lines)).split("\n") if head_lines else None
    cur_line = (
        clean_lines[lineno - 1]
        if (clean_lines and 1 <= lineno <= len(clean_lines))
        else _strip_go_comments_and_raw_strings(code_line)
    )
    prefix = cur_line[:call_start]
    if RE_IF_HEADER.match(prefix) and "{" in prefix:
        prev = _collect_prev_lines(clean_lines, lineno - 1) if clean_lines else []
        return _if_guards_dsn_var(prefix, prev, dsn_var)
    if not clean_lines or lineno <= 1 or lineno > len(clean_lines):
        return False
    depth, if_idx = 0, None
    for idx in range(lineno - 2, max(-1, lineno - 12), -1):
        stripped = clean_lines[idx]
        no_str = RE_GO_DQ.sub('""', RE_GO_SQ.sub("''", stripped))
        unmatched_open = False
        for ch in reversed(no_str):
            if ch == "}":
                depth += 1
            elif ch == "{":
                if depth == 0:
                    unmatched_open = True
                    break
                depth -= 1
        if unmatched_open:
            if RE_IF_HEADER.match(stripped):
                if_idx = idx
                break
            return False
        if depth == 0 and RE_FUNC_HEADER.match(stripped):
            return False
    if if_idx is None:
        return False
    return _if_guards_dsn_var(clean_lines[if_idx], _collect_prev_lines(clean_lines, if_idx), dsn_var)


def line_has_unwaived_t_skip(raw_line, rel, lineno, head_lines=None):
    """Return True if raw_line contains any t.Skip/t.Skipf call that is not a guarded ESHU_*_DSN skip."""
    code_line = strip_go_line_comments(raw_line)
    calls = _extract_t_skip_calls(code_line)
    if not calls:
        return False
    if not rel.lower().endswith("_test.go"):
        return True
    for call_start, call_text in calls:
        m = RE_DSN_SKIP_CALL.fullmatch(call_text.strip())
        if not m:
            return True
        dsn_var = m.group(1) or m.group(2)
        if not _has_enclosing_dsn_if_guard(code_line, call_start, lineno, head_lines, dsn_var):
            return True
    return False
