#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# proof_gate_rules.py - reviewd PR #32 proofreq classification, PR ## Proof
# verification, untested-source check, and failure report formatting.

import os
import re
import sys

_SCRIPT_DIR = os.path.dirname(os.path.realpath(__file__))
if _SCRIPT_DIR not in sys.path:
    sys.path.insert(0, _SCRIPT_DIR)

import proof_gate_parity as gate_parity  # noqa: E402

PROOF_CATALOG = [
    "focused-tests",
    "race",
    "live-postgres",
    "contention",
    "producer-consumer",
    "scaled-perf",
    "contract-golden",
    "ui-runtime",
    "flow-diagram",
]

SOURCE_EXTS = {
    ".go", ".py", ".js", ".ts", ".tsx", ".jsx",
    ".rs", ".java", ".c", ".cc", ".cpp", ".h",
    ".sh", ".sql", ".rb", ".php", ".kt", ".swift",
}
UNTESTED_SOURCE_EXTS = {".go", ".ts", ".tsx", ".js", ".jsx", ".py", ".sh", ".rs"}
JS_EXTS = {".ts", ".tsx", ".js", ".jsx", ".mjs", ".cjs"}
UI_EXTS = {".tsx", ".jsx", ".vue", ".svelte", ".astro", ".css", ".scss", ".sass", ".less"}
UI_DIR_EXTS = {".ts", ".js", ".mjs", ".html"}
UI_DIRS = {"components", "pages", "views", "screens", "layouts", "widgets"}

RE_TEST_CMD = re.compile(
    r"(?i)(?:\b(?:go\s+test|pytest|npm\s+test|pnpm\s+test|yarn\s+test|vitest|jest|playwright|cypress|cargo\s+test|make\s+(?:test|pre-push|pre-pr)|run-tests\.sh)\b"
    r"|bash\s+[^\n]*test[^\s]*\.sh)"
)
RE_FOCUSED_EVIDENCE = re.compile(
    r"(?:\bTest[A-Z][A-Za-z0-9_]*\b|\bPASS\b|\bpassed\b|\bok\s+\S+|\bfocused-tests\b)"
)
RE_PERF_NUM = re.compile(
    r"\b\d+(?:\.\d+)?\s*(?:ms|us|µs|ns|s|KiB|MiB|GiB|KB|MB|GB|%|x|ops(?:/s)?|rows(?:/s)?|qps|rps|allocs(?:/op)?|B/op)\b",
    re.IGNORECASE,
)
RE_PERF_COMPARE = re.compile(r"(?i)\b(?:benchstat|before|after|baseline|delta|budget)\b|->|→")
RE_NOT_APPLICABLE = re.compile(r"(?i)\bnot[_ ]applicable\b|\bN/A\b")
# An honest "this proof was not run" row. Proof that cannot exist before the
# change is deployed (live data, a browser run, scaled load) is stated, never
# invented. reviewd lists such rows as "not shown" and does not fail on them.
RE_NOT_RUN = re.compile(r"(?i)\bnot[_ ]run\b|\bowed after deploy\b")

PROOF_REREAD = {
    "focused-tests": [
        ".agents/skills/code-review/references/proof-matrix.md",
        "docs/public/reference/local-testing.md",
    ],
    "race": [".agents/skills/concurrency-deadlock-rigor/SKILL.md", ".agents/skills/code-review/references/proof-matrix.md"],
    "live-postgres": [
        ".agents/skills/postgres-rigor/SKILL.md",
        "specs/ci-pr-workflows.d/postgres-scheduled-live.yml",
        "docs/public/reference/local-testing.md",
    ],
    "contention": [".agents/skills/concurrency-deadlock-rigor/SKILL.md", ".agents/skills/code-review/references/proof-matrix.md"],
    "producer-consumer": [".agents/skills/correlation-truth/SKILL.md", ".agents/skills/code-review/references/proof-matrix.md"],
    "scaled-perf": [".agents/skills/performance-rigor/SKILL.md", ".agents/skills/code-review/references/proof-matrix.md"],
    "contract-golden": [".agents/skills/contract-rigor/SKILL.md", ".agents/skills/code-review/references/proof-matrix.md"],
    "ui-runtime": [".agents/skills/code-review/references/proof-matrix.md"],
    "flow-diagram": [".agents/skills/code-review/references/proof-matrix.md"],
}

FALLBACK_REREAD_DOCS = (
    "AGENTS.md",
    "CONTRIBUTING.md",
    "docs/public/reference/local-testing.md",
)

