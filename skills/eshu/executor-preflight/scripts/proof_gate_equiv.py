#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# proof_gate_equiv.py - fail-closed Go/Python non-behavioral diff equivalence
# helpers for proof_gate.py (re-exports Go t.Skip DSN-guard helpers from
# proof_gate_dsn_guard.py).

import ast
import io
import os
import posixpath
import re
import subprocess
import sys
import tokenize

_SCRIPT_DIR = os.path.dirname(os.path.realpath(__file__))
if _SCRIPT_DIR not in sys.path:
    sys.path.insert(0, _SCRIPT_DIR)

import proof_gate_dsn_guard as _dsn_guard  # noqa: E402

strip_go_line_comments = _dsn_guard.strip_go_line_comments
line_has_unwaived_t_skip = _dsn_guard.line_has_unwaived_t_skip

# Fail-closed Go lexical tokenizer patterns.
GO_ASI_KW = frozenset("break continue fallthrough return".split())
GO_NON_ASI_KW = frozenset(
    "case chan const default defer else for func go goto if import "
    "interface map package range select struct switch type var".split()
)
RE_NUM = re.compile(
    r"(?:0[xX][0-9a-fA-F_]+(?:\.[0-9a-fA-F_]*)?(?:[pP][+-]?[0-9_]+)?|"
    r"0[bBoO][0-9_]+|(?:[0-9][0-9_]*(?:\.[0-9_]*)?|\.[0-9_]+)(?:[eE][+-]?[0-9_]+)?)[iIn]?"
)
RE_GO_DQ = _dsn_guard.RE_GO_DQ
RE_GO_SQ = _dsn_guard.RE_GO_SQ
RE_GO_OP = re.compile(
    r"<<=|>>=|&\^=|\.\.\.|<<|>>|&\^|[+\-*/%&|^!<>=:]=|&&|\|\||<-|\+\+|--|[+\-*/%&|^<>=!()\[\]{},.:]"
)
RE_GO_COMPILER = re.compile(r"^(?:go:|\s*\+build\b|\s*#cgo\b|(?:export|extern|line)[ \t])")
RE_GO_SUPPRESS = re.compile(r"(?:^|//|/\*)\s*(?:lint:(?:file-)?ignore|gosec:disable)\b")
RE_GO_LINT_START = re.compile(r"^\s*(?:nolint(?::|(?![A-Za-z0-9_-]))|#nosec(?![A-Za-z0-9_]))")
RE_GO_NOLINT_LINE = re.compile(r"(?:^|//)\s*nolint(?![A-Za-z0-9_-])")
RE_GO_NOLINT_BLK = re.compile(r"(?:^|/\*)\s*nolint(?![A-Za-z0-9_-])")
RE_GO_LINTER_LIST = re.compile(r"^[A-Za-z0-9_-]+(?:\s*,\s*[A-Za-z0-9_-]+)*$")
RE_GO_NOSEC = re.compile(r"#nosec(?![A-Za-z0-9_])(?:\s+(G\d+(?:[\s,]+G\d+)*))?")

RE_PY_CODING = re.compile(rb"^[ \t\f]*#.*?coding[:=][ \t]*([-\w.]+)")
RE_PY_TYPE_COMMENT = re.compile(r"^#\s*type\s*:")


