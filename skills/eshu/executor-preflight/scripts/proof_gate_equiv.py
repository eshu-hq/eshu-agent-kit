#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# proof_gate_equiv.py - fail-closed Go/Python non-behavioral diff equivalence
# helpers and Go t.Skip DSN-guard validation for proof_gate.py.

import ast
import io
import posixpath
import re
import subprocess
import tokenize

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
RE_GO_DQ = re.compile(r'"(?:\\[^\n]|[^"\\\n])*"')
RE_GO_SQ = re.compile(r"'(?:\\[^\n]|[^'\\\n])*'")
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

# Strict _DSN boundary: ESHU_POSTGRES_DSN, ESHU_POSTGRES_TEST_DSN, ESHU_DSN (not ESHU_INVENTEDDSN).
RE_DSN_SKIP_CALL = re.compile(
    r'^t\.Skipf?\(\s*["`](?:[^"`]*\b(?i:set|requires?)\s+[^"`]*\b(ESHU_(?:[A-Z0-9]+_)*DSN)\b'
    r'|[^"`]*\b(ESHU_(?:[A-Z0-9]+_)*DSN)\b[^"`]*\b(?i:is\s+not\s+set|not\s+set|unset|empty|skipping)\b)[^"`]*["`]\s*\)$'
)
RE_T_SKIP_START = re.compile(r"\bt\.Skipf?\s*\(")
RE_IF_HEADER = re.compile(r"^\s*if\b")
RE_FUNC_HEADER = re.compile(r"^\s*func\b")
RE_EMPTY_COND = re.compile(r'(?:==\s*(?:""|``)|len\([^)]+\)\s*==\s*0|!\s*[A-Za-z_][A-Za-z0-9_]*)')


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


def strip_go_line_comments(line):
    """Strip // and /* ... */ comments outside Go string/rune literals."""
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
            out.append(" ")
            i = end + 2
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


def _if_guards_dsn_var(if_line, prev_lines, dsn_var):
    if re.search(r"\|\|\s*true\b", if_line):
        return False
    env_re = re.compile(rf'\bos\.(?:Getenv|LookupEnv)\(\s*["`]{re.escape(dsn_var)}["`]\s*\)')
    if env_re.search(if_line) and RE_EMPTY_COND.search(if_line):
        return True
    assign_vars = set()
    assign_re = re.compile(r"^\s*([A-Za-z_][A-Za-z0-9_]*(?:\s*,\s*[A-Za-z_][A-Za-z0-9_]*)?)\s*:?=")
    for ln in prev_lines:
        if env_re.search(ln):
            am = assign_re.match(ln)
            if am:
                for tok in am.group(1).split(","):
                    v = tok.strip()
                    if v and v != "_":
                        assign_vars.add(v)
    for var in assign_vars:
        ve = re.escape(var)
        if re.search(
            rf'(?:\b{ve}\b\s*==\s*(?:""|``)|strings\.TrimSpace\(\s*{ve}\s*\)\s*==\s*(?:""|``)|len\(\s*{ve}\s*\)\s*==\s*0|!\s*{ve}\b)',
            if_line,
        ):
            return True
    return False


def _has_enclosing_dsn_if_guard(code_line, call_start, lineno, head_lines, dsn_var):
    prefix = code_line[:call_start]
    if RE_IF_HEADER.match(prefix) and "{" in prefix:
        return _if_guards_dsn_var(prefix, [], dsn_var)
    if not head_lines or lineno <= 1 or lineno > len(head_lines):
        return False
    depth = 0
    if_idx = None
    for idx in range(lineno - 2, max(-1, lineno - 12), -1):
        stripped = strip_go_line_comments(head_lines[idx])
        no_str = RE_GO_DQ.sub('""', RE_GO_SQ.sub("''", re.sub(r"`[^`]*`", '""', stripped)))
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
    if_line = strip_go_line_comments(head_lines[if_idx])
    prev_lines = []
    for idx in range(if_idx - 1, max(-1, if_idx - 5), -1):
        prev = strip_go_line_comments(head_lines[idx])
        if RE_FUNC_HEADER.match(prev):
            break
        prev_lines.append(prev)
    return _if_guards_dsn_var(if_line, prev_lines, dsn_var)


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
