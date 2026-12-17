#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# preflight_reviewd_parity.py - deterministic reviewd-parity checks invoked by
# preflight.sh: pr-live-enrollment, cited-shas, and removed-sql-refs.
#
# Emits NUL-delimited 4-tuples (name, status, detail, full) on stdout so
# preflight.sh can emit one-line table rows and route multiline FAIL details to
# stderr without fragile text splitting.

import argparse
import json
import os
import re
import subprocess
import sys

sys.dont_write_bytecode = True
_SCRIPT_DIR = os.path.dirname(os.path.realpath(__file__))
if _SCRIPT_DIR not in sys.path:
    sys.path.insert(0, _SCRIPT_DIR)

import proof_gate_parity as gate_parity  # noqa: E402

INVENTORY_DIR = "scripts/lib/postgres_scheduled_inventory.d"
READINESS_INVENTORY = f"{INVENTORY_DIR}/readiness.json"
PR_WORKFLOW_SPEC = "specs/ci-pr-workflows.d/postgres-scheduled-live.yml"
POSTGRES_STORAGE_PREFIX = "go/internal/storage/postgres/"

# CTE extraction regexes on comment-stripped removed diff hunks.
RE_WITH_UPPER = re.compile(r"\bWITH\s+(?:RECURSIVE\s+)?([A-Za-z_][A-Za-z0-9_]*)\s+AS\b")
RE_WITH_PAREN = re.compile(
    r"(?i:\bwith\s+(?:recursive\s+)?)([A-Za-z_][A-Za-z0-9_]*)(?i:\s+as(?:\s+(?:not\s+)?materialized)?)\s*\("
)
RE_COMMA_CTE = re.compile(
    r",\s*([A-Za-z_][A-Za-z0-9_]*)(?i:\s+as(?:\s+(?:not\s+)?materialized)?)\s*\("
)

# Disposable env trap regexes for readiness.json-enrolled live tests.
RE_DIRECT_DISPOSABLE = re.compile(r'\bos\.(?:Getenv|LookupEnv)\(\s*"ESHU_POSTGRES_DISPOSABLE"\s*\)')
RE_FAIRNESS_OPT_IN = re.compile(
    r"\b(?:reducerFairnessProofOptIn|ESHU_REDUCER_FAIRNESS_PROOF_DISPOSABLE)\b"
)

# PR body SHA citation regexes (hex group stays strictly lowercase).
RE_URL = re.compile(r"""https?://[^\s`'">)\]]+""")
RE_DIGEST = re.compile(r"(?i:\b(?:body_sha256|sha256|sha512|sha1|digest))\s*[:=]\s*`?[0-9a-fA-F]+`?")
RE_LONG_HEX = re.compile(r"(?<![0-9a-fA-F])[0-9a-fA-F]{41,}(?![0-9a-fA-F])")
RE_HEAD_COMMIT = re.compile(r"(?i:\b(?:HEAD|commit)\b)\s*[:=@]?\s*`?([0-9a-f]{7,40})`?(?![0-9a-fA-F])")
RE_AT_SHA = re.compile(r"(?i:\bat)\s+`?([0-9a-f]{7,40})`?(?![0-9a-fA-F])")
RE_SHA_LABEL = re.compile(r"(?i:\bSHA\b)\s*[:=@]?\s*`?([0-9a-f]{7,40})`?(?![0-9a-fA-F])")
RE_AT_SIGN = re.compile(r"@([0-9a-f]{7,40})(?![0-9a-fA-F])")
RE_BACKTICK_HEX = re.compile(r"`([0-9a-f]{7,40})`")


def run_git(repo_dir, *args):
    res = subprocess.run(
        ["git", "-C", repo_dir, *args],
        capture_output=True,
        check=False,
    )
    return subprocess.CompletedProcess(
        res.args,
        res.returncode,
        res.stdout.decode("utf-8", errors="replace"),
        res.stderr.decode("utf-8", errors="replace"),
    )


def _split_lf(text):
    """Split strictly on LF (matching git line numbering), stripping trailing CR per line."""
    lines = text.split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    return [ln[:-1] if ln.endswith("\r") else ln for ln in lines]


