#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# proof_gate.py - sub-second static proof gate for git push and PR creation/edits.
#
# Usage:
#   proof_gate.py [--repo <dir>] [--base <ref>] [--mode push|pr] [--body <file>] [--json]
#
# Runs zero tests: inspects git diff against merge-base and optional PR body to
# enforce reviewd proofreq parity, live-Postgres enrollment, removed SQL CTE
# refs, untested source diffs, added Go escape hatches, cited SHAs, and PR
# ## Proof rows. Exit 0 on pass, 1 on gate failure, 2 on usage error.

import argparse
import ast
import json
import os
import re
import subprocess
import sys

sys.dont_write_bytecode = True
SCRIPT_DIR = os.path.dirname(os.path.realpath(__file__))
if SCRIPT_DIR not in sys.path:
    sys.path.insert(0, SCRIPT_DIR)

import preflight_reviewd_parity as parity  # noqa: E402
import proof_gate_parity as gate_parity  # noqa: E402
import proof_gate_perf_evidence as perf_evidence  # noqa: E402
import proof_gate_rules as rules  # noqa: E402

PG_CONTRACT_PATH = "scripts/lib/postgres_scheduled_contract.py"
RE_STRING_LIT = re.compile(r'"(?:\\.|[^"\\])*"|`[^`]*`|\'(?:\\.|[^\'\\])*\'')
RE_T_SKIP = re.compile(r"\bt\.Skipf?\s*\(")
RE_TIME_SLEEP = re.compile(r"\btime\.Sleep\s*\(")
RE_NOLINT = re.compile(r"//\s*nolint\b")
RE_NOSEC = re.compile(r"(?://|/\*)\s*#nosec\b")


def run_git(repo_dir, *args):
    res = subprocess.run(
        ["git", "-C", repo_dir, "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", *args],
        capture_output=True, check=False,
    )
    return subprocess.CompletedProcess(
        res.args, res.returncode, res.stdout.decode("utf-8", errors="replace"), res.stderr.decode("utf-8", errors="replace"),
    )


def _split_lf(text):
    """Split strictly on LF (matching git line numbering), stripping trailing CR per line."""
    lines = text.split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    return [ln[:-1] if ln.endswith("\r") else ln for ln in lines]


def _ref_exists_fast(common_dir, full_ref):
    if os.path.isfile(os.path.join(common_dir, full_ref)):
        return True
    packed = os.path.join(common_dir, "packed-refs")
    if os.path.isfile(packed):
        try:
            with open(packed, "r", encoding="utf-8", errors="replace") as fh:
                for line in fh:
                    if not line.startswith("#") and line.rstrip().endswith(" " + full_ref):
                        return True
        except OSError:
            pass
    return False


def resolve_base_ref(repo_dir, common_dir, explicit_base):
    if explicit_base:
        ref_exists = (lambda r: _ref_exists_fast(common_dir, r)) if common_dir else None
        if gate_parity.should_prefer_origin_base(repo_dir, explicit_base, run_git, ref_exists):
            return f"origin/{explicit_base}"
        return explicit_base
    for short_ref, full_ref in (
        ("origin/main", "refs/remotes/origin/main"),
        ("main", "refs/heads/main"),
        ("origin/master", "refs/remotes/origin/master"),
        ("master", "refs/heads/master"),
    ):
        if common_dir and _ref_exists_fast(common_dir, full_ref):
            return short_ref
    for cand in ("origin/main", "main", "origin/master", "master"):
        res = run_git(repo_dir, "rev-parse", "--verify", "--quiet", f"{cand}^{{commit}}")
        if res.returncode == 0:
            return cand
    return ""


def _read_head_file(repo_dir, rel):
    res = run_git(repo_dir, "show", f"HEAD:{rel}")
    return res.stdout if res.returncode == 0 else None


