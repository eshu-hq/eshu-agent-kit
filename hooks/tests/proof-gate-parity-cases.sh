# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/tests/proof-gate-parity-cases.sh - sourced by test-proof-gate.sh.
# Regression tests for eshu-hq/eshu-agent-kit#203:
#   - Repo gate delegation (scripts/dev/prepush-proof-gate.py) + KIT_GLOBAL_HOOK=1 trust boundary
#   - Fallback parity: readiness-runner YAML + reducer_contention_inventory.json enrollment
#   - Fallback parity: generated readiness lib, lockstep manifest/generated Go,
#     test/-prefixed JS/TS support exemptions, and comment-only diff filter
#   - Standard ESHU_POSTGRES_DSN t.Skip guard allowance in added-escape-hatches
#   - Per-check waivers via KIT_PROOF_GATE_SKIP
#   - resolve_base_ref preferring origin/<base> over stale local <base>
# shellcheck shell=bash

# ============================================================================
# 10. Fallback parity: readiness-runner YAML & reducer_contention_inventory.json
# ============================================================================

R_CANON="${WORK}/pg-canonical"
init_repo "${R_CANON}" "git@github.com:eshu-hq/eshu.git" 0
mkdir -p "${R_CANON}/scripts/lib/postgres_scheduled_inventory.d" \
	"${R_CANON}/specs/ci-pr-workflows.d" \
	"${R_CANON}/specs/live-tests.d" \
	"${R_CANON}/go/internal/reducer"
printf '{}\n' >"${R_CANON}/scripts/lib/postgres_scheduled_inventory.d/claim.json"
cat >"${R_CANON}/specs/ci-pr-workflows.d/postgres-scheduled-live.yml" <<'EOF'
schema_version: 1
workflows:
- file: postgres-scheduled-live.yml
  paths:
  - go/go.mod
EOF
cat >"${R_CANON}/specs/live-tests.d/live-tests-readiness-01.generated.yaml" <<'EOF'
tests:
  - file: go/internal/reducer/readiness_enrolled_test.go
    runner: live-postgres-readiness
  - file: go/internal/reducer/wrong_runner_test.go
    runner: other-runner
EOF
cat >"${R_CANON}/scripts/lib/reducer_contention_inventory.json" <<'EOF'
{
  "go/internal/reducer/contention_enrolled_test.go": {"group": "contention"}
}
EOF
git -C "${R_CANON}" add -A && git -C "${R_CANON}" commit -q -m "seed canonical enrollment"
git -C "${R_CANON}" checkout -q -b feat/canon

cat >"${R_CANON}/go/internal/reducer/readiness_enrolled_test.go" <<'EOF'
package reducer
import ("os"; "testing")
func TestReadinessEnrolled(t *testing.T) {
	if os.Getenv("ESHU_POSTGRES_DSN") == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}
EOF
cat >"${R_CANON}/go/internal/reducer/contention_enrolled_test.go" <<'EOF'
package reducer
import ("os"; "testing")
func TestContentionEnrolled(t *testing.T) {
	if os.Getenv("ESHU_POSTGRES_TEST_DSN") == "" {
		t.Skip("set ESHU_POSTGRES_TEST_DSN to run contention proof")
	}
}
EOF
git -C "${R_CANON}" add -A && git -C "${R_CANON}" commit -q -m "add readiness and contention enrolled tests with DSN skip guards"
expect_allow "git push GREEN: readiness-runner YAML + contention inventory + DSN t.Skip guard" "${R_CANON}" "git push"

# Wrong runner in readiness YAML is NOT treated as enrolled -> BLOCK.
cat >"${R_CANON}/go/internal/reducer/wrong_runner_test.go" <<'EOF'
package reducer
import ("os"; "testing")
func TestWrongRunner(t *testing.T) {
	if os.Getenv("ESHU_POSTGRES_DSN") == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}