def resolve_merge_base(repo_dir, base_ref):
    if not base_ref:
        return None, "pass --base (neither origin/main nor main resolves)"
    if gate_parity.should_prefer_origin_base(repo_dir, base_ref, run_git):
        base_ref = f"origin/{base_ref}"
    res = run_git(repo_dir, "merge-base", "HEAD", base_ref)
    if res.returncode != 0 or not res.stdout.strip():
        return None, f"pass --base (no merge-base with {base_ref})"
    return res.stdout.strip(), None


def git_show_head(repo_dir, rel_path):
    res = run_git(repo_dir, "show", f"HEAD:{rel_path}")
    if res.returncode != 0:
        return None
    return res.stdout


def parse_workflow_paths(yaml_text):
    paths = set()
    in_paths = False
    paths_indent = 0
    for raw in _split_lf(yaml_text):
        stripped = raw.strip()
        if not stripped or stripped.startswith("#"):
            continue
        indent = len(raw) - len(raw.lstrip(" "))
        if in_paths:
            if stripped.startswith("-"):
                item = stripped[1:].strip()
                if " #" in item:
                    item = item.split(" #", 1)[0].strip()
                if len(item) >= 2 and item[0] == item[-1] and item[0] in ("'", '"'):
                    item = item[1:-1]
                if item:
                    paths.add(item)
                continue
            if indent <= paths_indent:
                in_paths = False
        if re.match(r"^paths\s*:\s*$", stripped):
            in_paths = True
            paths_indent = indent
    return paths


def check_pr_live_enrollment(repo_dir, base_ref):
    inv_dir_abs = os.path.join(repo_dir, INVENTORY_DIR)
    wf_abs = os.path.join(repo_dir, PR_WORKFLOW_SPEC)
    if not (os.path.isdir(inv_dir_abs) and os.path.isfile(wf_abs)):
        return ("pr-live-enrollment", "NOT_CHECKED", "postgres-scheduled enrollment specs not present", "")

    merge_base, err = resolve_merge_base(repo_dir, base_ref)
    if err:
        return ("pr-live-enrollment", "NOT_CHECKED", err, "")

    diff_res = run_git(repo_dir, "diff", "--name-only", "--diff-filter=AM", merge_base, "HEAD")
    if diff_res.returncode != 0:
        return ("pr-live-enrollment", "FAIL", f"git diff failed: {diff_res.stderr.strip()}", diff_res.stderr.strip())

    live_files = sorted(
        line.strip()
        for line in _split_lf(diff_res.stdout)
        if line.strip().startswith(POSTGRES_STORAGE_PREFIX) and line.strip().endswith("_live_test.go")
    )
    if not live_files:
        return (
            "pr-live-enrollment",
            "PASS",
            f"no go/internal/storage/postgres/**/*_live_test.go added or modified since {merge_base[:12]}",
            "",
        )

    ls_res = run_git(repo_dir, "ls-tree", "--name-only", "HEAD", f"{INVENTORY_DIR}/")
    inv_files = sorted(
        line.strip()
        for line in _split_lf(ls_res.stdout)
        if line.strip().endswith(".json")
    )

    enrolled_all = set()
    enrolled_readiness = set()
    violations = []

    for inv_rel in inv_files:
        raw = git_show_head(repo_dir, inv_rel)
        if raw is None:
            violations.append(f"{inv_rel}: unreadable at HEAD")
            continue
        try:
            data = json.loads(raw)
        except ValueError as exc:
            violations.append(f"{inv_rel}: invalid JSON ({exc})")
            continue
        if isinstance(data, dict):
            keys = set(data.keys())
            enrolled_all.update(keys)
            if inv_rel == READINESS_INVENTORY:
                enrolled_readiness.update(keys)

    wf_raw = git_show_head(repo_dir, PR_WORKFLOW_SPEC)
    if wf_raw is None:
        violations.append(f"{PR_WORKFLOW_SPEC}: unreadable at HEAD")
        workflow_paths = set()
    else:
        workflow_paths = parse_workflow_paths(wf_raw)

    enrolled_canonical, canonical_violations = gate_parity.load_canonical_enrollment(repo_dir, run_git, git_show_head)
    violations.extend(canonical_violations)

    for rel in live_files:
        if rel not in enrolled_canonical:
            if rel not in enrolled_all:
                violations.append(f"{rel}: not enrolled in {INVENTORY_DIR}/*.json")
            if rel not in workflow_paths:
                violations.append(f"{rel}: not listed in {PR_WORKFLOW_SPEC}")
        if rel in enrolled_readiness:
            content = git_show_head(repo_dir, rel) or ""
            if RE_DIRECT_DISPOSABLE.search(content) and not RE_FAIRNESS_OPT_IN.search(content):
                violations.append(
                    f'{rel}: enrolled in readiness.json but checks os.Getenv("ESHU_POSTGRES_DISPOSABLE") directly '
                    "without reducerFairnessProofOptIn or ESHU_REDUCER_FAIRNESS_PROOF_DISPOSABLE "
                    "(Run readiness proofs leaves ESHU_POSTGRES_DISPOSABLE unset)"
                )

    if violations:
        summary = "; ".join(violations[:3])
        if len(violations) > 3:
            summary += f" (+{len(violations) - 3} more)"
        return ("pr-live-enrollment", "FAIL", summary, "\n".join(violations))

    return (
        "pr-live-enrollment",
        "PASS",
        f"all {len(live_files)} changed postgres *_live_test.go file(s) enrolled in inventory and PR workflow",
        "",
    )