def _load_pg_live_env_regex(repo_dir):
    """Build os.Getenv/os.LookupEnv regex from default + contract DSNS/ADMIN_ENVS via static AST."""
    envs = set(gate_parity.DEFAULT_PG_LIVE_ENVS)
    raw = _read_head_file(repo_dir, PG_CONTRACT_PATH)
    if raw:
        try:
            tree = ast.parse(raw)
            for node in tree.body:
                target_id = None
                val_node = None
                if isinstance(node, ast.Assign) and len(node.targets) == 1 and isinstance(node.targets[0], ast.Name):
                    target_id, val_node = node.targets[0].id, node.value
                elif isinstance(node, ast.AnnAssign) and isinstance(node.target, ast.Name):
                    target_id, val_node = node.target.id, node.value
                if target_id not in ("DSNS", "ADMIN_ENVS") or val_node is None:
                    continue
                parsed = ast.literal_eval(val_node)
                if not isinstance(parsed, dict):
                    continue
                for v in parsed.values():
                    if isinstance(v, str) and v:
                        envs.add(v)
                    elif isinstance(v, (tuple, list, set)):
                        for item in v:
                            if isinstance(item, str) and item:
                                envs.add(item)
        except (SyntaxError, ValueError):
            pass
    alts = "|".join(re.escape(name) for name in sorted(envs))
    return re.compile(rf'\bos\.(?:Getenv|LookupEnv)\(\s*["`](?:{alts})["`]\s*\)')


def check_live_enrollment(repo_dir, am_files, merge_base=""):
    inv_dir_abs = os.path.join(repo_dir, parity.INVENTORY_DIR)
    wf_abs = os.path.join(repo_dir, parity.PR_WORKFLOW_SPEC)
    if not (os.path.isdir(inv_dir_abs) and os.path.isfile(wf_abs)):
        return {"name": "pr-live-enrollment", "status": "NOT_CHECKED", "detail": "enrollment specs absent"}

    test_go_files = sorted(f for f in am_files if f.endswith("_test.go"))
    pg_live_gate_re = _load_pg_live_env_regex(repo_dir) if test_go_files else None
    gated_files = {}
    for rel in test_go_files:
        content = _read_head_file(repo_dir, rel) or ""
        is_pg_live = rel.startswith(parity.POSTGRES_STORAGE_PREFIX) and rel.endswith("_live_test.go")
        has_live_gate = bool(
            gate_parity.RE_TEST_FUNC.search(content)
            and ((pg_live_gate_re and pg_live_gate_re.search(content)) or gate_parity.RE_LIVE_HELPER.search(content))
        )
        if is_pg_live or has_live_gate:
            gated_files[rel] = content

    if not gated_files:
        return {"name": "pr-live-enrollment", "status": "PASS", "detail": "no Postgres DSN/live-gated *_test.go added or modified"}

    ls_res = run_git(repo_dir, "ls-tree", "--name-only", "HEAD", f"{parity.INVENTORY_DIR}/")
    inv_files = sorted(line.strip() for line in _split_lf(ls_res.stdout) if line.strip().endswith(".json"))
    enrolled_all, enrolled_readiness, violations, bad_files = set(), set(), [], set()

    for inv_rel in inv_files:
        raw = _read_head_file(repo_dir, inv_rel)
        if raw is None:
            violations.append(f"{inv_rel}: unreadable at HEAD")
            continue
        try:
            data = json.loads(raw)
        except ValueError as exc:
            violations.append(f"{inv_rel}: invalid JSON ({exc})")
            continue
        if isinstance(data, dict):
            enrolled_all.update(data.keys())
            if inv_rel == parity.READINESS_INVENTORY:
                enrolled_readiness.update(data.keys())

    wf_raw = _read_head_file(repo_dir, parity.PR_WORKFLOW_SPEC)
    workflow_paths = parity.parse_workflow_paths(wf_raw) if wf_raw is not None else set()
    if wf_raw is None:
        violations.append(f"{parity.PR_WORKFLOW_SPEC}: unreadable at HEAD")

    enrolled_canonical, canonical_violations = gate_parity.load_canonical_enrollment(repo_dir, run_git, _read_head_file)
    violations.extend(canonical_violations)
    grandfathered = gate_parity.grandfathered_live_tests(repo_dir, merge_base, gated_files, pg_live_gate_re, run_git, parity)

    for rel, content in gated_files.items():
        if rel not in enrolled_canonical and rel not in grandfathered:
            if rel not in enrolled_all:
                violations.append(f"{rel}: DSN/live-gated test is not enrolled in {parity.INVENTORY_DIR}/*.json")
                bad_files.add(rel)
            if rel not in workflow_paths:
                violations.append(f"{rel}: not listed in {parity.PR_WORKFLOW_SPEC}")
                bad_files.add(rel)
        if rel in enrolled_readiness:
            if parity.RE_DIRECT_DISPOSABLE.search(content) and not parity.RE_FAIRNESS_OPT_IN.search(content):
                violations.append(
                    f'{rel}: enrolled in readiness.json but reads ESHU_POSTGRES_DISPOSABLE directly '
                    "without reducerFairnessProofOptIn/ESHU_REDUCER_FAIRNESS_PROOF_DISPOSABLE"
                )
                bad_files.add(rel)

    if violations:
        return {
            "name": "pr-live-enrollment",
            "status": "FAIL",
            "detail": "; ".join(violations),
            "files": sorted(bad_files),
            "reread": [
                parity.PR_WORKFLOW_SPEC,
                ".agents/skills/postgres-rigor/SKILL.md",
                ".agents/skills/code-review/references/proof-matrix.md",
                "docs/public/reference/local-testing.md",
            ],
        }
    gf_note = f" ({len(grandfathered)} grandfathered at merge_base)" if grandfathered else ""
    return {"name": "pr-live-enrollment", "status": "PASS", "detail": f"all {len(gated_files)} gated *_test.go file(s) enrolled{gf_note}"}