EOF
git -C "${R_CANON}" add -A && git -C "${R_CANON}" commit -q -m "add wrong runner test"
expect_block "git push RED: non-readiness runner in generated YAML still blocks" "${R_CANON}" "git push" "pr-live-enrollment"

# Per-check waiver KIT_PROOF_GATE_SKIP=pr-live-enrollment allows when only pr-live-enrollment fails.
expect_allow "git push GREEN: KIT_PROOF_GATE_SKIP=pr-live-enrollment waives only pr-live-enrollment" "${R_CANON}" "KIT_PROOF_GATE_SKIP=pr-live-enrollment git push"

# Adding an escape hatch alongside pr-live-enrollment: waiving only pr-live-enrollment STILL blocks on added-escape-hatches.
cat >"${R_CANON}/go/internal/reducer/wrong_runner_test.go" <<'EOF'
package reducer
import ("os"; "testing")
func TestWrongRunner(t *testing.T) {
	if os.Getenv("ESHU_POSTGRES_DSN") == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set") //nolint:gosec
	}
}
EOF
git -C "${R_CANON}" add -A && git -C "${R_CANON}" commit -q -m "add nolint on DSN skip line"
expect_block "git push RED: KIT_PROOF_GATE_SKIP=pr-live-enrollment still blocks on //nolint escape hatch" "${R_CANON}" "KIT_PROOF_GATE_SKIP=pr-live-enrollment git push" "added-escape-hatches"
expect_allow "git push GREEN: KIT_PROOF_GATE_SKIP=pr-live-enrollment,added-escape-hatches waives both" "${R_CANON}" "KIT_PROOF_GATE_SKIP=pr-live-enrollment,added-escape-hatches git push"

# ============================================================================
# 11. Fallback parity: generated readiness lib exclusion + comment-only filter
# ============================================================================

R_GEN="${WORK}/gen-and-comments"
init_repo "${R_GEN}" "git@github.com:eshu-hq/eshu.git" 0
mkdir -p "${R_GEN}/scripts/lib" "${R_GEN}/pkg/doconly"
cat >"${R_GEN}/pkg/doconly/service.go" <<'EOF'
package doconly

// Run does work.
func Run() int {
	return 1
}
EOF
cat >"${R_GEN}/pkg/doconly/helper.py" <<'EOF'
# Old comment
def helper():
    return 1
EOF
git -C "${R_GEN}" add -A && git -C "${R_GEN}" commit -q -m "seed source files"
git -C "${R_GEN}" checkout -q -b feat/gen-comments

printf '# generated\nITEMS = []\n' >"${R_GEN}/scripts/lib/live_postgres_readiness_inventory_gen_01.py"
printf '#!/usr/bin/env bash\nexport READY=1\n' >"${R_GEN}/scripts/lib/live_postgres_readiness_env.sh"
cat >"${R_GEN}/pkg/doconly/service.go" <<'EOF'
package doconly

// Run does work across batches.
// It returns a deterministic sentinel value.
func Run() int {
	return 1
}
EOF
cat >"${R_GEN}/pkg/doconly/helper.py" <<'EOF'
# Updated comment explaining helper behavior
def helper():
    return 1
EOF
git -C "${R_GEN}" add -A && git -C "${R_GEN}" commit -q -m "generated readiness libs and comment-only edits"
expect_allow "git push GREEN: generated readiness libs and Go/Py comment-only edits need no test diff" "${R_GEN}" "git push"

# Behavioral Go edit (including compiler directive) MUST still block without a test.
cat >"${R_GEN}/pkg/doconly/service.go" <<'EOF'
package doconly

//go:noinline
func Run() int {
	return 1
}
EOF
git -C "${R_GEN}" add -A && git -C "${R_GEN}" commit -q -m "add go compiler directive"
expect_block "git push RED: Go compiler directive edit is behavioral and requires a test" "${R_GEN}" "git push" "untested-source-diff"

