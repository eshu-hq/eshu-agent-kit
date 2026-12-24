#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# proof_gate_escape_hatches.py - carried-line-aware Go escape-hatch checker for
# proof_gate.py. Uses strict 1-to-1 multiset consumption across removed (-) and
# added (+) diff lines: Pass 1 requires exact stripped line equality; Pass 2
# requires BOTH identical directive tail AND Go token-structure equivalence
# permitting only strict Go package-move identifier renames.

import os
import posixpath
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

_RE_GO_NUM = re.compile(
    r"(?:0[xX][0-9a-fA-F_]+(?:\.[0-9a-fA-F_]*)?(?:[pP][+-]?[0-9_]+)?|"
    r"0[bBoO][0-9_]+|(?:[0-9][0-9_]*(?:\.[0-9_]*)?|\.[0-9_]+)(?:[eE][+-]?[0-9_]+)?)[iI]?"
)
_RE_GO_IDENT = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
_RE_GO_OP = re.compile(
    r"<<=|>>=|&\^=|\.\.\.|<<|>>|&\^|[+\-*/%&|^!<>=:]=|&&|\|\||<-|\+\+|--|[+\-*/%&|^<>=!()\[\]{},.:;~]"
)
_GO_KEYWORDS = frozenset(
    "break case chan const continue default defer else fallthrough for func "
    "go goto if import interface map package range return select struct "
    "switch type var".split()
)
_LOCKED_IDENTS = frozenset({"_", "true", "false", "nil", "iota"})
_STDLIB_QUALIFIERS = frozenset(
    "atomic bufio bytes cipher context exec filepath fmt fs hex html http io "
    "json log math net os path rand reflect regexp runtime slog sort sql "
    "strconv strings sync syscall template testing time tls unix unsafe url x509 xml".split()
)
_C_ESCAPES = {"a": 7, "b": 8, "t": 9, "n": 10, "v": 11, "f": 12, "r": 13, '"': 34, "\\": 92}


def _split_lf(text):
    lines = text.split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    return [ln[:-1] if ln.endswith("\r") else ln for ln in lines]


def _parse_diff_path(raw, prefix=""):
    s = raw[:-1] if raw.endswith("\t") else raw
    if len(s) >= 2 and s[0] == '"' and s[-1] == '"':
        inner, out, i, n = s[1:-1], bytearray(), 0, len(s) - 2
        while i < n:
            if inner[i] == "\\" and i + 1 < n:
                nxt = inner[i + 1]
                if nxt in "01234567":
                    j = i + 2
                    while j < min(i + 4, n) and inner[j] in "01234567":
                        j += 1
                    out.append(int(inner[i + 1 : j], 8) & 0xFF)
                    i = j
                    continue
                if nxt in _C_ESCAPES:
                    out.append(_C_ESCAPES[nxt])
                    i += 2
                    continue
            out.extend(inner[i].encode("utf-8"))
            i += 1
        s = out.decode("utf-8", errors="replace")
    if not prefix:
        return None if s == "/dev/null" else s
    return s[len(prefix) :] if s.startswith(prefix) else None


def _mask_go_line(line):
    """Return (no_str, code_only) preserving exact character offsets of line."""
    no_str, code_only, i, n = [], [], 0, len(line)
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
            pad = " " * (end + 1 - i)
            no_str.append(pad)
            code_only.append(pad)
            i = end + 1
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


def _extract_nosec_parts(line, match):
    if line.startswith("/*", match.start()):
        end = line.find("*/", match.start() + 2)
        if end == -1:
            return None, ""
        comment = line[match.start() : end + 2]
        idx = comment.find("#nosec")
        if idx == -1 or not comment[idx + len("#nosec") : -2].strip():
            return None, ""
        return comment[idx:].strip(), f"{line[: match.start()]} {line[end + 2 :]}"
    idx = line.find("#nosec", match.start())
    if idx == -1:
        return None, ""
    tail = line[idx:].strip()
    return (tail, line[: match.start()]) if tail[len("#nosec") :].strip() else (None, "")


def _extract_nolint_key(line, match):
    tail = line[match.start() :].strip()
    return tail if line[match.end() :].strip() else None


