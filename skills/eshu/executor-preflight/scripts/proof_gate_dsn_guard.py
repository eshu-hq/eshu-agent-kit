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
_ID = r"[A-Za-z_][A-Za-z0-9_]*"
_IDL = rf"({_ID}(?:\s*,\s*{_ID})*)"

# Strict _DSN boundary: ESHU_POSTGRES_DSN, ESHU_POSTGRES_TEST_DSN, ESHU_DSN (not ESHU_INVENTEDDSN).
RE_DSN_SKIP_CALL = re.compile(
    r'^t\.Skipf?\(\s*["`](?:[^"`]*\b(?i:set|requires?)\s+[^"`]*\b(ESHU_(?:[A-Z0-9]+_)*DSN)\b'
    r'|[^"`]*\b(ESHU_(?:[A-Z0-9]+_)*DSN)\b[^"`]*\b(?i:is\s+not\s+set|not\s+set|unset|empty|skipping)\b)[^"`]*["`]\s*\)$'
)
RE_T_SKIP_START = re.compile(r"\bt\.Skipf?\s*\(")
RE_IF_HEADER = re.compile(r"^\s*if\b")
RE_FUNC_HEADER = re.compile(r"^\s*func\b")
RE_TOP_FUNC = re.compile(r"^func\b")
RE_CONST_DECL = re.compile(rf"^\s*const\s+{_IDL}(?:\s*=|\s+\S)")
RE_ASSIGN_STMT = re.compile(rf"^\s*(?:var\s+{_IDL}\s*(?:[A-Za-z0-9_.*\[\]]+\s+)?=|{_IDL}\s*(:?=))(?!=)\s*(.+?)\s*$")
RE_VAR_DECL = re.compile(rf"^\s*var\s+{_IDL}\s+\S")
RE_DECL_BLOCK_START = re.compile(r"^\s*(var|const)\s*\(")
RE_VAR_SPEC = re.compile(rf"^\s*{_IDL}\s+\S")
RE_CONST_SPEC = re.compile(rf"^\s*{_IDL}(?:\s*=|\s+\S|\s*$)")
RE_CLEARENV_CALL = re.compile(r"\bClearenv\s*\(")
RE_ENV_MUT_CALL = re.compile(r"\b(?:Unsetenv|Setenv)\s*\(")
RE_ADDR_OF = re.compile(rf"(?<![&A-Za-z0-9_)\]])&\s*\(*\s*({_ID})\b")
RE_CASE_START = re.compile(r"^\s*case\b")
RE_DEFAULT_START = re.compile(r"^\s*default\s*:")
RE_STMT_LABELS = re.compile(rf"^(?:\s*{_ID}\s*:(?!=)\s*)+")
RE_CTRL_PREFIX = re.compile(r"^\s*(?:(?:\}\s*else\s+)?if|for|switch)\s+")


def _skip_go_quote(text, i):
    if text[i] == "`":
        end = text.find("`", i + 1)
        return end + 1 if end != -1 else len(text)
    m = (RE_GO_DQ if text[i] == '"' else RE_GO_SQ).match(text, i)
    return m.end() if m else len(text)


def _blank_quotes(text):
    return RE_GO_DQ.sub('""', RE_GO_SQ.sub("''", text))


def _ident_boundary(text, i):
    return i == 0 or not (text[i - 1].isalnum() or text[i - 1] == "_")


def strip_go_line_comments(line):
    """Strip // and /* ... */ comments outside Go string/rune literals preserving offsets."""
    out, i, n = [], 0, len(line)
    while i < n:
        ch = line[i]
        if ch in ('"', "'", "`"):
            end = _skip_go_quote(line, i)
            out.append(line[i:end])
            i = end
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
            out.append(m.group(0) if m else ch)
            i = m.end() if m else i + 1
        elif ch == "`":
            end = src.find("`", i + 1)
            stop = n if end == -1 else end + 1
            out.append("``") if end == i + 1 else out.extend("\n" if c == "\n" else " " for c in src[i:stop])
            i = stop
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


