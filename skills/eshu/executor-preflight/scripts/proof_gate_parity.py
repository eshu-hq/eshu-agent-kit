#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# proof_gate_parity.py - repo prepush-proof-gate.py delegation, canonical
# live-test enrollment, fail-closed Go/Python non-behavioral diff filtering,
# and per-check waiver helpers shared by proof_gate.py, proof_gate_rules.py,
# and preflight_reviewd_parity.py.

import ast
import json
import os
import posixpath
import re
import subprocess
import sys

REPO_GATE_REL = "scripts/dev/prepush-proof-gate.py"
CONTENTION_INVENTORY = "scripts/lib/reducer_contention_inventory.json"
LIVE_TESTS_DIR = "specs/live-tests.d"
LOCKSTEP_GENERATED_GO = "go/internal/cigates/lockstep_manifest_generated.go"
LOCKSTEP_MANIFEST_TXT = "specs/ci-docs-lockstep-paths.txt"
LOCKSTEP_GENERATOR_SH = "scripts/generate-ci-lockstep.sh"
RE_GEN_READINESS_LIB = re.compile(
    r"^scripts/lib/live_postgres_readiness_(?:inventory_(?:gen_[A-Za-z0-9_]+|generated|helpers)\.py|env\.sh)$"
)

DELEGATED_STANDARD_CHECKS = ("pr-live-enrollment", "removed-sql-refs", "untested-source-diff")
DELEGATED_NAME_MAP = {"focused-tests": "untested-source-diff"}
SKIP_ALIASES = {"focused-tests": "untested-source-diff", "untested-source-diff": "focused-tests"}
RE_FAIL_HDR = re.compile(r"^\[FAIL\]\s+([A-Za-z0-9_.-]+)(?:\s+\(requirement:\s*([^)]+)\))?")

DEFAULT_PG_LIVE_ENVS = (
    "ESHU_POSTGRES_DSN",
    "ESHU_POSTGRES_TEST_DSN",
    "ESHU_POSTGRES_DISPOSABLE",
    "ESHU_REDUCER_FAIRNESS_PROOF_DISPOSABLE",
    "ESHU_PROJECTOR_CLAIM_DEADLOCK_PROOF_DSN",
    "ESHU_REDUCER_FAIRNESS_PROOF_DSN",
    "ESHU_CROSSPLANE_REDRIVE_PROOF_DSN",
    "ESHU_PROJECTOR_SUPERSESSION_PROOF_DSN",
)
RE_TEST_FUNC = re.compile(r"(?m)^func\s+(?:Test|Benchmark)[A-Za-z0-9_]*\s*\(")
RE_LIVE_HELPER = re.compile(
    r"\b(?:postgresproof\.(?:OpenDisposable(?:Bootstrap)?Database|OpenIsolated(?:Schema|BootstrapTemplate(?:Clone)?)"
    r"|OpenBootstrapTemplate(?:Clone)?|DeferredPartitionProofDSN)|openIsolatedLiveDB|openIsolatedBootstrapSchema"
    r"|openContainerImageIdentityLivePostgres|openReplayProof)\s*\("
)
RE_DSN_SKIP_GUARD = re.compile(
    r'\bt\.Skipf?\(\s*["`](?:[^"`]*\b(?:set|requires?)\s+[^"`]*\bESHU_[A-Z0-9_]*DSN\b'
    r'|[^"`]*\bESHU_[A-Z0-9_]*DSN\b[^"`]*\b(?:is\s+not\s+set|not\s+set|unset|empty|skipping)\b)[^"`]*["`]',
    re.IGNORECASE,
)

# Fail-closed Go lexical tokenizer patterns (mirrors eshu prepush_proof_gate.py).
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
RE_GO_COMPILER = re.compile(r"^(?:go:|\s*\+build\b|(?:export|extern|line)[ \t])")
RE_GO_LINT_START = re.compile(r"^\s*(?:nolint(?::|(?![A-Za-z0-9_-]))|#nosec(?![A-Za-z0-9_]))")
RE_GO_NOLINT_LINE = re.compile(r"(?:^|//)\s*nolint(?![A-Za-z0-9_-])")
RE_GO_NOLINT_BLK = re.compile(r"(?:^|/\*)\s*nolint(?![A-Za-z0-9_-])")
RE_GO_LINTER_LIST = re.compile(r"^[A-Za-z0-9_-]+(?:\s*,\s*[A-Za-z0-9_-]+)*$")
RE_GO_NOSEC = re.compile(r"#nosec(?![A-Za-z0-9_])(?:\s+(G\d+(?:[\s,]+G\d+)*))?")


