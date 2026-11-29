#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# pr-readiness.sh - Code Mode single-shot PR merge-bar gate check (#132).
# Inspects PR state, HEAD SHA match, CI rollup, mergeStateStatus, and GraphQL
# unresolved thread count in one call. Exits 0 if ready to merge, 1 if blocked.
#
# Usage: bash pr-readiness.sh --pr <N> [--repo <owner/name>] [--expect-head <sha>]
#        [--require-context <ctx>]... [--no-require-reviewd] [--json]
set -euo pipefail

pr=""
repo=""
expect_head=""
require_contexts=""
require_reviewd=1
json_mode=0

usage() {
	cat >&2 <<'EOF'
Usage: bash pr-readiness.sh --pr <N> [--repo <owner/name>] [--expect-head <sha>] [--require-context <ctx>]... [--no-require-reviewd] [--json]
EOF
}

while (($# > 0)); do
	case "$1" in
	--pr)
		pr="${2:?--pr needs a PR number}"
		shift 2
		;;
	--repo)
		repo="${2:?--repo needs owner/name}"
		shift 2
		;;
	--expect-head)
		expect_head="${2:?--expect-head needs a commit SHA}"
		shift 2
		;;
	--require-context)
		ctx_arg="${2:?--require-context needs a context name}"
		if [ -n "${require_contexts}" ]; then
			require_contexts="${require_contexts},${ctx_arg}"
		else
			require_contexts="${ctx_arg}"
		fi
		shift 2
		;;
	--no-require-reviewd)
		require_reviewd=0
		shift
		;;
	--json)
		json_mode=1
		shift
		;;
	-h | --help)
		usage
		exit 0
		;;
	*)
		echo "pr-readiness: unknown option: $1" >&2
		usage
		exit 2
		;;
	esac
done

[ -n "${pr}" ] || {
	echo "pr-readiness: --pr <N> is required" >&2
	exit 2
}
if ! command -v gh >/dev/null 2>&1; then
	echo "pr-readiness: gh CLI is required" >&2
	exit 1
fi
if [ -z "${repo}" ]; then
	repo="$(gh repo view --json nameWithOwner --jq '.nameWithOwner')"
fi
owner="${repo%%/*}"
name="${repo#*/}"

pr_json="$(gh pr view "${pr}" --repo "${repo}" --json number,state,headRefOid,mergeStateStatus,statusCheckRollup,reviewDecision,isDraft,reviews)"
gql_json="$(gh api graphql \
	-F owner="${owner}" -F name="${name}" -F pr="${pr}" \
	-f query='query($owner:String!,$name:String!,$pr:Int!){repository(owner:$owner,name:$name){pullRequest(number:$pr){reviewThreads(first:100){pageInfo{hasNextPage} nodes{isResolved}}}}}')"

PR_GQL="${gql_json}" \
	PR_REPO="${repo}" \
	PR_REQUIRED_CONTEXTS="${require_contexts}" \
	PR_REQUIRE_REVIEWD="${require_reviewd}" \
	REVIEWD_AUTHORS="${REVIEWD_AUTHORS:-linuxdynasty,reviewd[bot],eshu-reviewd[bot]}" \
	python3 - "${expect_head}" "${json_mode}" "${pr_json}" <<'PYEOF'
import json, os, re, sys

expect_head, json_mode_s, pr_raw = sys.argv[1:4]
pr = json.loads(pr_raw)
gql = json.loads(os.environ.get("PR_GQL") or "{}")
repo = str(os.environ.get("PR_REPO") or "")
require_reviewd_default = os.environ.get("PR_REQUIRE_REVIEWD", "1") == "1"

required_contexts = []
for raw_ctx in str(os.environ.get("PR_REQUIRED_CONTEXTS") or "").split(","):
    ctx = raw_ctx.strip()
    if ctx and ctx not in required_contexts:
        required_contexts.append(ctx)
if require_reviewd_default and repo.lower().startswith("eshu-hq/"):
    if "reviewd" not in required_contexts:
        required_contexts.append("reviewd")

raw_authors = str(os.environ.get("REVIEWD_AUTHORS") or "linuxdynasty,reviewd[bot],eshu-reviewd[bot]")
trusted_exact = set()
trusted_bot_bases = set()
for raw_author in raw_authors.split(","):
    a = raw_author.strip().lower()
    if not a:
        continue
    trusted_exact.add(a)
    if a.endswith("[bot]"):
        base = a[:-5]
        if base:
            trusted_exact.add(f"app/{base}")
            trusted_bot_bases.add(base)

def is_trusted_reviewd_author(review):
    author = review.get("author")
    if not isinstance(author, dict):
        return False
    login = str(author.get("login") or "").strip().lower()
    if not login:
        return False
    if login in trusted_exact:
        return True
    if login in trusted_bot_bases and author.get("is_bot") is True:
        return True
    return False

rt = (((gql.get("data") or {}).get("repository") or {}).get("pullRequest") or {}).get("reviewThreads") or {}
nodes = rt.get("nodes") or []
truncated = bool((rt.get("pageInfo") or {}).get("hasNextPage"))
unresolved = sum(1 for n in nodes if not n.get("isResolved"))