def split_diff_by_file(diff_text):
    sections, cur_file, buf = {}, None, []
    for line in _split_lf(diff_text):
        if line.startswith("diff --git "):
            if cur_file and buf:
                sections[cur_file] = "\n".join(buf)
            cur_file, buf = None, [line]
            continue
        if line.startswith("+++ b/"):
            cur_file = line[6:]
        elif line.startswith("--- a/") and cur_file is None:
            cur_file = line[6:]
        buf.append(line)
    if cur_file and buf:
        sections[cur_file] = "\n".join(buf)
    return sections


def check_removed_sql_from_diff(repo_dir, changed_set, file_diffs):
    removed_ctes = {}
    for rel, fdiff in file_diffs.items():
        if rel.endswith(".sql") or (rel.endswith(".go") and not rel.endswith("_test.go")):
            for ident in parity.extract_removed_ctes_for_file(fdiff):
                removed_ctes.setdefault(ident, []).append(rel)

    if not removed_ctes:
        return {"name": "removed-sql-refs", "status": "PASS", "detail": "no removed SQL CTEs"}

    grep_cmd = ["grep", "-n", "-I", "-w", "-F"]
    for ident in sorted(removed_ctes):
        grep_cmd.extend(["-e", ident])
    grep_cmd.extend(["HEAD", "--", "*_test.go"])
    gres = run_git(repo_dir, *grep_cmd)
    if gres.returncode not in (0, 1):
        return {"name": "removed-sql-refs", "status": "FAIL", "detail": f"git grep failed: {gres.stderr.strip()}", "files": [], "reread": []}

    hits, bad_files, file_cache = [], set(), {}
    for line in _split_lf(gres.stdout):
        if not line.startswith("HEAD:"):
            continue
        parts = line[5:].split(":", 2)
        if len(parts) < 3:
            continue
        path, lineno, content = parts
        if path in changed_set:
            continue
        for ident in sorted(removed_ctes):
            if parity.match_removed_cte_hit(repo_dir, path, lineno, ident, content, file_cache, _read_head_file):
                srcs = ", ".join(removed_ctes[ident])
                hits.append(f"{path}:{lineno}: references removed CTE '{ident}' (from {srcs})")
                bad_files.add(path)

    if hits:
        return {
            "name": "removed-sql-refs",
            "status": "FAIL",
            "detail": "; ".join(hits[:5]) + (f" (+{len(hits) - 5} more)" if len(hits) > 5 else ""),
            "files": sorted(bad_files),
            "reread": [".agents/skills/postgres-rigor/SKILL.md", ".agents/skills/executor-preflight/SKILL.md"],
        }
    return {"name": "removed-sql-refs", "status": "PASS", "detail": "no untouched *_test.go references to removed CTEs"}


def check_escape_hatches_from_diff(file_diffs, repo_dir=None):
    hits, bad_files, has_nosec, head_cache = [], set(), False, {}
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
            if not raw.startswith("+"):
                continue
            line, lineno = raw[1:], cur_line
            cur_line += 1
            no_str = RE_STRING_LIT.sub('""', line)
            code_only = RE_STRING_LIT.sub('""', gate_parity.strip_go_line_comments(line))
            found = []
            if RE_T_SKIP.search(line):
                if rel not in head_cache:
                    raw_head = _read_head_file(repo_dir, rel) if repo_dir else None
                    head_cache[rel] = _split_lf(raw_head) if raw_head is not None else None
                if gate_parity.line_has_unwaived_t_skip(line, rel, lineno, head_cache[rel]):
                    found.append("t.Skip(")
            if RE_TIME_SLEEP.search(code_only):
                found.append("time.Sleep(")
            if RE_NOLINT.search(no_str):
                found.append("//nolint")
            if RE_NOSEC.search(no_str):
                found.append("#nosec")
                has_nosec = True
            if found:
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