def extract_sha_candidates(body_text):
    cleaned = RE_URL.sub(" ", body_text)
    cleaned = RE_DIGEST.sub(" ", cleaned)
    cleaned = RE_LONG_HEX.sub(" ", cleaned)

    candidates = {}

    def record(sha, strong, head_or_commit):
        entry = candidates.get(sha)
        if entry is None:
            candidates[sha] = {"strong": strong, "head_or_commit": head_or_commit}
        else:
            entry["strong"] = entry["strong"] or strong
            entry["head_or_commit"] = entry["head_or_commit"] or head_or_commit

    for m in RE_HEAD_COMMIT.finditer(cleaned):
        record(m.group(1), strong=True, head_or_commit=True)
    for m in RE_AT_SHA.finditer(cleaned):
        record(m.group(1), strong=True, head_or_commit=False)
    for m in RE_SHA_LABEL.finditer(cleaned):
        record(m.group(1), strong=False, head_or_commit=False)
    for m in RE_AT_SIGN.finditer(cleaned):
        record(m.group(1), strong=False, head_or_commit=False)
    for m in RE_BACKTICK_HEX.finditer(cleaned):
        record(m.group(1), strong=False, head_or_commit=False)

    return candidates


def check_cited_shas(repo_dir, base_ref, body_file):
    if not body_file:
        return ("cited-shas", "NOT_CHECKED", "no --body provided", "")

    merge_base, err = resolve_merge_base(repo_dir, base_ref)
    if err:
        return ("cited-shas", "NOT_CHECKED", err, "")

    try:
        with open(body_file, "r", encoding="utf-8", errors="replace") as fh:
            body_text = fh.read()
    except OSError as exc:
        return ("cited-shas", "FAIL", f"cannot read body file: {exc}", str(exc))

    candidates = extract_sha_candidates(body_text)
    checked = 0
    stale = []

    for sha, meta in candidates.items():
        if not meta["head_or_commit"] and not re.search(r"[a-f]", sha):
            continue
        cat_res = run_git(repo_dir, "cat-file", "-t", sha)
        is_commit_obj = cat_res.returncode == 0 and cat_res.stdout.strip() == "commit"
        is_strong_cite = meta["strong"] and (10 <= len(sha) <= 40)
        if not (is_commit_obj or is_strong_cite):
            continue
        checked += 1
        anc_res = run_git(repo_dir, "merge-base", "--is-ancestor", sha, "HEAD")
        if anc_res.returncode != 0:
            if is_commit_obj:
                reason = f"{sha}: commit exists in repo but is not an ancestor of HEAD (stale/pre-rebase SHA)"
            else:
                reason = f"{sha}: cited after HEAD/commit/at but does not resolve to an ancestor of HEAD"
            stale.append((sha, reason))

    if stale:
        shas = ", ".join(s for s, _ in stale)
        return (
            "cited-shas",
            "FAIL",
            f"stale non-ancestor commit SHA(s) cited in PR body: {shas}",
            "\n".join(reason for _, reason in stale),
        )

    return (
        "cited-shas",
        "PASS",
        f"checked {checked} cited commit SHA(s) against HEAD (base {merge_base[:12]}), all ancestors",
        "",
    )