# 11b. Lockstep manifest + generated Go exemption (RED without manifest, GREEN paired).
R_LOCKSTEP="${WORK}/lockstep-parity"
init_repo "${R_LOCKSTEP}" "git@github.com:eshu-hq/eshu.git" 0
mkdir -p "${R_LOCKSTEP}/go/internal/cigates" "${R_LOCKSTEP}/specs"
printf 'docs/a.md\n' >"${R_LOCKSTEP}/specs/ci-docs-lockstep-paths.txt"
cat >"${R_LOCKSTEP}/go/internal/cigates/lockstep_manifest_generated.go" <<'EOF'
package cigates

var LockstepPaths = []string{"docs/a.md"}
EOF
git -C "${R_LOCKSTEP}" add -A && git -C "${R_LOCKSTEP}" commit -q -m "seed lockstep files"
git -C "${R_LOCKSTEP}" checkout -q -b feat/lockstep

cat >"${R_LOCKSTEP}/go/internal/cigates/lockstep_manifest_generated.go" <<'EOF'
package cigates

var LockstepPaths = []string{"docs/a.md", "docs/b.md"}
EOF
git -C "${R_LOCKSTEP}" add -A && git -C "${R_LOCKSTEP}" commit -q -m "edit generated lockstep go without manifest"
expect_block "git push RED: lockstep generated Go without lockstep manifest still blocks" "${R_LOCKSTEP}" "git push" "untested-source-diff"

printf 'docs/a.md\ndocs/b.md\n' >"${R_LOCKSTEP}/specs/ci-docs-lockstep-paths.txt"
git -C "${R_LOCKSTEP}" add -A && git -C "${R_LOCKSTEP}" commit -q -m "pair lockstep manifest with generated go"
expect_allow "git push GREEN: lockstep manifest + generated Go change passes without test" "${R_LOCKSTEP}" "git push"

# 11c. test/-prefixed .ts support file exemption (GREEN support, RED non-test .ts).
R_TS_SUP="${WORK}/js-test-support"
init_repo "${R_TS_SUP}" "git@github.com:eshu-hq/eshu.git" 0
mkdir -p "${R_TS_SUP}/test" "${R_TS_SUP}/web/test" "${R_TS_SUP}/src"
printf 'export const helper = (): number => 1;\n' >"${R_TS_SUP}/test/helpers.ts"
printf 'export const fixture = (): number => 1;\n' >"${R_TS_SUP}/web/test/fixtures.ts"
printf 'export const run = (): number => 1;\n' >"${R_TS_SUP}/src/app.ts"
git -C "${R_TS_SUP}" add -A && git -C "${R_TS_SUP}" commit -q -m "seed ts files"
git -C "${R_TS_SUP}" checkout -q -b feat/ts-support

printf 'export const helper = (): number => 2;\n' >"${R_TS_SUP}/test/helpers.ts"
printf 'export const fixture = (): number => 2;\n' >"${R_TS_SUP}/web/test/fixtures.ts"
git -C "${R_TS_SUP}" add -A && git -C "${R_TS_SUP}" commit -q -m "update test/-prefixed ts support files"
expect_allow "git push GREEN: test/-prefixed .ts support file change passes without test" "${R_TS_SUP}" "git push"

printf 'export const run = (): number => 2;\n' >"${R_TS_SUP}/src/app.ts"
git -C "${R_TS_SUP}" add -A && git -C "${R_TS_SUP}" commit -q -m "update non-test ts source without tests"
expect_block "git push RED: non-test .ts source file without tests still blocks" "${R_TS_SUP}" "git push" "untested-source-diff"

# ============================================================================
# 12. Delegation to target repo scripts/dev/prepush-proof-gate.py + global trust
# ============================================================================