CHECK_REMEDIATION = {
    "pr-live-enrollment": (
        "Enroll DSN/live-gated *_test.go files in scripts/lib/postgres_scheduled_inventory.d/*.json "
        "and specs/ci-pr-workflows.d/postgres-scheduled-live.yml "
        "(avoid reading ESHU_POSTGRES_DISPOSABLE directly in readiness.json tests)."
    ),
    "removed-sql-refs": (
        "Update or remove stale references to removed SQL CTEs in untouched *_test.go files."
    ),
    "untested-source-diff": (
        "Add focused unit tests covering the changed package before pushing "
        "(or cite an executed test command in ## Proof for PRs)."
    ),
    "added-escape-hatches": (
        "Remove or justify added Go escape hatches (t.Skip, time.Sleep, //nolint, #nosec) "
        "and fix the underlying test or lint issue."
    ),
    "cited-shas": (
        "Re-run verification at HEAD and update stale or pre-rebase commit SHAs in the PR body."
    ),
    "proof-rows": (
        "Account for every triggered proof requirement in ## Proof with executed command/result, "
        "numeric before/after metrics, an explicit not_applicable reason, or an honest "
        "`<req>: not_run (<what stopped it and where it runs instead>)`."
    ),
    "pr-performance-evidence": (
        "Add one performance marker (`Performance Evidence:`, `Benchmark Evidence:`, or `No-Regression Evidence:`) "
        "and one observability marker (`Observability Evidence:` or `No-Observability-Change:`) to the PR body."
    ),
}

REQ_EVIDENCE_RES = {
    "live-postgres": re.compile(r"(?i)\b(?:live-postgres|ESHU_POSTGRES_(?:TEST_)?DSN|postgres-scheduled|live[- ]postgres|real\s+postgres)\b"),
    "contention": re.compile(r"(?i)\b(?:contention|concurrent\s+workers?|lease\s+contention|backlog\s+contention)\b"),
    "producer-consumer": re.compile(r"(?i)\b(?:producer-consumer|producer[- ]to[- ]consumer|re-ingest(?:ion|ed)?|quiesce[sd]?|golden[- ]corpus|replay\s+proof)\b"),
    "contract-golden": re.compile(r"(?i)\b(?:contract-golden|openapi|factschema|golden|snapshot|contract|skill-lint|parity)\b"),
    "flow-diagram": re.compile(r"(?i)\b(?:flow-diagram|flow\s+diagram|topology\s+(?:unchanged|updated|not\s+changed)|no\s+topology\s+change|architecture\s+record|\.mmd|mermaid)\b"),
    "ui-runtime": re.compile(r"(?i)\b(?:ui-runtime|playwright|cypress|a11y|accessibility|screenshot|real\s+browser|browser\s+e2e)\b"),
}


def has_any(text, *subs):
    return any(sub in text for sub in subs)


def is_doc(lower):
    _, ext = os.path.splitext(lower)
    return ext in (".md", ".markdown", ".rst", ".txt", ".adoc")


def is_behavior_doc(lower):
    return has_any(lower, "prompt", "template", "skill", "agent") or "/modules/" in lower


def is_test(lower, allow_dash_prefix=False):
    base = os.path.basename(lower)
    _, ext = os.path.splitext(base)
    return (
        lower.endswith("_test.go")
        or "/tests/" in lower
        or lower.startswith("tests/")
        or "testdata" in lower
        or "__tests__/" in lower
        or "_test." in base
        or base.startswith("test_")
        or (allow_dash_prefix and base.startswith("test-"))
        or ".test." in base
        or (".spec." in base and ext in JS_EXTS)
    )


def is_source(lower):
    _, ext = os.path.splitext(lower)
    return ext in SOURCE_EXTS and not is_test(lower)


def is_ui_surface(lower):
    if is_test(lower) or is_doc(lower):
        return False
    _, ext = os.path.splitext(lower)
    if ext in UI_EXTS:
        return True
    if ext not in UI_DIR_EXTS:
        return False
    dir_part = os.path.dirname(lower)
    return bool(dir_part) and any(seg in UI_DIRS for seg in dir_part.split("/"))


def is_api_surface(lower):
    if (
        "mcp" in lower
        or "httpapi" in lower
        or "/api/" in lower
        or lower.startswith("api/")
        or "/routes/" in lower
        or has_any(lower, "_router", "router_", "routes.go", "routes.ts", "routes.py")
    ):
        return True
    return "handler" in lower and has_any(lower, "query", "api", "http")