def check_cited_shas_fast(repo_dir, head_sha, merge_base, body_file, body_text):
    candidates = parity.extract_sha_candidates(body_text)
    stale = []
    for sha, meta in candidates.items():
        if not meta["head_or_commit"] and not re.search(r"[a-f]", sha):
            continue
        if head_sha.startswith(sha) or merge_base.startswith(sha):
            continue
        cat_res = run_git(repo_dir, "cat-file", "-t", sha)
        is_commit_obj = cat_res.returncode == 0 and cat_res.stdout.strip() == "commit"
        is_strong_cite = meta["strong"] and (10 <= len(sha) <= 40)
        if not (is_commit_obj or is_strong_cite):
            continue
        anc_res = run_git(repo_dir, "merge-base", "--is-ancestor", sha, "HEAD")
        if anc_res.returncode != 0:
            reason = (
                f"{sha}: commit exists in repo but is not an ancestor of HEAD (stale/pre-rebase SHA)"
                if is_commit_obj
                else f"{sha}: cited after HEAD/commit/at but does not resolve to an ancestor of HEAD"
            )
            stale.append(reason)
    if stale:
        return {
            "name": "cited-shas",
            "status": "FAIL",
            "detail": "; ".join(stale),
            "files": [body_file],
            "reread": [".agents/skills/executor-preflight/SKILL.md"],
        }
    return {"name": "cited-shas", "status": "PASS", "detail": "all cited commit SHAs are ancestors of HEAD"}


