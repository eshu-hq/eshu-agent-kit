#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# proof_gate_perf_evidence.py - static PR-body Performance/Observability
# evidence marker check mirroring eshu's scripts/verify-performance-evidence.sh.
# Pure Python (zero target-repo execution), so it runs safely under both repo
# and KIT_GLOBAL_HOOK=1 global installs whenever the repo carries
# scripts/verify-performance-evidence.sh at HEAD.

import re

VERIFY_SCRIPT_REL = "scripts/verify-performance-evidence.sh"

HOT_PREFIXES = (
    "go/internal/storage/cypher/",
    "go/internal/storage/neo4j/",
    "go/internal/storage/postgres/",
    "go/internal/collector/",
    "go/internal/graph/",
    "go/internal/projector/",
    "go/internal/reducer/",
    "go/internal/queue/",
    "go/internal/runtime/",
    "go/internal/workflow/",
    "go/cmd/bootstrap-index/",
    "go/cmd/ingester/",
    "go/cmd/reducer/",
)
RE_COLLECTOR_CMD = re.compile(r"^go/cmd/collector-[^/]+/.*\.go$")
RE_DOCKER_COMPOSE = re.compile(r"^docker-compose[^/]*\.ya?ml$")
RE_HELM_CONFIG = re.compile(r"^deploy/helm/eshu/.*\.ya?ml$")
LIVE_GATE_COORD_FILES = frozenset({
    "scripts/lib/live-gate-lock.sh",
    "scripts/lib/golden-corpus-keep-marker.sh",
})

RE_HOT_CONTENT = (
    re.compile(r"(?:^|[^A-Za-z])(?:MATCH|MERGE|UNWIND|DETACH DELETE|CREATE)(?:[^A-Za-z]|$)"),
    re.compile(
        r"\b(?:ClaimBatch|ClaimLease|LeaseTTL|Heartbeat|MaxConcurrent|Worker|Workers|"
        r"BatchSize|ExecuteGroup|ExecuteWrite|SKIP LOCKED|ON CONFLICT)\b"
    ),
    re.compile(r"\b(?:errgroup|semaphore|WaitGroup|Mutex|RWMutex|chan|goroutine)\b"),
    re.compile(r"\bgo[ \t]+func[ \t]*\("),
)
RE_RUNTIME_CFG_CONTENT = re.compile(
    r"\b(?:ESHU_GRAPH_BACKEND|"
    r"ESHU_[A-Z0-9_]*(?:WORKER|WORKERS|BATCH|TIMEOUT|PPROF|NORNICDB)[A-Z0-9_]*|"
    r"NORNICDB_[A-Z0-9_]*(?:EMBEDDING|PPROF|BATCH|TIMEOUT|WORKER|WORKERS)[A-Z0-9_]*)\b"
)

RE_PERF_MARKER = re.compile(
    r"(?m)(?:^|[ \t])[*_]*(?:Performance Evidence|Benchmark Evidence|No-Regression Evidence)"
    r"(?:[ \t]*(?:\([^()]*\)|\[[^\[\]]*\]))?[*_]*[ \t]*:"
)
RE_OBS_MARKER = re.compile(
    r"(?m)(?:^|[ \t])[*_]*(?:Observability Evidence|No-Observability-Change)"
    r"(?:[ \t]*(?:\([^()]*\)|\[[^\[\]]*\]))?[*_]*[ \t]*:"
)


def is_go_runtime_file(rel):
    if not rel.endswith(".go"):
        return False
    if rel.endswith(("_test.go", "_bench_test.go", "/doc.go")) or rel == "doc.go":
        return False
    if "/testdata/" in rel or "/vendor/" in rel:
        return False
    return rel.startswith(("go/internal/", "go/cmd/"))


def is_hot_path_by_location(rel):
    return rel.startswith(HOT_PREFIXES) or bool(RE_COLLECTOR_CMD.match(rel))


def is_runtime_config_file(rel):
    return bool(RE_DOCKER_COMPOSE.match(rel) or RE_HELM_CONFIG.match(rel))


def is_hot_go_content(text):
    return bool(text) and any(rx.search(text) for rx in RE_HOT_CONTENT)