checks = pr.get("statusCheckRollup") or []
passed, failed, pending = [], [], []
strict_success = set()
check_states = {}
for c in checks:
    if c.get("context") is not None and c.get("name") is None:
        label = str(c.get("context") or "unknown")
        st = (c.get("state") or "").upper()
        check_states.setdefault(label, []).append(st or "UNKNOWN")
        if st == "SUCCESS":
            passed.append(label)
            strict_success.add(label)
        elif st in ("FAILURE", "ERROR"):
            failed.append(label)
        else:
            pending.append(label)
    else:
        label = str(c.get("name") or "unknown")
        status = (c.get("status") or "").upper()
        concl = (c.get("conclusion") or "").upper()
        if status != "COMPLETED":
            check_states.setdefault(label, []).append(status or "PENDING")
            pending.append(label)
        elif concl == "SUCCESS":
            check_states.setdefault(label, []).append("SUCCESS")
            passed.append(label)
            strict_success.add(label)
        elif concl in ("NEUTRAL", "SKIPPED"):
            check_states.setdefault(label, []).append(concl)
            passed.append(label)
        elif concl in ("FAILURE", "ERROR", "TIMED_OUT", "CANCELLED", "ACTION_REQUIRED", "STARTUP_FAILURE", "STALE"):
            check_states.setdefault(label, []).append(concl)
            failed.append(label)
        else:
            check_states.setdefault(label, []).append(concl or "UNKNOWN")
            pending.append(label)

blockers = []
if pr.get("state") != "OPEN":
    blockers.append(f"state is {pr.get('state')} (expected OPEN)")
if pr.get("isDraft"):
    blockers.append("PR is still a draft")
head_sha = str(pr.get("headRefOid") or "")
if expect_head and not head_sha.startswith(expect_head):
    blockers.append(f"head SHA {head_sha[:10]} != expected {expect_head[:10]}")
if not checks:
    blockers.append("no CI checks reported")
if failed:
    blockers.append(f"failing checks: {', '.join(failed)}")
if pending:
    blockers.append(f"pending checks: {', '.join(pending)}")

failed_set = set(failed)
pending_set = set(pending)
required_missing = []
for req in required_contexts:
    if req in strict_success and req not in failed_set and req not in pending_set:
        continue
    required_missing.append(req)
    states = check_states.get(req)
    if not states:
        blockers.append(f"required context '{req}' is missing (expected SUCCESS)")
    else:
        blockers.append(f"required context '{req}' is {', '.join(states)} (expected SUCCESS)")

if unresolved > 0:
    blockers.append(f"{unresolved} unresolved review thread(s)")
if truncated:
    blockers.append("review thread list truncated (hasNextPage=true)")
marker = f"<!-- reviewd:head={head_sha} -->"
reviewd_bodies = []
for r in pr.get("reviews") or []:
    if (r.get("state") or "").upper() == "DISMISSED":
        continue
    if not is_trusted_reviewd_author(r):
        continue
    body = str(r.get("body") or "")
    lines = [ln.rstrip("\r") for ln in body.split("\n")]
    if head_sha and marker in lines:
        reviewd_bodies.append((body, lines))
if reviewd_bodies:
    latest_body, latest_lines = reviewd_bodies[-1]
    verdict_lines = [ln for ln in latest_lines if ln.startswith("<!-- reviewd:verdict=")]
    if verdict_lines:
        v = verdict_lines[-1]
        is_blocking = v.startswith("<!-- reviewd:verdict=blocking ") or v == "<!-- reviewd:verdict=blocking-->"
    else:
        is_blocking = bool(re.search(r"Missing required proof|\*\*P[01]\*\* [1-9]", latest_body))
    if is_blocking:
        blockers.append(f"blocking reviewd verdict on {head_sha[:10]}")
ms = str(pr.get("mergeStateStatus") or "")
if ms in ("DIRTY", "BEHIND", "BLOCKED", "UNSTABLE"):
    blockers.append(f"mergeStateStatus is {ms}")

ready = len(blockers) == 0
doc = {
    "pr": pr.get("number"), "state": pr.get("state"), "head_sha": head_sha,
    "merge_state": ms, "review_decision": pr.get("reviewDecision"),
    "checks_total": len(checks), "checks_passed": len(passed),
    "checks_failed": failed, "checks_pending": pending,
    "required_contexts": required_contexts, "required_missing": required_missing,
    "unresolved_threads": unresolved, "threads_truncated": truncated,
    "ready": ready, "blockers": blockers,
}
if json_mode_s == "1":
    print(json.dumps(doc, indent=2))
else:
    verdict = "READY" if ready else "BLOCKED"
    print(f"PR #{doc['pr']} ({head_sha[:10]}): {verdict} | checks={len(passed)}/{len(checks)} failed={len(failed)} pending={len(pending)} | unresolved_threads={unresolved} | merge={ms}")
    for b in blockers:
        print(f"  blocker: {b}")
sys.exit(0 if ready else 1)
PYEOF