def _tokenize_go_code(src):
    """Tokenize Go code fragment before directive; return None on any invalid syntax."""
    toks, i, n = [], 0, len(src)
    while i < n:
        ch = src[i]
        if ch in " \t\r\n":
            i += 1
        elif src.startswith("//", i):
            break
        elif src.startswith("/*", i):
            end = src.find("*/", i + 2)
            if end == -1:
                return None
            i = end + 2
        elif ch in ('"', "'"):
            j, closed = i + 1, False
            while j < n:
                if src[j] == "\\" and j + 1 < n:
                    j += 2
                    continue
                if src[j] == ch:
                    closed, j = True, j + 1
                    break
                j += 1
            if not closed or (ch == "'" and j == i + 2):
                return None
            toks.append(("LIT", src[i:j]))
            i = j
        elif ch == "`":
            end = src.find("`", i + 1)
            if end == -1:
                return None
            toks.append(("LIT", src[i : end + 1]))
            i = end + 1
        elif ch.isdigit() or (ch == "." and i + 1 < n and src[i + 1].isdigit()):
            m = _RE_GO_NUM.match(src, i)
            if not m or (m.end() < n and (src[m.end()].isalnum() or src[m.end()] == "_")):
                return None
            toks.append(("LIT", m.group(0)))
            i = m.end()
        elif ("A" <= ch <= "Z") or ("a" <= ch <= "z") or ch == "_":
            m = _RE_GO_IDENT.match(src, i)
            if not m:
                return None
            w = m.group(0)
            toks.append(("KW" if w in _GO_KEYWORDS else "ID", w))
            i = m.end()
        else:
            m = _RE_GO_OP.match(src, i)
            if not m:
                return None
            toks.append(("OP", m.group(0)))
            i = m.end()
    return tuple(toks)


def _dir_pkg_names(rel):
    if not rel:
        return frozenset()
    base = posixpath.basename(posixpath.dirname(rel.replace("\\", "/"))).lower()
    return frozenset(
        cand
        for cand in (base, re.sub(r"[^a-z0-9]", "", base))
        if len(cand) >= 2 and re.fullmatch(r"[a-z0-9_]+", cand)
    )


def _pkg_names_for_pair(old_rel, new_rel):
    return _dir_pkg_names(old_rel) | _dir_pkg_names(new_rel)


def _is_destutter_rename(old_id, new_id, pkg_names):
    if not pkg_names or len(old_id) == len(new_id):
        return False
    short_id, long_id = (old_id, new_id) if len(old_id) < len(new_id) else (new_id, old_id)
    short_low, long_low = short_id.lower(), long_id.lower()
    if len(short_low) < 2:
        return False
    for pkg in pkg_names:
        plen, pos = len(pkg), 0
        if plen < 2:
            continue
        while True:
            idx = long_low.find(pkg, pos)
            if idx == -1:
                break
            after = idx + plen
            left_ok = idx == 0 or long_id[idx].isupper() or long_id[idx - 1] == "_"
            right_ok = after == len(long_id) or long_id[after].isupper() or long_id[after] == "_"
            if left_ok and right_ok:
                if (long_low[:idx] + long_low[after:]) == short_low:
                    return True
                if idx > 0 and long_low[idx - 1] == "_" and (long_low[: idx - 1] + long_low[after:]) == short_low:
                    return True
                if after < len(long_low) and long_low[after] == "_" and (long_low[:idx] + long_low[after + 1 :]) == short_low:
                    return True
            pos = idx + 1
    return False


def _is_pkg_move_ident_rename(old_id, new_id, pkg_names):
    if old_id == new_id:
        return True
    if old_id in _LOCKED_IDENTS or new_id in _LOCKED_IDENTS:
        return False
    if old_id.lower() == new_id.lower():
        return True
    if not pkg_names or len(old_id) == len(new_id):
        return False
    short_id, long_id = (old_id, new_id) if len(old_id) < len(new_id) else (new_id, old_id)
    short_low, long_low = short_id.lower(), long_id.lower()
    k = len(long_id) - len(short_id)
    if len(short_low) >= 2 and k >= 2 and long_low.endswith(short_low):
        prefix = long_low[:k].rstrip("_")
        if len(prefix) >= 2 and prefix in pkg_names and (long_id[k].isupper() or long_id[k - 1] == "_" or long_id[k] == "_"):
            return True
    return _is_destutter_rename(old_id, new_id, pkg_names)