def _extract_t_skip_calls(code_line, orig_line=None):
    """Extract every t.Skip(...) / t.Skipf(...) call outside string literals on stripped code_line."""
    src_line = orig_line if orig_line is not None and len(orig_line) == len(code_line) else code_line
    calls, i, n = [], 0, len(code_line)
    while i < n:
        ch = code_line[i]
        if ch in ('"', "'", "`"):
            i = _skip_go_quote(code_line, i)
            continue
        m = RE_T_SKIP_START.match(code_line, i)
        if m and _ident_boundary(code_line, i):
            j, depth = m.end(), 1
            while j < n and depth > 0:
                cj = code_line[j]
                if cj in ('"', "'", "`"):
                    j = _skip_go_quote(code_line, j)
                    continue
                depth += 1 if cj == "(" else (-1 if cj == ")" else 0)
                j += 1
            calls.append((m.start(), src_line[m.start() : j]))
            i = j
            continue
        i += 1
    return calls


def _split_top_level(expr, sep):
    parts, start, i, n, depth, slen = [], 0, 0, len(expr), 0, len(sep)
    while i < n:
        ch = expr[i]
        if ch in ('"', "'"):
            i = _skip_go_quote(expr, i)
            continue
        if depth == 0 and expr.startswith(sep, i):
            parts.append(expr[start:i])
            i += slen
            start = i
            continue
        depth += 1 if ch in "([{" else (-1 if ch in ")]}" and depth > 0 else 0)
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
                i = _skip_go_quote(s, i)
                continue
            depth += 1 if ch == "(" else (-1 if ch == ")" else 0)
            if ch == ")" and depth == 0 and i < n - 1:
                wraps = False
                break
            i += 1
        if not wraps or depth != 0:
            break
        s = s[1:-1].strip()
    return s


def _stmt_mutates_dsn_env(stmt, dsn_var):
    """Return True if stmt calls Clearenv or mutates dsn_var (or an unknown key) via Setenv/Unsetenv."""
    i, n = 0, len(stmt)
    while i < n:
        if stmt[i] in ('"', "'"):
            i = _skip_go_quote(stmt, i)
            continue
        if RE_CLEARENV_CALL.match(stmt, i) and _ident_boundary(stmt, i):
            return True
        m = RE_ENV_MUT_CALL.match(stmt, i)
        if m and _ident_boundary(stmt, i):
            rest = stmt[m.end() :].lstrip()
            dm = RE_GO_DQ.match(rest)
            if not dm:
                return True
            key, after = dm.group(0)[1:-1], rest[dm.end() :].lstrip()
            if "\\" in key or not after or after[0] not in (",", ")") or key == dsn_var:
                return True
            i = m.end() + (len(stmt[m.end() :]) - len(rest)) + dm.end()
            continue
        i += 1
    return False


def _clear_names(names_csv, val_vars, ok_vars):
    for name in (tok.strip() for tok in names_csv.split(",")):
        val_vars.discard(name)
        ok_vars.discard(name)


def _extract_brace_bodies(stmt):
    """Return list of (inner_text, is_closed) for top-level `{ ... }` spans outside quotes."""
    bodies, i, n = [], 0, len(stmt)
    while i < n:
        if stmt[i] in ('"', "'"):
            i = _skip_go_quote(stmt, i)
            continue
        if stmt[i] == "{":
            start, depth, j = i + 1, 1, i + 1
            while j < n and depth > 0:
                if stmt[j] in ('"', "'"):
                    j = _skip_go_quote(stmt, j)
                    continue
                depth += 1 if stmt[j] == "{" else (-1 if stmt[j] == "}" else 0)
                j += 1
            bodies.append((stmt[start : j - 1], True) if depth == 0 else (stmt[start:j], False))
            i = j
            continue
        i += 1
    return bodies