def compute_proof_requirements(changed):
    triggers = {}

    def add(req_id, path):
        triggers.setdefault(req_id, []).append(path)

    for f in changed:
        lower = f.lower()
        if is_doc(lower):
            if is_behavior_doc(lower):
                add("focused-tests", f)
                add("contract-golden", f)
            continue
        if is_source(lower) or is_test(lower):
            add("focused-tests", f)
        postgres = has_any(lower, "postgres", "migration") or lower.endswith(".sql")
        queueish = has_any(lower, "queue", "claim", "lease", "reducer", "projector")
        racey = queueish or has_any(lower, "poller", "worker", "concurr")
        hot = has_any(lower, "reducer", "projector", "materializ", "cypher", "queryplan", "storage/", "ingester")
        flow = has_any(lower, "queue", "reducer", "projector", "ingester", "pipeline", ".github/workflows/")
        if postgres:
            add("live-postgres", f)
        if racey:
            add("race", f)
        if queueish:
            add("contention", f)
        if has_any(lower, "enqueue", "reducer", "projector", "ingester", "projection"):
            add("producer-consumer", f)
        if hot:
            add("scaled-perf", f)
        if has_any(lower, "openapi", "schema", "golden", "snapshot", "serial") or is_api_surface(lower):
            add("contract-golden", f)
        if flow:
            add("flow-diagram", f)
        if is_ui_surface(lower):
            add("ui-runtime", f)

    ordered = [req_id for req_id in PROOF_CATALOG if req_id in triggers]
    return ordered, {req_id: sorted(set(triggers[req_id])) for req_id in ordered}


def _norm_stem(path_low):
    base = os.path.basename(path_low)
    stem, _ = os.path.splitext(base)
    for suf in ("_live_test", "_bench_test", "_test", ".test", ".spec"):
        if stem.endswith(suf):
            stem = stem[: -len(suf)]
            break
    for pre in ("test_", "test-"):
        if stem.startswith(pre):
            stem = stem[len(pre) :]
            break
    return stem.replace("_", "-")


def _stem_matches(s_stem, t_stem):
    if not s_stem or not t_stem:
        return False
    if s_stem == t_stem:
        return True
    if len(t_stem) >= 3 and s_stem.startswith(t_stem + "-"):
        return True
    return len(s_stem) >= 3 and t_stem.startswith(s_stem + "-")


def _test_covers_source(src_low, test_low):
    src_dir = os.path.dirname(src_low)
    test_dir = os.path.dirname(test_low)
    if src_dir == test_dir:
        return True
    child_test_dirs = (
        ("tests", "__tests__", "testdata")
        if not src_dir
        else (f"{src_dir}/tests", f"{src_dir}/__tests__", f"{src_dir}/testdata")
    )
    if test_dir in child_test_dirs:
        return True
    s_stem = _norm_stem(src_low)
    t_stem = _norm_stem(test_low)
    if src_dir:
        src_parent = os.path.dirname(src_dir)
        sibling_dirs = (
            ("", "tests", "__tests__")
            if not src_parent
            else (src_parent, f"{src_parent}/tests", f"{src_parent}/__tests__")
        )
        if test_dir in sibling_dirs and _stem_matches(s_stem, t_stem):
            return True
    if ("/tests/" in test_low or test_low.startswith("tests/")) and _stem_matches(s_stem, t_stem):
        return True
    return False


def _is_js_test_support(lower):
    _, ext = os.path.splitext(lower)
    return ext in JS_EXTS and (lower.startswith("test/") or "/test/" in lower)