def strip_line_comment(line):
    stripped = line.lstrip()
    if stripped.startswith("//") or stripped.startswith("--"):
        return ""
    return line


def line_ends_with_comma(line):
    cleaned = strip_line_comment(line).rstrip()
    # Allow Go string-concatenation lines like `")," +` or `"),`
    cleaned = cleaned.rstrip("+ \t\"'`")
    return cleaned.endswith(",")


def extract_removed_ctes_for_file(diff_text):
    removed_hunks = []
    current_removed = []
    added_lines = []
    prev_context_comma = False

    for line in _split_lf(diff_text):
        if line.startswith("@@"):
            if current_removed:
                removed_hunks.append(current_removed)
                current_removed = []
            prev_context_comma = False
            continue
        if line.startswith("---") or line.startswith("+++"):
            continue
        if line.startswith("-"):
            if not current_removed and prev_context_comma:
                current_removed.append(",")
            current_removed.append(strip_line_comment(line[1:]))
            prev_context_comma = False
        elif line.startswith("+"):
            if current_removed:
                removed_hunks.append(current_removed)
                current_removed = []
            added_lines.append(line[1:])
        else:
            if current_removed:
                removed_hunks.append(current_removed)
                current_removed = []
            prev_context_comma = line_ends_with_comma(line[1:] if line.startswith(" ") else line)
    if current_removed:
        removed_hunks.append(current_removed)

    added_text = "\n".join(added_lines)
    removed_names = []
    seen = set()

    for hunk in removed_hunks:
        text = "\n".join(hunk)
        for regex in (RE_WITH_UPPER, RE_WITH_PAREN, RE_COMMA_CTE):
            for m in regex.finditer(text):
                ident = m.group(1)
                if ident.upper() in ("RECURSIVE", "NOT", "MATERIALIZED"):
                    continue
                if ident in seen:
                    continue
                if not re.search(rf"\b{re.escape(ident)}\b", added_text):
                    seen.add(ident)
                    removed_names.append(ident)
    return removed_names


def matches_removed_cte_ref(ident, content):
    """Return True when an untouched *_test.go line references removed CTE ident.

    Compound snake_case CTE names (`"_" in ident`) match by word boundary.
    Single-word CTE names (like `hb` or `leased`) skip comment-only lines and
    match explicit CTE definitions (`<ident> AS (`), case-insensitive SQL
    relation clauses (`from|join|update|into|table <ident>` and comma-separated
    `from|join` relation lists before `where|set|values|returning|order|group|
    having|limit`), or 2/3/4-arg `(Not)Contains(..., "<ident>")` assertions so
    Go variables, comments, and SQL state literals (`'leased'`) do not
    false-positive.
    """
    esc = re.escape(ident)
    if "_" in ident:
        return bool(re.search(rf"\b{esc}\b", content))
    if content.lstrip().startswith(("//", "/*", "*")):
        return False
    return bool(
        re.search(rf"(?i)\b{esc}\s+AS(?:\s+(?:NOT\s+)?MATERIALIZED)?\s*\(", content)
        or re.search(rf'(?i)\b(?:from|join|update|into|table)\s+"?{esc}\b', content)
        or re.search(
            rf'(?i)\b(?:from|join)\b(?:(?!\b(?:where|set|values|returning|order|group|having|limit)\b)[^\n])*?,\s*"?{esc}\b',
            content,
        )
        or re.search(rf'\b(?:Not)?Contains\([^\n]*,\s*[`"]\s*{esc}\s*[`"]\s*[,)]', content)
    )


