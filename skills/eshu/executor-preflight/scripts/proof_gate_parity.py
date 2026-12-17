#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# proof_gate_parity.py - trusted repo prepush-proof-gate.py delegation runner,
# canonical live-test enrollment, base-ref resolution, and per-check waiver
# helpers shared by proof_gate.py, proof_gate_rules.py, and
# preflight_reviewd_parity.py.

import json
import os
import posixpath
import re
import subprocess
import sys
import tempfile

_SCRIPT_DIR = os.path.dirname(os.path.realpath(__file__))
if _SCRIPT_DIR not in sys.path:
    sys.path.insert(0, _SCRIPT_DIR)

import proof_gate_equiv as _equiv  # noqa: E402
import proof_gate_trust as _trust  # noqa: E402

go_tokenize = _equiv.go_tokenize
go_equivalent = _equiv.go_equivalent
py_equivalent = _equiv.py_equivalent
filter_non_behavioral_uncovered = _equiv.filter_non_behavioral_uncovered
strip_go_line_comments = _equiv.strip_go_line_comments
line_has_unwaived_t_skip = _equiv.line_has_unwaived_t_skip
matches_removed_cte_ref = _equiv.matches_removed_cte_ref
match_removed_cte_hit = _equiv.match_removed_cte_hit
strip_cte_comments = _equiv.strip_cte_comments

REPO_GATE_REL = _trust.REPO_GATE_REL
is_root_trusted = _trust.is_root_trusted
has_trusted_eshu_origin = _trust.has_trusted_eshu_origin
has_tracked_node_modules = _trust.has_tracked_node_modules
resolve_trusted_default_ref = _trust.resolve_trusted_default_ref
extract_trusted_repo_gate = _trust.extract_trusted_repo_gate
resolve_delegation_ref = _trust.resolve_delegation_ref
can_delegate_repo_gate = _trust.can_delegate_repo_gate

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
KNOWN_SKIP_CHECKS = frozenset({
    "pr-live-enrollment",
    "removed-sql-refs",
    "untested-source-diff",
    "focused-tests",
    "added-escape-hatches",
    "cited-shas",
    "proof-rows",
    "pr-shape",
    "pr-performance-evidence",
})
NON_WAIVABLE_CHECKS = frozenset({"repo-prepush-proof-gate"})
REPO_GATE_TIMEOUT_SECS = 15

RE_FAIL_HDR = re.compile(r"^\[FAIL\]\s+([A-Za-z0-9_.-]+)(?:\s+\(requirement:\s*([^)]+)\))?$")
RE_DELEGATED_PASS = re.compile(r"(?m)(?:^prepush-proof-gate:\s*PASS\b|^\[PASS\]\s+)")
RE_DELEGATED_SKIP = re.compile(r"(?m)(?:^prepush-proof-gate:\s*SKIP\b|^\[SKIP\]\s+)")
RE_CLEAN_FAIL_SUMMARY = re.compile(r"^prepush-proof-gate:\s*FAIL\b")
RE_CLEAN_PASS_OR_SKIP_LINE = re.compile(r"^\[(?:PASS|SKIP)\]\s+[A-Za-z0-9_.-]+")
RE_CLEAN_STDOUT_CHECK_LINE = re.compile(r"^(?:prepush-proof-gate:\s*(?:PASS|FAIL|SKIP)\b|\[(?:PASS|FAIL|SKIP)\]\s+[A-Za-z0-9_.-]+)")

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


def parse_skip_checks(raw=None):
    val = os.environ.get("KIT_PROOF_GATE_SKIP", "") if raw is None else raw
    out = set()
    for part in str(val).split(","):
        tok = part.strip().lower()
        if tok:
            out.add(tok)
    return out


def warn_invalid_skip_checks(skip_set):
    if not skip_set:
        return
    valid_list = ", ".join(sorted(KNOWN_SKIP_CHECKS))
    for tok in sorted(skip_set):
        if tok in NON_WAIVABLE_CHECKS:
            sys.stderr.write(f"proof-gate: warning: KIT_PROOF_GATE_SKIP cannot waive integrity check '{tok}'\n")
        elif tok not in KNOWN_SKIP_CHECKS:
            sys.stderr.write(
                f"proof-gate: warning: unknown KIT_PROOF_GATE_SKIP check name '{tok}' (valid: {valid_list})\n"
            )


def is_check_skipped(name, skip_set):
    low = (name or "").strip().lower()
    if not low or not skip_set or low in NON_WAIVABLE_CHECKS or low not in KNOWN_SKIP_CHECKS:
        return False
    if low in skip_set:
        return True
    alias = SKIP_ALIASES.get(low)
    return bool(alias and alias in KNOWN_SKIP_CHECKS and alias in skip_set)


def apply_skip_waivers(checks, skip_set=None):
    skips = parse_skip_checks() if skip_set is None else skip_set
    if not skips:
        return
    warn_invalid_skip_checks(skips)
    for chk in checks:
        if chk["status"] == "FAIL" and is_check_skipped(chk["name"], skips):
            chk["status"] = "PASS"
            chk["detail"] = f"waived via KIT_PROOF_GATE_SKIP ({chk['name']})"
            chk["waived"] = True
            for key in ("files", "reread", "remediation"):
                chk.pop(key, None)