def check_untested_source(changed_files, mode, proof_text, repo_dir="", merge_base="", modified_same_path=None, run_git_fn=None):
    source_files, test_files = [], []
    for f in changed_files:
        lower = f.lower()
        if is_test(lower, allow_dash_prefix=True):
            test_files.append(f)
            continue
        if _is_js_test_support(lower) or gate_parity.RE_GEN_READINESS_LIB.fullmatch(f):
            continue
        _, ext = os.path.splitext(lower)
        if ext in UNTESTED_SOURCE_EXTS:
            source_files.append(f)

    if not source_files:
        return {"name": "untested-source-diff", "status": "PASS", "detail": f"0 source, {len(test_files)} test file(s)"}
    changed_set = set(changed_files)
    lockstep_paired = (gate_parity.LOCKSTEP_MANIFEST_TXT in changed_set) and (
        gate_parity.LOCKSTEP_GENERATOR_SH not in changed_set
        or any(_test_covers_source(gate_parity.LOCKSTEP_GENERATOR_SH.lower(), tst.lower()) for tst in test_files)
    )
    uncovered = [
        src for src in source_files
        if not any(_test_covers_source(src.lower(), tst.lower()) for tst in test_files)
        and not (src == gate_parity.LOCKSTEP_GENERATED_GO and lockstep_paired)
    ]
    if uncovered and repo_dir and merge_base and modified_same_path and run_git_fn:
        uncovered = gate_parity.filter_non_behavioral_uncovered(
            repo_dir, merge_base, uncovered, modified_same_path, run_git_fn
        )
    if not uncovered:
        return {"name": "untested-source-diff", "status": "PASS", "detail": f"{len(source_files)} source, {len(test_files)} matching test file(s)"}
    if os.environ.get("ESHU_PROOF_GATE_ALLOW_NO_TEST_DIFF") == "1":
        return {"name": "untested-source-diff", "status": "PASS", "detail": "waived via ESHU_PROOF_GATE_ALLOW_NO_TEST_DIFF=1"}
    if mode == "pr" and proof_text and RE_TEST_CMD.search(proof_text):
        return {"name": "untested-source-diff", "status": "PASS", "detail": "executed test command cited in ## Proof"}

    reread = [".agents/skills/code-review/references/proof-matrix.md"]
    if any(f.lower().endswith(".go") for f in uncovered):
        reread.append(".agents/skills/golang-engineering/SKILL.md")
    reread.append("docs/public/reference/local-testing.md")
    hint = (
        "add/update a matching test file in the same package/directory (or set ESHU_PROOF_GATE_ALLOW_NO_TEST_DIFF=1 if genuinely untestable)"
        if mode == "push"
        else "add/update a matching test file or cite an executed test command in ## Proof"
    )
    return {
        "name": "untested-source-diff",
        "status": "FAIL",
        "detail": f"{len(uncovered)} source file(s) changed without a matching test file; {hint}",
        "files": sorted(uncovered),
        "reread": reread,
    }


def extract_proof_section(body_text):
    lines = body_text.splitlines()
    start, level = None, 2
    for idx, line in enumerate(lines):
        m = re.match(r"^\s*(#{2,3})\s+(?:Proof|Verification|Testing|Test\s+plan)\b", line, re.IGNORECASE)
        if m:
            start, level = idx + 1, len(m.group(1))
            break
    if start is not None:
        out = []
        hdr_re = re.compile(rf"^\s*#{{1,{level}}}\s+")
        for line in lines[start:]:
            if hdr_re.match(line):
                break
            out.append(line)
        return "\n".join(out)
    return "\n".join(line for line in lines if re.match(r"^\s*\|\s*Proof\s*\|", line, re.IGNORECASE))


def not_run_row(req_id, proof_text):
    """Return (has_reason, bare_lines) for `<req_id>: not_run (<reason>)` lines.

    A reason is at least three words once the id and the marker are removed, so
    `race: not_run` is a bare line. The bare lines are returned so the caller can
    take them out of the text it searches for evidence: a row that only names
    the requirement must not count as evidence for it.
    """
    id_re = re.compile(rf"(?i)\b{re.escape(req_id)}\b")
    bare = []
    for line in proof_text.splitlines():
        if not id_re.search(line) or not RE_NOT_RUN.search(line):
            continue
        rest = RE_NOT_RUN.sub(" ", id_re.sub(" ", line))
        if len(re.findall(r"[A-Za-z]{3,}", rest)) >= 3:
            return True, []
        bare.append(line)
    return False, bare


def requirement_satisfied(req_id, proof_text):
    if not proof_text.strip():
        return False, "missing ## Proof section"
    has_reason, bare = not_run_row(req_id, proof_text)
    if has_reason:
        return True, ""
    if bare:
        proof_text = "\n".join(ln for ln in proof_text.splitlines() if ln not in bare)
    ok, why = _evidence_satisfied(req_id, proof_text)
    if not ok and bare:
        return False, f"`{req_id}` is marked not_run but needs a reason: say what stopped it and where it runs instead (CI lane, or owed after deploy)"
    return ok, why