def check_removed_sql_refs(repo_dir, base_ref):
    merge_base, err = resolve_merge_base(repo_dir, base_ref)
    if err:
        return ("removed-sql-refs", "NOT_CHECKED", err, "")

    diff_names = run_git(repo_dir, "diff", "--name-only", merge_base, "HEAD")
    if diff_names.returncode != 0:
        return ("removed-sql-refs", "FAIL", f"git diff failed: {diff_names.stderr.strip()}", diff_names.stderr.strip())

    changed_files = {line.strip() for line in _split_lf(diff_names.stdout) if line.strip()}
    target_files = sorted(
        f for f in changed_files if f.endswith(".sql") or (f.endswith(".go") and not f.endswith("_test.go"))
    )
    if not target_files:
        return ("removed-sql-refs", "PASS", "no non-test .go or .sql files changed", "")

    removed_ctes = {}
    for rel in target_files:
        dres = run_git(repo_dir, "diff", "-U1", merge_base, "HEAD", "--", rel)
        if dres.returncode != 0:
            continue
        for ident in extract_removed_ctes_for_file(dres.stdout):
            removed_ctes.setdefault(ident, []).append(rel)

    if not removed_ctes:
        return (
            "removed-sql-refs",
            "PASS",
            f"scanned {len(target_files)} changed non-test .go/.sql file(s), no removed SQL CTEs",
            "",
        )

    grep_cmd = ["grep", "-n", "-I", "-w", "-F"]
    for ident in sorted(removed_ctes):
        grep_cmd.extend(["-e", ident])
    grep_cmd.extend(["HEAD", "--", "*_test.go"])
    gres = run_git(repo_dir, *grep_cmd)
    if gres.returncode not in (0, 1):
        return ("removed-sql-refs", "FAIL", f"git grep failed: {gres.stderr.strip()}", gres.stderr.strip())

    hits = []
    hit_locs = []
    for line in _split_lf(gres.stdout):
        if not line.startswith("HEAD:"):
            continue
        rest = line[len("HEAD:") :]
        parts = rest.split(":", 2)
        if len(parts) < 3:
            continue
        path, lineno, content = parts
        if path in changed_files:
            continue
        matched = [ident for ident in sorted(removed_ctes) if matches_removed_cte_ref(ident, content)]
        if not matched:
            continue
        for ident in matched:
            srcs = ", ".join(removed_ctes[ident])
            hits.append(f"{path}:{lineno}: references removed CTE '{ident}' (from {srcs}): {content.strip()}")
            hit_locs.append(f"{path}:{lineno}({ident})")

    if hits:
        summary = "untouched *_test.go still references removed SQL CTE(s): " + ", ".join(hit_locs[:4])
        if len(hit_locs) > 4:
            summary += f" (+{len(hit_locs) - 4} more)"
        return ("removed-sql-refs", "FAIL", summary, "\n".join(hits))

    cte_list = ", ".join(sorted(removed_ctes))
    return (
        "removed-sql-refs",
        "PASS",
        f"checked {len(removed_ctes)} removed SQL CTE(s) ({cte_list}), no untouched *_test.go references",
        "",
    )


def main():
    parser = argparse.ArgumentParser(description="reviewd-parity checks for preflight.sh")
    parser.add_argument("--repo", required=True, help="git repository root")
    parser.add_argument("--base", default="", help="resolved base ref (empty if unavailable)")
    parser.add_argument("--body", default="", help="optional PR/issue body file")
    args = parser.parse_args()

    results = [
        check_pr_live_enrollment(args.repo, args.base),
        check_cited_shas(args.repo, args.base, args.body),
        check_removed_sql_refs(args.repo, args.base),
    ]

    out = sys.stdout
    for name, status, detail, full in results:
        for field in (name, status, detail, full):
            out.write(field.replace("\x00", ""))
            out.write("\x00")
    out.flush()
    return 0


if __name__ == "__main__":
    sys.exit(main())