def _is_comment_only_diff(diff_text):
    seen_target = False
    for raw in diff_text.splitlines():
        if raw.startswith("+++ b/"):
            target = raw[6:]
            seen_target = target not in ("/dev/null", "b/dev/null")
            continue
        if raw.startswith(("+++ ", "--- ", "@@ ", "diff --git ", "index ", "new file ", "deleted file ", "rename ", "similarity ")):
            continue
        if not seen_target:
            continue
        if raw.startswith(("+", "-")):
            payload = raw[1:]
            if payload == "" or payload.startswith(("//", "/*", "#")):
                continue
            return False
    return seen_target


def _read_head(repo_dir, rel, run_git_fn):
    res = run_git_fn(repo_dir, "show", f"HEAD:{rel}")
    return res.stdout if res.returncode == 0 else ""


def _file_diff_u0(repo_dir, merge_base, rel, run_git_fn):
    res = run_git_fn(repo_dir, "diff", "--unified=0", merge_base, "HEAD", "--", rel)
    return res.stdout if res.returncode == 0 else ""


def detect_hot_files(repo_dir, merge_base, changed_files, run_git_fn):
    hot = []
    for rel in changed_files:
        if is_go_runtime_file(rel):
            fdiff = _file_diff_u0(repo_dir, merge_base, rel, run_git_fn)
            if not _is_comment_only_diff(fdiff):
                if (
                    is_hot_path_by_location(rel)
                    or is_hot_go_content(_read_head(repo_dir, rel, run_git_fn))
                    or is_hot_go_content(fdiff)
                ):
                    hot.append(rel)
            continue
        if is_runtime_config_file(rel):
            head_txt = _read_head(repo_dir, rel, run_git_fn)
            fdiff = _file_diff_u0(repo_dir, merge_base, rel, run_git_fn)
            if (RE_RUNTIME_CFG_CONTENT.search(head_txt) or RE_RUNTIME_CFG_CONTENT.search(fdiff)) and not _is_comment_only_diff(fdiff):
                hot.append(rel)
            continue
        if rel in LIVE_GATE_COORD_FILES:
            if not _is_comment_only_diff(_file_diff_u0(repo_dir, merge_base, rel, run_git_fn)):
                hot.append(rel)
    return sorted(set(hot))


def check_pr_performance_evidence(repo_dir, merge_base, changed_files, body_file, body_text, run_git_fn):
    """Require Performance/No-Regression + Observability PR-body markers on hot runtime diffs."""
    if not body_file:
        return {"name": "pr-performance-evidence", "status": "NOT_CHECKED", "detail": "no PR body file"}
    has_gate = run_git_fn(repo_dir, "cat-file", "-e", f"HEAD:{VERIFY_SCRIPT_REL}").returncode == 0
    if not has_gate:
        return {"name": "pr-performance-evidence", "status": "NOT_CHECKED", "detail": f"{VERIFY_SCRIPT_REL} absent"}

    hot_files = detect_hot_files(repo_dir, merge_base, changed_files, run_git_fn)
    if not hot_files:
        return {"name": "pr-performance-evidence", "status": "PASS", "detail": "no hot runtime/Cypher/concurrency files changed"}

    has_perf = bool(RE_PERF_MARKER.search(body_text or ""))
    has_obs = bool(RE_OBS_MARKER.search(body_text or ""))
    if has_perf and has_obs:
        return {
            "name": "pr-performance-evidence",
            "status": "PASS",
            "detail": f"performance and observability markers present for {len(hot_files)} hot file(s)",
        }

    missing = []
    if not has_perf:
        missing.append("Performance Evidence: / Benchmark Evidence: / No-Regression Evidence:")
    if not has_obs:
        missing.append("Observability Evidence: / No-Observability-Change:")
    return {
        "name": "pr-performance-evidence",
        "status": "FAIL",
        "detail": (
            f"hot runtime diff ({len(hot_files)} file(s)) missing required PR-body marker(s): "
            + "; ".join(missing)
        ),
        "files": hot_files,
        "reread": [
            ".agents/skills/performance-rigor/SKILL.md",
            ".agents/skills/telemetry-coverage-discipline/SKILL.md",
            ".agents/skills/executor-preflight/SKILL.md",
        ],
    }