def _evidence_satisfied(req_id, proof_text):
    if req_id == "focused-tests":
        if RE_TEST_CMD.search(proof_text) or RE_FOCUSED_EVIDENCE.search(proof_text):
            return True, ""
        return False, "cite an executed test command, test name, or result in ## Proof"
    if req_id == "race":
        if "-race" in proof_text:
            return True, ""
        if re.search(r"(?i)\brace\b[^\n]*(?:not[_ ]applicable|n/a)|(?:not[_ ]applicable|n/a)[^\n]*\brace\b", proof_text):
            return True, ""
        return False, "cite `-race` test run, explicit `race: not_applicable (<reason>)`, or `race: not_run (<reason>)` in ## Proof"
    if req_id == "scaled-perf":
        nums = RE_PERF_NUM.findall(proof_text)
        if len(nums) >= 2 or (len(nums) >= 1 and RE_PERF_COMPARE.search(proof_text)):
            return True, ""
        if re.search(r"(?i)(?:scaled-perf|perf|scale)[^\n]*(?:not[_ ]applicable|n/a)|(?:not[_ ]applicable|n/a)[^\n]*(?:scaled-perf|perf|scale)", proof_text):
            return True, ""
        return False, "cite numeric before/after measurements with units (or `scaled-perf: not_applicable (<reason>)` / `scaled-perf: not_run (<reason>)`) in ## Proof"
    pat = REQ_EVIDENCE_RES.get(req_id)
    if pat and pat.search(proof_text):
        return True, ""
    if re.search(rf"(?i)\b{re.escape(req_id)}\b", proof_text) and RE_NOT_APPLICABLE.search(proof_text):
        return True, ""
    return False, f"account for `{req_id}` with proof evidence, a `not_applicable` reason, or `{req_id}: not_run (<reason>)` in ## Proof"


def check_proof_rows(req_ids, req_triggers, proof_text):
    if not req_ids:
        return {"name": "proof-rows", "status": "PASS", "detail": "no proof requirements triggered"}
    missing, bad_files, reread = [], set(), []
    for req_id in req_ids:
        ok, why = requirement_satisfied(req_id, proof_text)
        if not ok:
            trig = req_triggers.get(req_id, [])
            trig_s = ", ".join(trig[:3]) + (f" (+{len(trig) - 3})" if len(trig) > 3 else "")
            missing.append(f"`{req_id}` (triggered by {trig_s}): {why}")
            bad_files.update(trig)
            for p in PROOF_REREAD.get(req_id, []):
                if p not in reread:
                    reread.append(p)
    if missing:
        return {
            "name": "proof-rows",
            "status": "FAIL",
            "detail": "; ".join(missing),
            "files": sorted(bad_files),
            "reread": reread or [".agents/skills/code-review/references/proof-matrix.md"],
        }
    return {"name": "proof-rows", "status": "PASS", "detail": f"all {len(req_ids)} proof requirement(s) accounted for in ## Proof"}


def resolve_reread_paths(repo_dir, candidates):
    """Return (existing_paths, has_skill_doc) filtered to paths present in repo_dir."""
    if not repo_dir:
        return [], False
    existing = []
    for rel in candidates:
        if rel and rel not in existing and os.path.exists(os.path.join(repo_dir, rel)):
            existing.append(rel)
    has_skill = any(p.startswith(".agents/skills/") for p in existing)
    if not has_skill:
        for rel in FALLBACK_REREAD_DOCS:
            if rel not in existing and os.path.exists(os.path.join(repo_dir, rel)):
                existing.append(rel)
    return existing, has_skill


def format_failure_report(mode, req_ids, failures, repo_dir=""):
    lines = [f"proof-gate ({mode}): BLOCKED — {len(failures)} static check(s) failed"]
    if req_ids:
        lines.append("Triggered proofreq IDs: " + ", ".join(req_ids))
    raw_reread, remediations = [], []
    for f in failures:
        lines.append(f"  - [{f['name']}] {f['detail']}")
        if f.get("files"):
            shown = ", ".join(f["files"][:5])
            extra = f" (+{len(f['files']) - 5} more)" if len(f["files"]) > 5 else ""
            lines.append(f"      triggered by: {shown}{extra}")
        for p in f.get("reread") or []:
            if p not in raw_reread:
                raw_reread.append(p)
        rem = f.get("remediation")
        if rem and rem not in remediations:
            remediations.append(rem)
    if repo_dir:
        reread, has_skill = resolve_reread_paths(repo_dir, raw_reread)
    else:
        reread = raw_reread
        has_skill = any(p.startswith(".agents/skills/") for p in reread)
    if not has_skill:
        for f in failures:
            rem = f.get("remediation") or CHECK_REMEDIATION.get(f["name"], "")
            if rem and rem not in remediations:
                remediations.append(rem)
    if remediations:
        lines.append("Remediation:")
        for rem in remediations:
            lines.append(f"  - {rem}")
    if reread:
        lines.append("Re-read before retrying:")
        for p in reread:
            lines.append(f"  - {p}")
    return "\n".join(lines)