def _scan_decl_block(text, start_depth):
    """Scan var/const (...) segment tracking paren depth; return (specs_at_depth1, close_idx, new_depth)."""
    specs, seg_start, seg_depth, depth, i, n = [], 0, start_depth, start_depth, 0, len(text)
    while i < n:
        ch = text[i]
        if ch in ('"', "'", "`"):
            i = _skip_go_quote(text, i)
            continue
        if ch == "(":
            depth += 1
        elif ch == ")":
            depth -= 1
            if depth == 0:
                if seg_depth == 1 and text[seg_start:i].strip():
                    specs.append(text[seg_start:i].strip())
                return specs, i, 0
        elif ch == ";" and depth == 1:
            if seg_depth == 1 and text[seg_start:i].strip():
                specs.append(text[seg_start:i].strip())
            seg_start, seg_depth = i + 1, 1
        i += 1
    if seg_depth == 1 and text[seg_start:n].strip():
        specs.append(text[seg_start:n].strip())
    return specs, -1, depth


def _update_dsn_vars(stmt, dsn_var, val_vars, ok_vars, addr_taken=None, allow_bind=True):
    tainted = addr_taken or set()
    cm = RE_CONST_DECL.match(stmt)
    if cm:
        return _clear_names(cm.group(1), val_vars, ok_vars)
    m = RE_ASSIGN_STMT.match(stmt)
    if not m:
        vm = RE_VAR_DECL.match(stmt)
        if vm:
            return _clear_names(vm.group(1), val_vars, ok_vars)
        pm = RE_CTRL_PREFIX.match(stmt)
        if pm:
            _update_dsn_vars(stmt[pm.end() :], dsn_var, val_vars, ok_vars, addr_taken, False)
        return
    lhs = [tok.strip() for tok in (m.group(1) or m.group(2)).split(",")]
    rhs, prev_vals = m.group(4).strip(), set(val_vars)
    _clear_names(",".join(lhs), val_vars, ok_vars)
    if not allow_bind:
        return
    def _add(name, dst):
        if name != "_" and name not in tainted:
            dst.add(name)

    de = re.escape(dsn_var)
    tm = re.fullmatch(rf"strings\.TrimSpace\(\s*({_ID})\s*\)", rhs)
    if re.fullmatch(rf'os\.LookupEnv\(\s*"{de}"\s*\)', rhs) and len(lhs) == 2:
        _add(lhs[0], val_vars)
        _add(lhs[1], ok_vars)
    elif len(lhs) == 1 and (
        re.fullmatch(rf'os\.Getenv\(\s*"{de}"\s*\)|strings\.TrimSpace\(\s*os\.Getenv\(\s*"{de}"\s*\)\s*\)', rhs)
        or (tm and tm.group(1) in prev_vals)
    ):
        _add(lhs[0], val_vars)


def _process_decl_spec(kind, spec, dsn_var, val_vars, ok_vars, addr_taken, allow_bind):
    if kind != "const" and "=" in spec and not spec.startswith("var "):
        _update_dsn_vars("var " + spec, dsn_var, val_vars, ok_vars, addr_taken, allow_bind)
    else:
        dm = (RE_CONST_SPEC if kind == "const" else RE_VAR_SPEC).match(spec)
        if dm:
            _clear_names(dm.group(1), val_vars, ok_vars)
    _process_brace_bodies(spec, dsn_var, val_vars, ok_vars, addr_taken, [None, 0])


def _split_case_clause(stmt):
    """If stmt starts with `case ...:` or `default:`, return (header_expr, body_stmt); else None."""
    dm = RE_DEFAULT_START.match(stmt)
    if dm:
        return "", stmt[dm.end() :].strip()
    cm = RE_CASE_START.match(stmt)
    if not cm:
        return None
    i, n, depth = cm.end(), len(stmt), 0
    while i < n:
        ch = stmt[i]
        if ch in ('"', "'", "`"):
            i = _skip_go_quote(stmt, i)
            continue
        if ch == ":" and depth == 0:
            if i + 1 < n and stmt[i + 1] == "=":
                i += 2
                continue
            return stmt[cm.end() : i].strip(), stmt[i + 1 :].strip()
        depth += 1 if ch in "([{" else (-1 if ch in ")]}" and depth > 0 else 0)
        i += 1
    return None