def _read_git_blob_bytes(repo_dir, spec):
    proc = subprocess.run(
        ["git", "-C", repo_dir, "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "cat-file", "blob", spec],
        capture_output=True,
        check=False,
    )
    return proc.stdout if proc.returncode == 0 else None


def _go_lint_tokens(body, is_block):
    nre = RE_GO_NOLINT_BLK if is_block else RE_GO_NOLINT_LINE
    events = []
    for m in nre.finditer(body):
        after = body[m.end() :]
        if after.startswith(":"):
            head = re.split(r"//|\s--(?:\s|$)", after[1:], maxsplit=1)[0].strip()
            if not head or not RE_GO_LINTER_LIST.fullmatch(head):
                return None
            linters = tuple(sorted(tok.strip() for tok in head.split(",")))
            events.append((m.start(), ("NOLINT", linters)))
        elif after == "" or after[0].isspace() or after.startswith("//"):
            events.append((m.start(), ("NOLINT", ())))
        else:
            return None
    for m in RE_GO_NOSEC.finditer(body):
        rules = tuple(sorted(x for x in re.split(r"[\s,]+", m.group(1).strip()) if x)) if m.group(1) else ()
        events.append((m.start(), ("NOSEC", rules)))
    return [tok for _, tok in sorted(events, key=lambda x: x[0])]


def _go_has_cgo_import(tokens):
    i, n = 0, len(tokens)
    while i < n:
        if tokens[i] == ("KW", "import"):
            i += 1
            if i < n and tokens[i] == ("OP", "("):
                i += 1
                while i < n and tokens[i] != ("OP", ")"):
                    if tokens[i] in (("STR", '"C"'), ("RAW", "`C`")):
                        return True
                    i += 1
            else:
                if i < n and tokens[i] in (("STR", '"C"'), ("RAW", "`C`")):
                    return True
                if i + 1 < n and tokens[i][0] in ("ID", "OP") and tokens[i][1] != ";":
                    if tokens[i + 1] in (("STR", '"C"'), ("RAW", "`C`")):
                        return True
        i += 1
    return False


def go_tokenize(src):
    tokens, n, i, last_asi, has_code = [], len(src), 0, False, False
    while i < n:
        ch = src[i]
        if ch in " \t\r":
            i += 1
        elif ch == "\n":
            if last_asi:
                tokens.append(("SEMI", ";"))
            last_asi, has_code, i = False, False, i + 1
        elif src.startswith("//", i):
            j = src.find("\n", i + 2)
            j = n if j == -1 else j
            c, body = src[i:j], src[i + 2 : j]
            if RE_GO_COMPILER.match(body) or RE_GO_SUPPRESS.search(body):
                tokens.append(("DIRECTIVE", c.rstrip()))
            else:
                lint_toks = _go_lint_tokens(body, False)
                if lint_toks is None:
                    return None
                if has_code or RE_GO_LINT_START.match(body):
                    tokens.extend(lint_toks)
                else:
                    tokens.extend(tok for tok in lint_toks if tok[0] == "NOSEC")
            i = j
        elif src.startswith("/*", i):
            end = src.find("*/", i + 2)
            if end == -1:
                return None
            c, body = src[i : end + 2], src[i + 2 : end]
            if re.match(r"^line[ \t]", body) or RE_GO_SUPPRESS.search(body):
                tokens.append(("DIRECTIVE", c))
            else:
                lint_toks = _go_lint_tokens(body, True)
                if lint_toks is None:
                    return None
                if has_code or RE_GO_LINT_START.match(body):
                    tokens.extend(lint_toks)
                else:
                    tokens.extend(tok for tok in lint_toks if tok[0] == "NOSEC")
            if "\n" in c:
                if last_asi:
                    tokens.append(("SEMI", ";"))
                last_asi, has_code = False, False
            i = end + 2
        elif ch in ('"', "'"):
            m = (RE_GO_DQ if ch == '"' else RE_GO_SQ).match(src, i)
            if not m:
                return None
            tokens.append(("STR" if ch == '"' else "RUNE", m.group(0)))
            last_asi, has_code, i = True, True, m.end()
        elif ch == "`":
            end = src.find("`", i + 1)
            if end == -1:
                return None
            tokens.append(("RAW", src[i : end + 1]))
            last_asi, has_code, i = True, True, end + 1
        elif ch.isdigit() or (ch == "." and i + 1 < n and src[i + 1].isdigit()):
            m = RE_NUM.match(src, i)
            tokens.append(("NUM", m.group(0)))
            last_asi, has_code, i = True, True, m.end()
        elif ch.isalpha() or ch == "_":
            j = i + 1
            while j < n and (src[j].isalnum() or src[j] == "_"):
                j += 1
            w = src[i:j]
            is_kw = w in GO_ASI_KW or w in GO_NON_ASI_KW
            tokens.append(("KW" if is_kw else "ID", w))
            last_asi, has_code, i = (w in GO_ASI_KW if is_kw else True), True, j
        elif ch == ";":
            tokens.append(("SEMI", ";"))
            last_asi, has_code, i = False, True, i + 1
        else:
            m = RE_GO_OP.match(src, i)
            if not m:
                return None
            op = m.group(0)
            tokens.append(("OP", op))
            last_asi, has_code, i = op in ("++", "--", ")", "]", "}"), True, m.end()
    if last_asi:
        tokens.append(("SEMI", ";"))
    return tokens


def go_equivalent(old_raw, new_raw):
    try:
        old_text = old_raw.decode("utf-8") if isinstance(old_raw, bytes) else old_raw
        new_text = new_raw.decode("utf-8") if isinstance(new_raw, bytes) else new_raw
    except UnicodeDecodeError:
        return False
    t1, t2 = go_tokenize(old_text), go_tokenize(new_text)
    if t1 is None or t2 is None:
        return False
    if _go_has_cgo_import(t1) or _go_has_cgo_import(t2):
        return False
    return t1 == t2


def _py_header_meta(raw):
    lines = raw.splitlines()[:2]
    shebang = lines[0].rstrip(b"\r\n") if lines and lines[0].startswith(b"#!") else b""
    coding = ()
    for idx, ln in enumerate(lines):
        m = RE_PY_CODING.match(ln)
        if m:
            coding = (idx, m.group(1).lower())
            break
    return raw.startswith(b"\xef\xbb\xbf"), shebang, coding


def _py_type_comments(raw):
    out = []
    code_idx = 0
    skip_types = {
        tokenize.ENCODING,
        tokenize.NL,
        tokenize.NEWLINE,
        tokenize.INDENT,
        tokenize.DEDENT,
        tokenize.ENDMARKER,
    }
    for tok in tokenize.tokenize(io.BytesIO(raw).readline):
        if tok.type == tokenize.COMMENT:
            if RE_PY_TYPE_COMMENT.match(tok.string):
                out.append((code_idx, tok.string.strip()))
        elif tok.type not in skip_types:
            code_idx += 1
    return out


def py_equivalent(old_raw, new_raw):
    old_b = old_raw.encode("utf-8") if isinstance(old_raw, str) else old_raw
    new_b = new_raw.encode("utf-8") if isinstance(new_raw, str) else new_raw
    if _py_header_meta(old_b) != _py_header_meta(new_b):
        return False
    try:
        enc1, _ = tokenize.detect_encoding(io.BytesIO(old_b).readline)
        enc2, _ = tokenize.detect_encoding(io.BytesIO(new_b).readline)
        old_text = old_b.decode(enc1)
        new_text = new_b.decode(enc2)
        if _py_type_comments(old_b) != _py_type_comments(new_b):
            return False
        return ast.dump(ast.parse(old_text)) == ast.dump(ast.parse(new_text))
    except (SyntaxError, ValueError, RecursionError, UnicodeDecodeError, LookupError, tokenize.TokenError, IndentationError):
        return False


def filter_non_behavioral_uncovered(repo_dir, merge_base, uncovered, modified_same_path, run_git_fn=None):
    """Drop modified-in-place Go/Python files whose diff is comment/formatting-only (fail-closed)."""
    if not (repo_dir and merge_base and uncovered and modified_same_path):
        return uncovered
    equiv_ok = set()
    for rel in uncovered:
        if rel not in modified_same_path:
            continue
        ext = posixpath.splitext(rel.lower())[1]
        if ext not in (".go", ".py"):
            continue
        old_raw = _read_git_blob_bytes(repo_dir, f"{merge_base}:{rel}")
        new_raw = _read_git_blob_bytes(repo_dir, f"HEAD:{rel}")
        if old_raw is None or new_raw is None:
            continue
        if ext == ".go" and go_equivalent(old_raw, new_raw):
            equiv_ok.add(rel)
        elif ext == ".py" and py_equivalent(old_raw, new_raw):
            equiv_ok.add(rel)
    return [p for p in uncovered if p not in equiv_ok]


_RE_BLOCK_COMMENT = re.compile(r"/\*.*?\*/", re.DOTALL)
_RE_SQL_LINE_COMMENT = re.compile(r"--[^\n]*")
_RE_GO_LINE_COMMENT = re.compile(r"(?<!:)//[^\n]*")
_RE_CTE_COMMENTS = re.compile(r"/\*.*?\*/|(?<!:)//[^\n]*|--[^\n]*", re.DOTALL)
_RE_CONTAINS_CALL = re.compile(r"\b(?:Not)?Contains\(")
_RE_WINDOW_STOP = re.compile(r"^\s*func\b")
_RE_GO_STMT_BEFORE_QUOTE = re.compile(r"(?:=|:=|\breturn\b|\()")
_RE_FROM_OR_JOIN = re.compile(r"(?i:\b(?:from|join)\b)")


def strip_cte_comments(text):
    """Strip /* ... */ block comments and Go // or SQL -- line comments in one left-to-right pass."""
    return _RE_CTE_COMMENTS.sub(" ", text)


def _has_contains_ref(probe, hit_clean, esc):
    """Return True iff a matching/open (Not)Contains(...) passes esc as a quoted arg on hit_clean."""
    if not re.search(rf'[`"]\s*{esc}\s*[`"]', hit_clean):
        return False
    arg_re = re.compile(rf',\s*[`"]\s*{esc}\s*[`"]\s*(?:,|\)|$)')
    hit_start = len(probe) - len(hit_clean)
    for m in _RE_CONTAINS_CALL.finditer(probe):
        i, depth, in_q = m.end(), 1, ""
        while i < len(probe) and depth > 0:
            ch = probe[i]
            if in_q:
                if in_q in ('"', "'") and ch == "\\" and i + 1 < len(probe):
                    i += 2
                    continue
                if ch == in_q:
                    in_q = ""
            elif ch in ('"', "`", "'"):
                in_q = ch
            elif ch == "(":
                depth += 1
            elif ch == ")":
                depth -= 1
            i += 1
        if i <= hit_start:
            continue
        span = probe[m.end() : i]
        for am in arg_re.finditer(span):
            if m.end() + am.end() > hit_start:
                return True
    return False


def matches_removed_cte_ref(ident, content, context=""):
    """Return True when an untouched *_test.go line references removed CTE ident.

    Compound snake_case CTE names (`"_" in ident`) match by word boundary.
    Single-word CTE names (like `hb` or `leased`) strip inline block and Go
    line comments, skip comment-only hit lines, and match explicit CTE
    definitions (`<ident> AS (`), SQL relation clauses (case-insensitive
    `from|join|update|into|table|using` with optional `only`/`lateral` and
    string-concat `+` joiners, plus comma-separated `from|join` lists before
    `where|set|values|returning|order|group|having|limit`), or 2/3/4-arg
    `(Not)Contains(..., "<ident>")` assertions (intentionally fail-closed on
    non-SQL Contains calls). Keywords are matched case-insensitively while
    `ident` stays case-sensitive to match `git grep -w -F`. When `context`
    carries preceding statement lines, wrapped `Contains(...)` and split
    `FROM a,\\n b` lists match too.
    """
    esc = re.escape(ident)
    if "_" in ident:
        return bool(re.search(rf"\b{esc}\b", content))
    hit_clean = _RE_GO_LINE_COMMENT.sub(" ", _RE_BLOCK_COMMENT.sub(" ", content))
    if not hit_clean.strip() or hit_clean.lstrip().startswith(("//", "/*", "*")):
        return False
    if context:
        ctx_clean = _RE_GO_LINE_COMMENT.sub(" ", _RE_BLOCK_COMMENT.sub(" ", context))
        probe = f"{ctx_clean}\n{hit_clean}"
    else:
        probe = hit_clean
    sql_probe = " ".join(_RE_SQL_LINE_COMMENT.sub(" ", probe).splitlines())
    return bool(
        re.search(rf'(?i:\b(?:with\s+(?:recursive\s+)?)?)"?{esc}"?(?i:\s+as(?:\s+(?:not\s+)?materialized)?\s*\()', sql_probe)
        or re.search(
            rf'(?i:\b(?:(?:from|update)(?:\s+only)?|join(?:\s+lateral)?|into|table|using))(?:\s+(?:["`]\s*\+\s*["`]\s*)?|["`]\s*\+\s*["`]\s+)"?{esc}\b',
            sql_probe,
        )
        or re.search(
            rf'(?i:\b(?:from|join)\b)(?:(?!(?i:\b(?:where|set|values|returning|order|group|having|limit)\b))(?:"[^"\n]*"|[^\n"`]))*?,\s*(?:["`]\s*\+\s*["`]\s*)?"?{esc}\b',
            sql_probe,
        )
        or _has_contains_ref(probe, hit_clean, esc)
    )


def match_removed_cte_hit(repo_dir, path, lineno, ident, content, file_cache, show_head_fn):
    """Match a grep hit line, consulting up to 3 preceding statement lines for single-word CTEs."""
    if matches_removed_cte_ref(ident, content):
        return True
    if "_" in ident:
        return False
    hit_clean = _RE_GO_LINE_COMMENT.sub(" ", _RE_BLOCK_COMMENT.sub(" ", content))
    if not hit_clean.strip() or hit_clean.lstrip().startswith(("//", "/*", "*")):
        return False
    try:
        idx = int(lineno) - 1
    except (TypeError, ValueError):
        return False
    if path not in file_cache:
        raw = show_head_fn(repo_dir, path)
        file_cache[path] = raw.splitlines() if raw is not None else []
    lines = file_cache[path]
    prev = []
    for j in range(idx - 1, max(-1, idx - 4), -1):
        if j < 0 or j >= len(lines):
            break
        ln = lines[j]
        if not ln.strip():
            break
        clean = _RE_BLOCK_COMMENT.sub(" ", ln)
        stripped = clean.lstrip()
        if not stripped or stripped.startswith(("//", "/*", "*", "--")):
            continue
        code = _RE_SQL_LINE_COMMENT.sub(" ", _RE_GO_LINE_COMMENT.sub(" ", clean)).rstrip()
        if not code or _RE_WINDOW_STOP.search(code):
            break
        if code.endswith((";", "}", "`")):
            break
        if code.endswith('"') and _RE_GO_STMT_BEFORE_QUOTE.search(code):
            break
        if code.endswith(")") and not _RE_FROM_OR_JOIN.search(code):
            break
        prev.append(ln)
    if not prev:
        return False
    return matches_removed_cte_ref(ident, content, context="\n".join(reversed(prev)))