def should_prefer_origin_base(repo_dir, base_ref, run_git_fn, ref_exists_fn=None):
    """Return True iff base_ref is a plain branch name that should prefer origin/<base_ref>."""
    if not base_ref or base_ref == "HEAD" or base_ref.startswith(("origin/", "refs/")):
        return False
    if any(tok in base_ref for tok in ("~", "^", ":", "..", "@{")):
        return False
    origin_full = f"refs/remotes/origin/{base_ref}"
    local_full = f"refs/heads/{base_ref}"
    has_origin = (
        (ref_exists_fn and ref_exists_fn(origin_full))
        or run_git_fn(repo_dir, "show-ref", "--verify", "--quiet", origin_full).returncode == 0
    )
    if not has_origin:
        return False
    has_local = (
        (ref_exists_fn and ref_exists_fn(local_full))
        or run_git_fn(repo_dir, "show-ref", "--verify", "--quiet", local_full).returncode == 0
    )
    if has_local:
        return True
    return run_git_fn(repo_dir, "rev-parse", "--verify", "--quiet", f"{base_ref}^{{commit}}").returncode != 0


def load_canonical_enrollment(repo_dir, run_git_fn, show_ref_fn, ref="HEAD"):
    """Load readiness-runner generated YAML and contention inventory enrollment at ref."""
    enrolled, violations = set(), []
    c_raw = show_ref_fn(repo_dir, CONTENTION_INVENTORY)
    if c_raw is not None:
        try:
            c_data = json.loads(c_raw)
            if isinstance(c_data, dict):
                enrolled.update(c_data.keys())
        except ValueError as exc:
            violations.append(f"{CONTENTION_INVENTORY}: invalid JSON ({exc})")

    ls_res = run_git_fn(repo_dir, "ls-tree", "--name-only", ref, f"{LIVE_TESTS_DIR}/")
    rd_files = sorted(
        ln.strip()
        for ln in ls_res.stdout.splitlines()
        if ln.strip().startswith(f"{LIVE_TESTS_DIR}/")
        and posixpath.basename(ln.strip()).startswith(("live-tests-readiness.", "live-tests-readiness-"))
        and ln.strip().endswith(".generated.yaml")
    )
    for rd_rel in rd_files:
        raw = show_ref_fn(repo_dir, rd_rel) or ""
        cur = ""
        for ln in raw.splitlines():
            s = ln.strip()
            if s.startswith("- file:"):
                cur = s[7:].strip().strip("'\"")
            elif s.startswith("runner:") and cur and s[7:].strip().strip("'\"") == "live-postgres-readiness":
                enrolled.add(cur)
    return enrolled, violations


def grandfathered_live_tests(repo_dir, merge_base, gated_files, pg_live_gate_re, run_git_fn, parity_mod):
    """Return modified files already live-gated and unenrolled at merge_base."""
    if not merge_base or not gated_files:
        return set()
    preexisting = set()
    for rel in gated_files:
        res = run_git_fn(repo_dir, "show", f"{merge_base}:{rel}")
        if res.returncode != 0:
            continue
        base_txt = res.stdout
        is_pg_live = rel.startswith(parity_mod.POSTGRES_STORAGE_PREFIX) and rel.endswith("_live_test.go")
        has_gate = bool(
            RE_TEST_FUNC.search(base_txt)
            and ((pg_live_gate_re and pg_live_gate_re.search(base_txt)) or RE_LIVE_HELPER.search(base_txt))
        )
        if is_pg_live or has_gate:
            preexisting.add(rel)
    if not preexisting:
        return set()

    def _show_base(_repo, path):
        r = run_git_fn(repo_dir, "show", f"{merge_base}:{path}")
        return r.stdout if r.returncode == 0 else None

    base_canonical, _ = load_canonical_enrollment(repo_dir, run_git_fn, _show_base, ref=merge_base)
    base_inv = set()
    ls_inv = run_git_fn(repo_dir, "ls-tree", "--name-only", merge_base, f"{parity_mod.INVENTORY_DIR}/")
    for inv_rel in (ln.strip() for ln in ls_inv.stdout.splitlines() if ln.strip().endswith(".json")):
        raw = _show_base(repo_dir, inv_rel)
        if not raw:
            continue
        try:
            data = json.loads(raw)
            if isinstance(data, dict):
                base_inv.update(data.keys())
        except ValueError:
            pass
    wf_raw = _show_base(repo_dir, parity_mod.PR_WORKFLOW_SPEC)
    base_wf = parity_mod.parse_workflow_paths(wf_raw) if wf_raw is not None else set()
    return {
        rel for rel in preexisting
        if rel not in base_canonical and rel not in base_inv and rel not in base_wf
    }