def _process_brace_bodies(stmt, dsn_var, val_vars, ok_vars, addr_taken, block_state):
    for body, is_closed in _extract_brace_bodies(stmt):
        sub_state = [None, 0] if is_closed else block_state
        for sub in _split_top_level(body, ";"):
            if sub.strip():
                _process_stmt(sub.strip(), dsn_var, val_vars, ok_vars, addr_taken, False, sub_state)


def _process_stmt(stmt, dsn_var, val_vars, ok_vars, addr_taken, allow_bind, block_state):
    if block_state[0] is not None:
        kind, (specs, close_idx, new_depth) = block_state[0], _scan_decl_block(stmt, block_state[1])
        for spec in specs:
            _process_decl_spec(kind, spec, dsn_var, val_vars, ok_vars, addr_taken, allow_bind)
        if close_idx == -1:
            block_state[1] = new_depth
            return
        block_state[0], block_state[1] = None, 0
        tail = stmt[close_idx + 1 :].strip().lstrip(";").strip()
        for sub in _split_top_level(tail, ";") if tail else ():
            if sub.strip():
                _process_stmt(sub.strip(), dsn_var, val_vars, ok_vars, addr_taken, allow_bind, block_state)
        return
    case_parts = _split_case_clause(stmt)
    if case_parts is not None:
        for part in case_parts:
            if part:
                _process_stmt(part, dsn_var, val_vars, ok_vars, addr_taken, False, block_state)
        return
    stmt = RE_STMT_LABELS.sub("", stmt, count=1)
    if not stmt:
        return
    dm = RE_DECL_BLOCK_START.match(stmt)
    if dm:
        block_state[0], block_state[1] = dm.group(1), 1
        _process_stmt(stmt[dm.end() :], dsn_var, val_vars, ok_vars, addr_taken, allow_bind, block_state)
        return
    _update_dsn_vars(stmt, dsn_var, val_vars, ok_vars, addr_taken, allow_bind)
    _process_brace_bodies(stmt, dsn_var, val_vars, ok_vars, addr_taken, block_state)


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
    exprs = [raw_env, rf"strings\.TrimSpace\(\s*{raw_env}\s*\)"] + [
        p for v in sorted(val_vars) for p in (re.escape(v), rf"strings\.TrimSpace\(\s*{re.escape(v)}\s*\)")
    ]
    vp = "(?:" + "|".join(exprs) + ")"
    if re.fullmatch(
        rf'(?:{vp}\s*==\s*(?:""|``)|(?:""|``)\s*==\s*{vp}|len\(\s*{vp}\s*\)\s*==\s*0|0\s*==\s*len\(\s*{vp}\s*\))', s
    ):
        return True
    return any(
        re.fullmatch(rf"(?:!\s*{oe}|{oe}\s*==\s*false|false\s*==\s*{oe}|{oe}\s*!=\s*true|true\s*!=\s*{oe})", s)
        for oe in (re.escape(ok) for ok in sorted(ok_vars))
    )


def _if_guards_dsn_var(if_line, prev_entries, dsn_var):
    m = RE_IF_HEADER.match(if_line)
    brace_parts = _split_top_level(if_line[m.end() :], "{") if m else ()
    semi_parts = _split_top_level(brace_parts[0].strip(), ";") if len(brace_parts) >= 2 else ()
    if not semi_parts or len(semi_parts) > 2:
        return False
    init_stmt = semi_parts[0] if len(semi_parts) == 2 else ""
    cond = semi_parts[-1].strip()
    all_stmts = [ln for ln, _ in prev_entries] + ([init_stmt] if init_stmt else []) + [cond]
    if _stmt_mutates_dsn_env("\n".join(all_stmts), dsn_var):
        return False
    addr_taken = {name for s in all_stmts for name in RE_ADDR_OF.findall(_blank_quotes(s))}
    val_vars, ok_vars, block_state = set(), set(), [None, 0]
    for ln, allow_bind in prev_entries:
        for part in _split_top_level(ln, ";"):
            if part.strip():
                _process_stmt(part.strip(), dsn_var, val_vars, ok_vars, addr_taken, allow_bind, block_state)
    if init_stmt:
        _process_stmt(init_stmt.strip(), dsn_var, val_vars, ok_vars, addr_taken, True, [None, 0])
    _process_brace_bodies(cond, dsn_var, val_vars, ok_vars, addr_taken, [None, 0])
    return _cond_implies_dsn_empty(cond, dsn_var, val_vars, ok_vars)