def evaluate(repo_arg=".", base_arg="", mode="push", body_file="", trusted_root=None):
    """Run all static proof-gate checks and return (rc, report_dict, stderr_text)."""
    if trusted_root is None:
        trusted_root = os.environ.get("CLAUDE_PROJECT_DIR") or os.getcwd()
    repo_abs = os.path.realpath(repo_arg)
    rev = run_git(repo_abs, "rev-parse", "--show-toplevel", "--git-common-dir", "HEAD")
    if rev.returncode != 0:
        if run_git(repo_abs, "rev-parse", "--show-toplevel").returncode != 0:
            return 2, None, f"proof-gate: not a git repository: {repo_arg}"
        return 0, {"ok": True, "mode": mode, "skipped": "no HEAD commit"}, ""

    rev_lines = [line.strip() for line in _split_lf(rev.stdout) if line.strip()]
    if len(rev_lines) < 3:
        return 0, {"ok": True, "mode": mode, "skipped": "incomplete git state"}, ""
    repo_dir, common_raw, head_sha = rev_lines[0], rev_lines[1], rev_lines[2]
    common_dir = common_raw if os.path.isabs(common_raw) else os.path.normpath(os.path.join(repo_abs, common_raw))

    base_ref = resolve_base_ref(repo_dir, common_dir, base_arg)
    if not base_ref:
        return 0, {"ok": True, "mode": mode, "skipped": "no base ref resolved"}, ""

    mb_res = run_git(repo_dir, "merge-base", "HEAD", base_ref)
    if mb_res.returncode != 0 or not mb_res.stdout.strip():
        return 0, {"ok": True, "mode": mode, "skipped": f"no merge-base with {base_ref}"}, ""
    merge_base = mb_res.stdout.strip()

    ns_res = run_git(repo_dir, "-c", "core.quotepath=false", "diff", "--name-status", merge_base, "HEAD")
    changed_files, am_files, modified_same_path = [], [], set()
    for line in _split_lf(ns_res.stdout):
        if not line.strip():
            continue
        parts = line.split("\t")
        st, rel = parts[0], parts[-1].strip()
        if not rel:
            continue
        changed_files.append(rel)
        if st.startswith(("A", "M", "R", "C")):
            am_files.append(rel)
        if st == "M":
            modified_same_path.add(rel)

    req_ids, req_triggers = rules.compute_proof_requirements(changed_files)
    body_text, proof_text = "", ""
    if body_file and os.path.isfile(body_file):
        with open(body_file, "r", encoding="utf-8", errors="replace") as fh:
            body_text = fh.read()
        proof_text = rules.extract_proof_section(body_text)

    delegated_gate, checks = "", None
    default_ref = gate_parity.resolve_delegation_ref(repo_dir, trusted_root=trusted_root, run_git_fn=run_git)
    if default_ref:
        checks = gate_parity.run_repo_gate(
            repo_dir,
            base_ref,
            mode,
            proof_text,
            rules.RE_TEST_CMD,
            default_ref=default_ref,
            run_git_fn=run_git,
        )
        if checks is not None:
            delegated_gate = gate_parity.REPO_GATE_REL
            go_files = [f for f in changed_files if f.endswith(".go")]
            file_diffs = {}
            if go_files:
                dres = run_git(repo_dir, "diff", "-U1", merge_base, "HEAD", "--", *go_files)
                if dres.returncode == 0:
                    file_diffs = split_diff_by_file(dres.stdout)
            checks.append(check_escape_hatches_from_diff(file_diffs, repo_dir=repo_dir))
    if checks is None:
        go_sql_files = [f for f in changed_files if f.endswith(".go") or f.endswith(".sql")]
        file_diffs = {}
        if go_sql_files:
            dres = run_git(repo_dir, "diff", "-U1", merge_base, "HEAD", "--", *go_sql_files)
            if dres.returncode == 0:
                file_diffs = split_diff_by_file(dres.stdout)
        checks = [
            check_live_enrollment(repo_dir, am_files, merge_base=merge_base),
            check_removed_sql_from_diff(repo_dir, set(changed_files), file_diffs),
            rules.check_untested_source(
                am_files, mode, proof_text,
                repo_dir=repo_dir, merge_base=merge_base,
                modified_same_path=modified_same_path, run_git_fn=run_git,
            ),
            check_escape_hatches_from_diff(file_diffs, repo_dir=repo_dir),
        ]
    if mode == "pr" and body_file and os.path.isfile(body_file):
        checks.append(check_cited_shas_fast(repo_dir, head_sha, merge_base, body_file, body_text))
        checks.append(rules.check_proof_rows(req_ids, req_triggers, proof_text))
        checks.append(perf_evidence.check_pr_performance_evidence(repo_dir, merge_base, changed_files, body_file, body_text, run_git))

    gate_parity.apply_skip_waivers(checks)

    for chk in checks:
        if chk["status"] == "FAIL":
            existing, has_skill = rules.resolve_reread_paths(repo_dir, chk.get("reread") or [])
            chk["reread"] = existing
            if not has_skill:
                rem = chk.get("remediation") or rules.CHECK_REMEDIATION.get(chk["name"], "")
                if rem:
                    chk["remediation"] = rem

    failures = [c for c in checks if c["status"] == "FAIL"]
    ok = len(failures) == 0
    doc = {
        "ok": ok, "mode": mode, "repo": repo_dir, "base": base_ref,
        "merge_base": merge_base, "head": head_sha, "changed_files": changed_files,
        "proof_requirements": req_ids, "checks": checks, "failures": failures,
    }
    if delegated_gate:
        doc["delegated_repo_gate"] = delegated_gate
    err = "" if ok else rules.format_failure_report(mode, req_ids, failures, repo_dir=repo_dir)
    return (0 if ok else 1), doc, err


def main():
    parser = argparse.ArgumentParser(description="Sub-second static proof gate for git push and PR creation/edits.")
    parser.add_argument("--repo", default=".", help="git repository path (default: .)")
    parser.add_argument("--base", default="", help="base ref (default: auto origin/main|main|origin/master|master)")
    parser.add_argument("--mode", choices=("push", "pr"), default="push", help="gate mode (default: push)")
    parser.add_argument("--body", default="", help="PR body file path (used in pr mode)")
    parser.add_argument("--json", action="store_true", help="emit JSON report on stdout")
    args = parser.parse_args()

    trusted_root = os.environ.get("CLAUDE_PROJECT_DIR") or args.repo
    rc, doc, err = evaluate(args.repo, args.base, args.mode, args.body, trusted_root=trusted_root)
    if args.json and doc is not None:
        print(json.dumps(doc, indent=2))
    elif err:
        sys.stderr.write(err + "\n")
    return rc


if __name__ == "__main__":
    sys.exit(main())