def _is_valid_pkg_qual_drop(pkg, member, bare, target_pkg_names, pkg_names):
    if not (pkg[0].islower() and member[0].isupper()):
        return False
    if member in _LOCKED_IDENTS or bare in _LOCKED_IDENTS:
        return False
    pkg_low = pkg.lower()
    if not target_pkg_names or pkg_low not in target_pkg_names:
        return False
    if member.lower() == bare.lower() or (pkg_low + member.lower()) == bare.lower():
        return True
    return _is_pkg_move_ident_rename(member, bare, pkg_names)


def _is_bare_const_rhs(toks):
    return (
        len(toks) >= 3
        and toks[0][0] == "ID"
        and toks[0][1] not in _LOCKED_IDENTS
        and (toks[1] == ("OP", "=") or (len(toks) >= 4 and toks[1][0] == "ID" and toks[2] == ("OP", "=")))
    )


def _match_code_tokens(old_toks, new_toks, pkg_names, src_pkg_names=frozenset(), dst_pkg_names=frozenset()):
    if not old_toks or not new_toks:
        return False
    if old_toks[0] == ("KW", "const") and new_toks[0] != ("KW", "const") and _is_bare_const_rhs(old_toks[1:]) and _is_bare_const_rhs(new_toks):
        old_toks = old_toks[1:]
    elif new_toks[0] == ("KW", "const") and old_toks[0] != ("KW", "const") and _is_bare_const_rhs(new_toks[1:]) and _is_bare_const_rhs(old_toks):
        new_toks = new_toks[1:]

    m, n, memo = len(old_toks), len(new_toks), {}

    def _is_root_sel(toks, idx, limit):
        return (
            idx + 2 < limit
            and (idx == 0 or toks[idx - 1] != ("OP", "."))
            and toks[idx][0] == "ID"
            and toks[idx + 1] == ("OP", ".")
            and toks[idx + 2][0] == "ID"
        )

    def _step(i, j):
        state = (i, j)
        if state in memo:
            return memo[state]
        if i == m and j == n:
            return True
        if i == m or j == n:
            return False
        old_sel, new_sel = _is_root_sel(old_toks, i, m), _is_root_sel(new_toks, j, n)
        if old_sel and (j == 0 or new_toks[j - 1] != ("OP", ".")) and new_toks[j][0] == "ID":
            if _is_valid_pkg_qual_drop(old_toks[i][1], old_toks[i + 2][1], new_toks[j][1], dst_pkg_names, pkg_names) and _step(i + 3, j + 1):
                memo[state] = True
                return True
        if new_sel and (i == 0 or old_toks[i - 1] != ("OP", ".")) and old_toks[i][0] == "ID":
            if _is_valid_pkg_qual_drop(new_toks[j][1], new_toks[j + 2][1], old_toks[i][1], src_pkg_names, pkg_names) and _step(i + 1, j + 3):
                memo[state] = True
                return True
        if old_sel and new_sel:
            q1, m1, q2, m2 = old_toks[i][1], old_toks[i + 2][1], new_toks[j][1], new_toks[j + 2][1]
            if (q1 in _STDLIB_QUALIFIERS or q2 in _STDLIB_QUALIFIERS) and q1 not in pkg_names and q2 not in pkg_names:
                ok = q1 == q2 and m1 == m2
            elif m1[0].isupper() and m2[0].isupper():
                ok = _is_pkg_move_ident_rename(q1, q2, pkg_names) and (m1 == m2 or (q1 == q2 and _is_destutter_rename(m1, m2, pkg_names)))
            else:
                ok = _is_pkg_move_ident_rename(q1, q2, pkg_names) and _is_pkg_move_ident_rename(m1, m2, pkg_names)
            memo[state] = ok and _step(i + 3, j + 3)
            return memo[state]
        tk1, tv1 = old_toks[i]
        tk2, tv2 = new_toks[j]
        if tk1 != tk2:
            memo[state] = False
            return False
        ok = (tv1 == tv2) if tk1 != "ID" else _is_pkg_move_ident_rename(tv1, tv2, pkg_names)
        memo[state] = ok and _step(i + 1, j + 1)
        return memo[state]

    return _step(0, 0)