def parse_repo_gate_output(stdout_text, stderr_text):
    """Parse [FAIL] blocks and collect any unrecognized non-empty stdout/stderr lines."""
    blocks, cur, section, unrecognized = [], None, None, []
    for raw in (stdout_text or "").splitlines():
        s = raw.strip()
        if s and not RE_CLEAN_STDOUT_CHECK_LINE.match(s):
            unrecognized.append(s)

    for raw in (stderr_text or "").splitlines():
        s = raw.strip()
        if not s:
            continue
        if RE_CLEAN_FAIL_SUMMARY.match(s):
            continue
        if RE_CLEAN_PASS_OR_SKIP_LINE.match(s):
            if cur is not None:
                blocks.append(cur)
                cur = None
            section = None
            continue
        m = RE_FAIL_HDR.match(s)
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
        if cur is not None and raw.startswith("  "):
            if s.startswith("triggering files:"):
                rest = re.sub(r"\s*\(\+\d+\s+more\)\s*$", "", s[len("triggering files:") :].strip())
                cur["files"] = [item.strip() for item in rest.split(",") if item.strip()]
                section = None
                continue
            if s == "details:":
                section = "details"
                continue
            if s == "re-read:":
                section = "reread"
                continue
            if s.startswith("- ") and section in ("details", "reread"):
                cur[section].append(s[2:].strip())
                continue
        if cur is not None:
            blocks.append(cur)
            cur = None
        section = None
        unrecognized.append(s)
    if cur is not None:
        blocks.append(cur)

    parsed = [
        {
            "name": blk["name"],
            "status": "FAIL",
            "detail": "; ".join(blk["details"]) or f"delegated {blk['source_check']} failed",
            "files": blk["files"],
            "reread": blk["reread"],
            "delegated": True,
        }
        for blk in blocks
    ]
    return parsed, unrecognized


def parse_repo_gate_failures(stderr_text):
    """Parse [FAIL] blocks emitted by scripts/dev/prepush-proof-gate.py."""
    return parse_repo_gate_output("", stderr_text)[0]


def _synthetic_gate_fail(detail):
    return {
        "name": "repo-prepush-proof-gate",
        "status": "FAIL",
        "detail": detail,
        "files": [],
        "reread": [],
        "delegated": True,
    }


def run_repo_gate(
    repo_dir,
    base_ref,
    mode,
    proof_text,
    re_test_cmd,
    default_ref="",
    run_git_fn=None,
    timeout=REPO_GATE_TIMEOUT_SECS,
    python_exe=None,
):
    """Run isolated extraction of target repo's default-branch prepush-proof-gate.py."""
    canon = os.path.realpath(repo_dir)
    if not default_ref or run_git_fn is None:
        return None
    env = {
        k: v
        for k, v in os.environ.items()
        if k not in ("PYTHONPATH", "PYTHONSTARTUP", "PYTHONINSPECT", "PYTHONUSERBASE", "PYTHONHOME")
    }
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    with tempfile.TemporaryDirectory(prefix="eshu-proof-gate-") as tmp_dir:
        extracted_gate = _trust.extract_trusted_repo_gate(canon, default_ref, tmp_dir, run_git_fn)
        if not extracted_gate:
            return None
        cmd = [python_exe or sys.executable, "-I", "-B", extracted_gate, "--repo", canon]
        if base_ref:
            cmd.extend(["--base", base_ref])
        try:
            proc = subprocess.run(
                cmd,
                cwd=tmp_dir,
                capture_output=True,
                text=True,
                errors="replace",
                check=False,
                env=env,
                timeout=timeout,
            )
        except subprocess.TimeoutExpired:
            return [_synthetic_gate_fail(f"{REPO_GATE_REL} timed out after {timeout}s")]
        except OSError as exc:
            return [_synthetic_gate_fail(f"{REPO_GATE_REL} failed to execute: {exc}")]

    combined = (proc.stdout or "") + "\n" + (proc.stderr or "")
    if proc.returncode == 0:
        if RE_DELEGATED_SKIP.search(combined) or not RE_DELEGATED_PASS.search(proc.stdout or ""):
            return None
        return [
            {"name": name, "status": "PASS", "detail": f"delegated to {REPO_GATE_REL}", "delegated": True}
            for name in DELEGATED_STANDARD_CHECKS
        ]

    parsed, unrecognized = parse_repo_gate_output(proc.stdout, proc.stderr)
    has_crash = proc.returncode != 1 or bool(unrecognized)
    if not parsed:
        summary = proc.stderr.strip() or proc.stdout.strip() or f"{REPO_GATE_REL} exited {proc.returncode}"
        first = " | ".join(ln.strip() for ln in summary.splitlines()[:3] if ln.strip())
        return [_synthetic_gate_fail(first)]

    by_name, extras = {}, []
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

    checks = [
        by_name.get(
            name,
            {"name": name, "status": "PASS", "detail": f"delegated to {REPO_GATE_REL}", "delegated": True},
        )
        for name in DELEGATED_STANDARD_CHECKS
    ]
    checks.extend(extras)
    if has_crash:
        tail = " | ".join(unrecognized[:3]) if unrecognized else " | ".join(
            ln.strip() for ln in (proc.stderr.strip() or proc.stdout.strip()).splitlines()[-3:] if ln.strip()
        )
        checks.append(_synthetic_gate_fail(f"{REPO_GATE_REL} crashed (exit {proc.returncode}): {tail}"))
    return checks