def parse_skip_checks(raw=None):
    val = os.environ.get("KIT_PROOF_GATE_SKIP", "") if raw is None else raw
    out = set()
    for part in str(val).split(","):
        tok = part.strip().lower()
        if tok:
            out.add(tok)
    return out


def is_check_skipped(name, skip_set):
    low = (name or "").strip().lower()
    if not low or not skip_set:
        return False
    if low in skip_set:
        return True
    alias = SKIP_ALIASES.get(low)
    return bool(alias and alias in skip_set)


def apply_skip_waivers(checks, skip_set=None):
    skips = parse_skip_checks() if skip_set is None else skip_set
    if not skips:
        return
    for chk in checks:
        if chk["status"] == "FAIL" and is_check_skipped(chk["name"], skips):
            chk["status"] = "PASS"
            chk["detail"] = f"waived via KIT_PROOF_GATE_SKIP ({chk['name']})"
            chk["waived"] = True
            for key in ("files", "reread", "remediation"):
                chk.pop(key, None)


def load_canonical_enrollment(repo_dir, run_git_fn, show_head_fn):
    """Load readiness-runner generated YAML and contention inventory enrollment at HEAD."""
    enrolled, violations = set(), []
    c_raw = show_head_fn(repo_dir, CONTENTION_INVENTORY)
    if c_raw is not None:
        try:
            c_data = json.loads(c_raw)
            if isinstance(c_data, dict):
                enrolled.update(c_data.keys())
        except ValueError as exc:
            violations.append(f"{CONTENTION_INVENTORY}: invalid JSON ({exc})")

    ls_res = run_git_fn(repo_dir, "ls-tree", "--name-only", "HEAD", f"{LIVE_TESTS_DIR}/")
    rd_files = sorted(
        ln.strip()
        for ln in ls_res.stdout.splitlines()
        if ln.strip().startswith(f"{LIVE_TESTS_DIR}/")
        and posixpath.basename(ln.strip()).startswith(("live-tests-readiness.", "live-tests-readiness-"))
        and ln.strip().endswith(".generated.yaml")
    )
    for rd_rel in rd_files:
        raw = show_head_fn(repo_dir, rd_rel) or ""
        cur = ""
        for ln in raw.splitlines():
            s = ln.strip()
            if s.startswith("- file:"):
                cur = s[7:].strip().strip("'\"")
            elif s.startswith("runner:") and cur and s[7:].strip().strip("'\"") == "live-postgres-readiness":
                enrolled.add(cur)
    return enrolled, violations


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
            if RE_GO_COMPILER.match(body):
                tokens.append(("DIRECTIVE", c.rstrip()))
            elif has_code or RE_GO_LINT_START.match(body):
                lint_toks = _go_lint_tokens(body, False)
                if lint_toks is None:
                    return None
                tokens.extend(lint_toks)
            i = j
        elif src.startswith("/*", i):
            end = src.find("*/", i + 2)
            if end == -1:
                return None
            c, body = src[i : end + 2], src[i + 2 : end]
            if re.match(r"^line[ \t]", body):
                tokens.append(("DIRECTIVE", c))
            elif has_code or RE_GO_LINT_START.match(body):
                lint_toks = _go_lint_tokens(body, True)
                if lint_toks is None:
                    return None
                tokens.extend(lint_toks)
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


def go_equivalent(old_text, new_text):
    t1, t2 = go_tokenize(old_text), go_tokenize(new_text)
    return t1 is not None and t1 == t2


def py_equivalent(old_text, new_text):
    try:
        return ast.dump(ast.parse(old_text)) == ast.dump(ast.parse(new_text))
    except (SyntaxError, ValueError, RecursionError):
        return False


def filter_non_behavioral_uncovered(repo_dir, merge_base, uncovered, modified_same_path, run_git_fn):
    """Drop modified-in-place Go/Python files whose diff is comment/formatting-only (fail-closed)."""
    if not (repo_dir and merge_base and uncovered and modified_same_path and run_git_fn):
        return uncovered
    equiv_ok = set()
    for rel in uncovered:
        if rel not in modified_same_path:
            continue
        ext = posixpath.splitext(rel.lower())[1]
        if ext not in (".go", ".py"):
            continue
        old_res = run_git_fn(repo_dir, "show", f"{merge_base}:{rel}")
        new_res = run_git_fn(repo_dir, "show", f"HEAD:{rel}")
        if old_res.returncode != 0 or new_res.returncode != 0:
            continue
        if ext == ".go" and go_equivalent(old_res.stdout, new_res.stdout):
            equiv_ok.add(rel)
        elif ext == ".py" and py_equivalent(old_res.stdout, new_res.stdout):
            equiv_ok.add(rel)
    return [p for p in uncovered if p not in equiv_ok]