R_DEL="${WORK}/repo-delegate"
init_repo "${R_DEL}" "git@github.com:eshu-hq/eshu.git" 0
mkdir -p "${R_DEL}/scripts/dev" "${R_DEL}/pkg/svc"
MARKER="${WORK}/repo-gate-ran.marker"
cat >"${R_DEL}/scripts/dev/prepush-proof-gate.py" <<EOF
#!/usr/bin/env python3
import argparse, os, sys
p = argparse.ArgumentParser()
p.add_argument("--repo", default="")
p.add_argument("--base", default="")
args = p.parse_args()
with open("${MARKER}", "w", encoding="utf-8") as fh:
    fh.write(f"base={args.base}\\n")
mode = os.environ.get("FAKE_REPO_GATE_MODE", "pass")
if mode == "fail-custom":
    sys.stderr.write("prepush-proof-gate: FAIL (1ms) | proofreq: focused-tests\\n")
    sys.stderr.write("[FAIL] custom-repo-check (requirement: focused-tests)\\n")
    sys.stderr.write("  triggering files: pkg/svc/run.go\\n")
    sys.stderr.write("  details:\\n    - synthetic repo gate failure\\n")
    sys.stderr.write("  re-read:\\n    - README.md\\n")
    sys.exit(1)
if mode == "fail-focused":
    sys.stderr.write("prepush-proof-gate: FAIL (1ms) | proofreq: focused-tests\\n")
    sys.stderr.write("[FAIL] focused-tests (requirement: focused-tests)\\n")
    sys.stderr.write("  triggering files: pkg/svc/run.go\\n")
    sys.stderr.write("  details:\\n    - missing companion test\\n")
    sys.stderr.write("  re-read:\\n    - README.md\\n")
    sys.exit(1)
if mode == "crash":
    sys.stderr.write("prepush-proof-gate: ERROR | simulated fatal error\\n")
    sys.exit(1)
print("prepush-proof-gate: PASS (1ms) | proofreq: focused-tests")
sys.exit(0)
EOF
chmod +x "${R_DEL}/scripts/dev/prepush-proof-gate.py"
git -C "${R_DEL}" add -A && git -C "${R_DEL}" commit -q -m "seed repo prepush-proof-gate"
git -C "${R_DEL}" update-ref refs/remotes/origin/main "$(git -C "${R_DEL}" rev-parse main)"
git -C "${R_DEL}" checkout -q -b feat/delegate

# Untested Go file: repo gate returns PASS -> hook delegates and ALLOWS.
printf 'package svc\nfunc Run() int { return 1 }\n' >"${R_DEL}/pkg/svc/run.go"
git -C "${R_DEL}" add -A && git -C "${R_DEL}" commit -q -m "add untested file accepted by repo gate"
rm -f "${MARKER}"
expect_allow "delegation GREEN: target repo prepush-proof-gate.py PASS is authoritative" "${R_DEL}" "git push"
if [ -f "${MARKER}" ]; then
	ok "delegation: target repo scripts/dev/prepush-proof-gate.py was invoked"
else
	no "delegation: target repo scripts/dev/prepush-proof-gate.py was NOT invoked"
fi

# --json reports delegated_repo_gate when delegating.
del_json="$("${PROOF_PY}" --repo "${R_DEL}" --mode push --json 2>/dev/null || true)"
if DEL_JSON="${del_json}" python3 - <<'PY'; then
import json, os
doc = json.loads(os.environ["DEL_JSON"])
assert doc["ok"] is True, doc
assert doc.get("delegated_repo_gate") == "scripts/dev/prepush-proof-gate.py", doc
PY
	ok "delegation GREEN: proof_gate.py --json records delegated_repo_gate"
else
	no "delegation GREEN: proof_gate.py --json missing delegated_repo_gate (${del_json})"
fi