def _collect_non_skip_hatches(line, no_str, code_only):
    found = []
    m = RE_TIME_SLEEP.search(code_only)
    if m:
        toks = _tokenize_go_code(line)
        has_close = bool(toks and toks.count(("OP", "(")) == toks.count(("OP", ")")) and toks.count(("OP", "(")) > 0)
        found.append(("time.Sleep(", "time.Sleep(" if has_close else None, toks if has_close else None))
    m = RE_NOLINT.search(no_str)
    if m:
        dk = _extract_nolint_key(line, m)
        found.append(("//nolint", dk, _tokenize_go_code(line[: m.start()]) if dk else None))
    m = RE_NOSEC.search(no_str)
    if m:
        dk, code_src = _extract_nosec_parts(line, m)
        found.append(("#nosec", dk, _tokenize_go_code(code_src) if dk else None))
    return found


def _consume_exact(pool, used_removed, key):
    for ridx in pool.get(key, ()):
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
        cur_line, src_rel, dst_rel = 0, rel, rel
        for raw in _split_lf(fdiff):
            if raw.startswith("@@ "):
                m = re.search(r"\+(\d+)", raw)
                cur_line = int(m.group(1)) if m else 0
                continue
            if raw.startswith("rename from "):
                src_rel = _parse_diff_path(raw[12:]) or src_rel
                continue
            if raw.startswith("rename to "):
                dst_rel = _parse_diff_path(raw[10:]) or dst_rel
                continue
            if raw.startswith("--- "):
                src_rel = _parse_diff_path(raw[4:], "a/") or src_rel
                continue
            if raw.startswith("+++ "):
                dst_rel = _parse_diff_path(raw[4:], "b/") or dst_rel
                continue
            if raw.startswith(" "):
                cur_line += 1
                continue
            if raw.startswith("-"):
                line, exact = raw[1:], raw[1:].strip()
                no_str, code_only = _mask_go_line(line)
                if RE_T_SKIP.search(code_only):
                    removed.append(("t.Skip(", exact, None, None, src_rel))
                for kind, dk, toks in _collect_non_skip_hatches(line, no_str, code_only):
                    removed.append((kind, exact, dk, toks, src_rel))
                continue
            if not raw.startswith("+"):
                continue
            line, lineno, exact = raw[1:], cur_line, raw[1:].strip()
            cur_line += 1
            no_str, code_only = _mask_go_line(line)
            if RE_T_SKIP.search(line):
                if rel not in head_cache:
                    raw_head = read_head_fn(repo_dir, rel) if (repo_dir and read_head_fn) else None
                    head_cache[rel] = _split_lf(raw_head) if raw_head is not None else None
                if gate_parity.line_has_unwaived_t_skip(line, rel, lineno, head_cache[rel]):
                    added.append((rel, lineno, "t.Skip(", exact, None, None, dst_rel))
            for kind, dk, toks in _collect_non_skip_hatches(line, no_str, code_only):
                added.append((rel, lineno, kind, exact, dk, toks, dst_rel))

    used_removed = [False] * len(removed)
    by_exact, by_dir = {}, {}
    for idx, (kind, exact, dir_key, _toks, _srel) in enumerate(removed):
        by_exact.setdefault((kind, exact), []).append(idx)
        if dir_key is not None:
            by_dir.setdefault((kind, dir_key), []).append(idx)

    matched_added = [False] * len(added)
    for aidx, (_rel, _lineno, kind, exact, _dir_key, _toks, _drel) in enumerate(added):
        if _consume_exact(by_exact, used_removed, (kind, exact)):
            matched_added[aidx] = True
    for aidx, (_rel, _lineno, kind, _exact, dir_key, code_toks, dst_rel) in enumerate(added):
        if matched_added[aidx] or dir_key is None or not code_toks:
            continue
        cands = sorted(by_dir.get((kind, dir_key), ()), key=lambda r: 0 if removed[r][4] == dst_rel else 1)
        dst_pkgs = _dir_pkg_names(dst_rel)
        for ridx in cands:
            if used_removed[ridx] or not removed[ridx][3]:
                continue
            src_pkgs = _dir_pkg_names(removed[ridx][4])
            if _match_code_tokens(removed[ridx][3], code_toks, src_pkgs | dst_pkgs, src_pkgs, dst_pkgs):
                used_removed[ridx] = True
                matched_added[aidx] = True
                break

    by_loc, has_nosec = {}, False
    for aidx, (rel, lineno, kind, _exact, _dir_key, _toks, _drel) in enumerate(added):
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