def can_delegate_repo_gate(repo_dir):
    """Return True when target repo ships scripts/dev/prepush-proof-gate.py and trust permits running it."""
    if os.environ.get("KIT_GLOBAL_HOOK") == "1" or not repo_dir:
        return False
    cand = os.path.join(repo_dir, REPO_GATE_REL)
    if not os.path.isfile(cand):
        return False
    root_real = os.path.realpath(repo_dir)
    cand_real = os.path.realpath(cand)
    return cand_real.startswith(root_real + os.sep)


def parse_repo_gate_failures(stderr_text):
    """Parse [FAIL] blocks emitted by scripts/dev/prepush-proof-gate.py."""
    blocks, cur, section = [], None, None
    for raw in (stderr_text or "").splitlines():
        m = RE_FAIL_HDR.match(raw.strip())
        if m:
            if cur is not None:
                blocks.append(cur)
            raw_name = m.group(1)
            cur = {
                "name": DELEGATED_NAME_MAP.get(raw_name, raw_name),
                "source_check": raw_name,
                "status": "FAIL",
                "files": [],
                "details": [],
                "reread": [],
                "delegated": True,
            }
            section = None
            continue
        if cur is None:
            continue
        s = raw.strip()
        if s.startswith("triggering files:"):
            rest = s[len("triggering files:") :].strip()
            rest = re.sub(r"\s*\(\+\d+\s+more\)\s*$", "", rest)
            cur["files"] = [item.strip() for item in rest.split(",") if item.strip()]
            section = None
        elif s == "details:":
            section = "details"
        elif s == "re-read:":
            section = "reread"
        elif s.startswith("- ") and section in ("details", "reread"):
            cur[section].append(s[2:].strip())
    if cur is not None:
        blocks.append(cur)

    out = []
    for blk in blocks:
        out.append({
            "name": blk["name"],
            "status": "FAIL",
            "detail": "; ".join(blk["details"]) or f"delegated {blk['source_check']} failed",
            "files": blk["files"],
            "reread": blk["reread"],
            "delegated": True,
        })
    return out


def run_repo_gate(repo_dir, base_ref, mode, proof_text, re_test_cmd):
    """Run target repo's scripts/dev/prepush-proof-gate.py and translate to proof_gate check dicts."""
    env = dict(os.environ)
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    cmd = [sys.executable, os.path.join(repo_dir, REPO_GATE_REL), "--repo", repo_dir]
    if base_ref:
        cmd.extend(["--base", base_ref])
    proc = subprocess.run(cmd, capture_output=True, text=True, errors="replace", check=False, env=env)
    if proc.returncode == 0:
        return [
            {
                "name": name,
                "status": "PASS",
                "detail": f"delegated to {REPO_GATE_REL}",
                "delegated": True,
            }
            for name in DELEGATED_STANDARD_CHECKS
        ]

    parsed = parse_repo_gate_failures(proc.stderr)
    if not parsed:
        summary = (proc.stderr.strip() or proc.stdout.strip() or f"{REPO_GATE_REL} exited {proc.returncode}")
        first = " | ".join(ln.strip() for ln in summary.splitlines()[:3] if ln.strip())
        return [{
            "name": "repo-prepush-proof-gate",
            "status": "FAIL",
            "detail": first,
            "files": [],
            "reread": [],
            "delegated": True,
        }]

    by_name = {}
    extras = []
    for chk in parsed:
        if chk["name"] == "untested-source-diff":
            if os.environ.get("ESHU_PROOF_GATE_ALLOW_NO_TEST_DIFF") == "1":
                chk = {
                    "name": "untested-source-diff",
                    "status": "PASS",
                    "detail": "waived via ESHU_PROOF_GATE_ALLOW_NO_TEST_DIFF=1",
                    "delegated": True,
                }
            elif mode == "pr" and proof_text and re_test_cmd.search(proof_text):
                chk = {
                    "name": "untested-source-diff",
                    "status": "PASS",
                    "detail": "executed test command cited in ## Proof",
                    "delegated": True,
                }
        if chk["name"] in DELEGATED_STANDARD_CHECKS:
            by_name[chk["name"]] = chk
        else:
            extras.append(chk)

    checks = []
    for name in DELEGATED_STANDARD_CHECKS:
        checks.append(
            by_name.get(
                name,
                {"name": name, "status": "PASS", "detail": f"delegated to {REPO_GATE_REL}", "delegated": True},
            )
        )
    checks.extend(extras)
    return checks