# Delegated repo gate FAIL -> hook BLOCKS with repo gate failure detail.
FAKE_REPO_GATE_MODE=fail-custom run_hook "${HOOK}" "$(mk_payload "${R_DEL}" "git push")"
if [ "${OUT_RC}" -eq 2 ] && printf '%s' "${OUT_STDERR}" | rg -q -F "custom-repo-check"; then
	ok "delegation RED: repo gate [FAIL] custom-repo-check blocks git push"
else
	no "delegation RED: repo gate [FAIL] custom-repo-check (rc=${OUT_RC}, stderr=${OUT_STDERR})"
fi

# Delegated repo gate crash/plain error -> fail-closed BLOCK (repo-prepush-proof-gate).
FAKE_REPO_GATE_MODE=crash run_hook "${HOOK}" "$(mk_payload "${R_DEL}" "git push")"
if [ "${OUT_RC}" -eq 2 ] && printf '%s' "${OUT_STDERR}" | rg -q -F "repo-prepush-proof-gate"; then
	ok "delegation RED: repo gate error without [FAIL] header fails closed"
else
	no "delegation RED: repo gate crash fail-closed (rc=${OUT_RC}, stderr=${OUT_STDERR})"
fi

# Delegated focused-tests FAIL is waived by ESHU_PROOF_GATE_ALLOW_NO_TEST_DIFF=1 or KIT_PROOF_GATE_SKIP=focused-tests.
FAKE_REPO_GATE_MODE=fail-focused run_hook "${HOOK}" "$(mk_payload "${R_DEL}" "ESHU_PROOF_GATE_ALLOW_NO_TEST_DIFF=1 git push")"
if [ "${OUT_RC}" -eq 0 ]; then
	ok "delegation GREEN: ESHU_PROOF_GATE_ALLOW_NO_TEST_DIFF=1 waives delegated focused-tests"
else
	no "delegation GREEN: ESHU_PROOF_GATE_ALLOW_NO_TEST_DIFF=1 (rc=${OUT_RC}, stderr=${OUT_STDERR})"
fi

FAKE_REPO_GATE_MODE=fail-focused run_hook "${HOOK}" "$(mk_payload "${R_DEL}" "KIT_PROOF_GATE_SKIP=focused-tests git push")"
if [ "${OUT_RC}" -eq 0 ]; then
	ok "delegation GREEN: KIT_PROOF_GATE_SKIP=focused-tests waives delegated focused-tests"
else
	no "delegation GREEN: KIT_PROOF_GATE_SKIP=focused-tests (rc=${OUT_RC}, stderr=${OUT_STDERR})"
fi

# Comment 1 invariant: delegating to repo gate MUST NOT drop added-escape-hatches.
cat >"${R_DEL}/pkg/svc/run_test.go" <<'EOF'
package svc
import "testing"
func TestRun(t *testing.T) {
	t.Skip("later")
}
EOF
git -C "${R_DEL}" add -A && git -C "${R_DEL}" commit -q -m "add non-DSN t.Skip with passing repo gate"
expect_block "delegation RED: added-escape-hatches still runs when repo gate passes" "${R_DEL}" "git push" "added-escape-hatches"

# Standard DSN skip guard passes even under delegation.
cat >"${R_DEL}/pkg/svc/run_test.go" <<'EOF'
package svc
import ("os"; "testing")
func TestRun(t *testing.T) {
	if os.Getenv("ESHU_POSTGRES_DSN") == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}
EOF
git -C "${R_DEL}" add -A && git -C "${R_DEL}" commit -q -m "replace with DSN skip guard"
expect_allow "delegation GREEN: DSN t.Skip guard passes alongside delegated repo gate" "${R_DEL}" "git push"