def _collect_prev_lines(clean_lines, end_idx):
    """Collect preceding lines in the enclosing top-level func with (line, in_enclosing_scope)."""
    entries, closed_depth = [], 0
    for idx in range(end_idx - 1, -1, -1):
        ln = clean_lines[idx]
        if RE_TOP_FUNC.match(ln):
            break
        start_depth = closed_depth
        for ch in reversed(_blank_quotes(ln)):
            if ch == "}":
                closed_depth += 1
            elif ch == "{" and closed_depth > 0:
                closed_depth -= 1
        entries.append((ln, start_depth == 0 and closed_depth == 0))
    entries.reverse()
    return entries


def _prefix_inside_if_body(prefix):
    """Return True iff prefix starts with an `if ... {` whose body block is still open at end of prefix."""
    m = RE_IF_HEADER.match(prefix)
    no_str = _blank_quotes(prefix[m.end() :]) if m else ""
    open_idx = no_str.find("{")
    if open_idx == -1:
        return False
    depth = 0
    for ch in no_str[open_idx:]:
        depth += 1 if ch == "{" else (-1 if ch == "}" else 0)
        if ch == "}" and depth <= 0:
            return False
    return depth > 0


def _walk_braces_rev(text, depth):
    for ch in reversed(_blank_quotes(text)):
        if ch == "}":
            depth += 1
        elif ch == "{":
            if depth == 0:
                return 0, True
            depth -= 1
    return depth, False


def _has_enclosing_dsn_if_guard(clean_lines, cur_line, call_start, lineno, dsn_var):
    prefix = cur_line[:call_start]
    if _prefix_inside_if_body(prefix):
        return _if_guards_dsn_var(prefix, _collect_prev_lines(clean_lines, lineno - 1) if clean_lines else [], dsn_var)
    if not clean_lines or lineno <= 1 or lineno > len(clean_lines):
        return False
    depth, hit_open = _walk_braces_rev(prefix, 0)
    if hit_open:
        return False
    if_idx = None
    for idx in range(lineno - 2, max(-1, lineno - 12), -1):
        stripped = clean_lines[idx]
        depth, unmatched_open = _walk_braces_rev(stripped, depth)
        if unmatched_open:
            if not RE_IF_HEADER.match(stripped):
                return False
            if_idx = idx
            break
        if depth == 0 and RE_FUNC_HEADER.match(stripped):
            return False
    return False if if_idx is None else _if_guards_dsn_var(clean_lines[if_idx], _collect_prev_lines(clean_lines, if_idx), dsn_var)


def line_has_unwaived_t_skip(raw_line, rel, lineno, head_lines=None):
    """Return True if raw_line contains any t.Skip/t.Skipf call that is not a guarded ESHU_*_DSN skip."""
    clean_lines = _strip_go_comments_and_raw_strings("\n".join(head_lines)).split("\n") if head_lines else None
    if clean_lines and 1 <= lineno <= len(clean_lines):
        cur_line, orig_line = clean_lines[lineno - 1], head_lines[lineno - 1]
    else:
        cur_line, orig_line = strip_go_line_comments(raw_line), raw_line
    calls = _extract_t_skip_calls(cur_line, orig_line)
    if not calls:
        return False
    if not rel.lower().endswith("_test.go"):
        return True
    for call_start, call_text in calls:
        m = RE_DSN_SKIP_CALL.fullmatch(call_text.strip())
        if not m or not _has_enclosing_dsn_if_guard(clean_lines, cur_line, call_start, lineno, m.group(1) or m.group(2)):
            return True
    return False