# SECURITY: KIT_GLOBAL_HOOK=1 NEVER executes target-repo scripts/dev/prepush-proof-gate.py
# and falls back to built-in checks (catching an untested file the fake repo gate would pass).
mkdir -p "${R_DEL}/pkg/other"
printf 'package other\nfunc Work() int { return 7 }\n' >"${R_DEL}/pkg/other/work.go"
git -C "${R_DEL}" add -A && git -C "${R_DEL}" commit -q -m "add untested pkg/other/work.go"
rm -f "${MARKER}"
KIT_GLOBAL_HOOK=1 run_hook "${HOOK}" "$(mk_payload "${R_DEL}" "git push")"
if [ ! -f "${MARKER}" ] && [ "${OUT_RC}" -eq 2 ] && printf '%s' "${OUT_STDERR}" | rg -q -F "untested-source-diff"; then
	ok "SECURITY: KIT_GLOBAL_HOOK=1 never executes target-repo prepush-proof-gate.py and runs built-in fallback"
else
	no "SECURITY: KIT_GLOBAL_HOOK=1 trust check failed (marker=$([ -f "${MARKER}" ] && echo yes || echo no), rc=${OUT_RC}, stderr=${OUT_STDERR})"
fi

# ============================================================================
# 13. Comment 2: resolve_base_ref prefers origin/<base> over stale local <base>
# ============================================================================

R_STALE="${WORK}/stale-local-main"
init_repo "${R_STALE}" "git@github.com:eshu-hq/eshu.git" 0
# Create an already-merged commit on origin/main (containing an untested .go file)
# while leaving local `main` behind at the initial commit.
git -C "${R_STALE}" checkout -q -b tmp-origin-main
mkdir -p "${R_STALE}/pkg/merged"
printf 'package merged\nfunc Old() int { return 1 }\n' >"${R_STALE}/pkg/merged/old.go"
git -C "${R_STALE}" add -A && git -C "${R_STALE}" commit -q -m "already merged on origin/main"
ORIGIN_MAIN_SHA="$(git -C "${R_STALE}" rev-parse HEAD)"
git -C "${R_STALE}" update-ref refs/remotes/origin/main "${ORIGIN_MAIN_SHA}"
git -C "${R_STALE}" checkout -q -b feat/doc-change "${ORIGIN_MAIN_SHA}"
git -C "${R_STALE}" branch -D -q tmp-origin-main
printf 'Feature doc note.\n' >>"${R_STALE}/README.md"
git -C "${R_STALE}" add README.md && git -C "${R_STALE}" commit -q -m "doc-only PR commit"
STALE_HEAD_SHA="$(git -C "${R_STALE}" rev-parse --short=10 HEAD)"

cat >"${WORK}/pr-stale-base.md" <<EOF
Refs #203.

**Updates README documentation.**

| At a glance | |
|---|---|
| Scope | README doc note |
| Proof | Verified at \`${STALE_HEAD_SHA}\` |

## Proof

Doc-only change; no source files touched.

**NOT_CHECKED:** none.
EOF

expect_allow "gh pr create --base main GREEN: prefers origin/main over stale local main" "${R_STALE}" "gh pr create --base main --title 'docs' --body-file ${WORK}/pr-stale-base.md"

# ============================================================================
# 14. Grandfathered pre-existing unenrolled live tests vs new/converted/regressed
# ============================================================================

R_GF="${WORK}/grandfathered-live"
init_repo "${R_GF}" "git@github.com:eshu-hq/eshu.git" 0
mkdir -p "${R_GF}/scripts/lib/postgres_scheduled_inventory.d" "${R_GF}/specs/ci-pr-workflows.d" \
	"${R_GF}/go/internal/reducer/advisory/group" "${R_GF}/go/internal/storage/postgres"
cat >"${R_GF}/scripts/lib/postgres_scheduled_inventory.d/core.json" <<'EOF'
{
  "go/internal/storage/postgres/enrolled_live_test.go": {"lane": "scheduled-storage"}
}
EOF
cat >"${R_GF}/specs/ci-pr-workflows.d/postgres-scheduled-live.yml" <<'EOF'
on:
  pull_request:
    paths:
      - go/internal/storage/postgres/enrolled_live_test.go
EOF
cat >"${R_GF}/go/internal/reducer/advisory/group/parity_live_test.go" <<'EOF'
package group
import ("os"; "testing")
func TestParityLive(t *testing.T) {
	if os.Getenv("ESHU_POSTGRES_TEST_DSN") == "" {
		t.Skip("ESHU_POSTGRES_TEST_DSN is not set")
	}
}
EOF
cat >"${R_GF}/go/internal/storage/postgres/enrolled_live_test.go" <<'EOF'
package postgres
import ("os"; "testing")
func TestEnrolledLive(t *testing.T) {
	if os.Getenv("ESHU_POSTGRES_DSN") == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}
EOF
cat >"${R_GF}/go/internal/storage/postgres/plain_unit_test.go" <<'EOF'
package postgres
import "testing"
func TestPlainUnit(t *testing.T) {}
EOF
git -C "${R_GF}" add -A && git -C "${R_GF}" commit -q -m "base with grandfathered, enrolled, and unit tests"
git -C "${R_GF}" update-ref refs/remotes/origin/main HEAD
git -C "${R_GF}" checkout -q -b feat/gf

# 14a. Maintenance edit to pre-existing unenrolled live test -> GREEN.
printf '\n// maintenance edit\n' >>"${R_GF}/go/internal/reducer/advisory/group/parity_live_test.go"
git -C "${R_GF}" add -A && git -C "${R_GF}" commit -q -m "touch grandfathered dual-backend live test"
expect_allow "git push GREEN: maintenance edit to pre-existing grandfathered live test allowed" "${R_GF}" "git push"

# 14b. Converting an existing non-live unit test into a live-gated test -> RED.
cat >"${R_GF}/go/internal/storage/postgres/plain_unit_test.go" <<'EOF'
package postgres
import ("os"; "testing")
func TestPlainUnit(t *testing.T) {
	_ = os.Getenv("ESHU_POSTGRES_DSN")
}
EOF
git -C "${R_GF}" add -A && git -C "${R_GF}" commit -q -m "convert unit test to live-gated"
expect_block "git push RED: existing unit test converted to live-gated still requires enrollment" "${R_GF}" "git push" "pr-live-enrollment"
git -C "${R_GF}" reset -q --hard HEAD~1

# 14c. Dropping an already-enrolled live test from postgres-scheduled-live.yml while modifying it -> RED.
printf '\n// edit enrolled test\n' >>"${R_GF}/go/internal/storage/postgres/enrolled_live_test.go"
cat >"${R_GF}/specs/ci-pr-workflows.d/postgres-scheduled-live.yml" <<'EOF'
on:
  pull_request:
    paths:
      - go/go.mod
EOF
git -C "${R_GF}" add -A && git -C "${R_GF}" commit -q -m "regress enrollment of already-enrolled live test"
expect_block "git push RED: un-enrolling a previously enrolled live test still blocks" "${R_GF}" "git push" "pr-live-enrollment"

# 14d. Partially-enrolled pre-existing live test (workflow-only, missing inventory at merge_base) -> RED.
R_GFP="${WORK}/grandfathered-partial"
init_repo "${R_GFP}" "git@github.com:eshu-hq/eshu.git" 0
mkdir -p "${R_GFP}/scripts/lib/postgres_scheduled_inventory.d" "${R_GFP}/specs/ci-pr-workflows.d" \
	"${R_GFP}/go/internal/storage/postgres"
printf '{}\n' >"${R_GFP}/scripts/lib/postgres_scheduled_inventory.d/core.json"
cat >"${R_GFP}/specs/ci-pr-workflows.d/postgres-scheduled-live.yml" <<'EOF'
on:
  pull_request:
    paths:
      - go/internal/storage/postgres/workflow_only_live_test.go
EOF
cat >"${R_GFP}/go/internal/storage/postgres/workflow_only_live_test.go" <<'EOF'
package postgres
import ("os"; "testing")
func TestWorkflowOnlyLive(t *testing.T) {
	if os.Getenv("ESHU_POSTGRES_DSN") == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}
EOF
git -C "${R_GFP}" add -A && git -C "${R_GFP}" commit -q -m "seed partially-enrolled workflow-only live test"
git -C "${R_GFP}" update-ref refs/remotes/origin/main HEAD
git -C "${R_GFP}" checkout -q -b feat/gfp
printf '\n// touch partial\n' >>"${R_GFP}/go/internal/storage/postgres/workflow_only_live_test.go"
git -C "${R_GFP}" add -A && git -C "${R_GFP}" commit -q -m "touch partially-enrolled live test"
expect_block "git push RED: partially-enrolled pre-existing live test is NOT grandfathered" "${R_GFP}" "git push" "pr-live-enrollment"

# 15. Single-word removed CTEs (hb, leased) match SQL clauses / Contains, not Go vars/literals.
R_SCTE="${WORK}/short-cte"
init_repo "${R_SCTE}" "git@github.com:eshu-hq/eshu.git" 0
mkdir -p "${R_SCTE}/pkg/q"
printf 'package q\nconst q = `WITH hb AS (SELECT 1), leased AS (SELECT 2) SELECT * FROM hb, leased`\n' >"${R_SCTE}/pkg/q/q.go"
printf 'package q\nimport "testing"\n// leased comment; delete from leased\nfunc TestVars(t *testing.T) { hb := "x"; leased := "state='\''leased'\''"; v := "FROM (VALUES ('\''leased'\''))"; _, _, _ = hb, leased, v }\n' >"${R_SCTE}/pkg/q/vars_test.go"
git -C "${R_SCTE}" add -A && git -C "${R_SCTE}" commit -q -m "seed short CTEs and Go vars"
git -C "${R_SCTE}" update-ref refs/remotes/origin/main HEAD
git -C "${R_SCTE}" checkout -q -b feat/scte
printf 'package q\nconst q = `SELECT 1`\n' >"${R_SCTE}/pkg/q/q.go"
printf 'package q\nimport "testing"\nfunc TestQ(t *testing.T) {}\n' >"${R_SCTE}/pkg/q/q_test.go"
git -C "${R_SCTE}" add -A && git -C "${R_SCTE}" commit -q -m "retire hb and leased CTEs"
expect_allow "git push GREEN: single-word removed CTEs do not match Go vars/comments/literals" "${R_SCTE}" "git push"
for _scte_expr in '`leased AS (`' '`SELECT * FROM hb`' '`SELECT * FROM hb, leased`' '`join hb`' '`delete from leased`' '`from leased`' 'strings.Contains(q, "leased")' 'assert.Contains(t, q, "leased")' 'require.Contains(t, q, "leased", "msg")'; do
	git -C "${R_SCTE}" checkout -q -B feat/scte-red main
	printf 'package q\nimport ("strings"; "testing")\nfunc TestShape(t *testing.T) { _ = %s; _ = strings.Contains }\n' "${_scte_expr}" >"${R_SCTE}/pkg/q/shape_test.go"
	git -C "${R_SCTE}" add -A && git -C "${R_SCTE}" commit -q -m "seed ${_scte_expr}"
	git -C "${R_SCTE}" update-ref refs/remotes/origin/main HEAD
	printf 'package q\nconst q = `SELECT 1`\n' >"${R_SCTE}/pkg/q/q.go"
	printf 'package q\nimport "testing"\nfunc TestQ(t *testing.T) {}\n' >"${R_SCTE}/pkg/q/q_test.go"
	git -C "${R_SCTE}" add -A && git -C "${R_SCTE}" commit -q -m "retire hb/leased without updating ${_scte_expr}"
	expect_block "git push RED: single-word removed CTE blocks on ${_scte_expr}" "${R_SCTE}" "git push" "removed-sql-refs"
done
