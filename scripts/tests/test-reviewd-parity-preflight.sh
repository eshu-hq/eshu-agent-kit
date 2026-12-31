#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# Hermetic RED/GREEN tests for reviewd-parity preflight checks (#172):
#   - pr-live-enrollment
#   - cited-shas
#   - removed-sql-refs
#   - review-context.sh proof_requirements (--json and human output)
set -uo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PREFLIGHT="${KIT_DIR}/skills/eshu/executor-preflight/scripts/preflight.sh"
REVIEW_CTX="${KIT_DIR}/skills/eshu/code-review/scripts/review-context.sh"

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

mkdir -p "${work}/home"
export HOME="${work}/home" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
	GIT_AUTHOR_DATE="2026-01-02T00:00:00Z" GIT_COMMITTER_DATE="2026-01-02T00:00:00Z"

passed=0
failed=0
ok() {
	printf 'ok - %s\n' "$1"
	passed=$((passed + 1))
}
no() {
	printf 'not ok - %s\n' "$1"
	failed=$((failed + 1))
}
assert_eq() {
	if [[ "$1" == "$2" ]]; then
		ok "$3"
	else
		no "$3 (expected '$2', got '$1')"
	fi
}
assert_contains() {
	case "$1" in
	*"$2"*) ok "$3" ;;
	*) no "$3 (missing '$2' in: ${1:0:260})" ;;
	esac
}

make_repo() {
	local dir="${work}/$1"
	mkdir -p "${dir}"
	git -C "${dir}" init -q -b main
	git -C "${dir}" config user.email "test@example.com"
	git -C "${dir}" config user.name "Test User"
	printf 'init\n' >"${dir}/README.md"
	git -C "${dir}" add README.md
	git -C "${dir}" commit -q -m "initial"
	printf '%s' "${dir}"
}

make_pr_body() {
	local path="$1"
	local extra="$2"
	cat >"${path}" <<EOF
Refs #172.

**Adds reviewd parity verification checks.**

| At a glance | |
|---|---|
| Scope | ${extra} |

NOT_CHECKED: live cluster run (hermetic fixture).
EOF
}

# ============================================================================
# 1. pr-live-enrollment
# ============================================================================

# 1a. Non-eshu repo without enrollment specs -> NOT_CHECKED
r_non="$(make_repo non-eshu)"
out="$(bash "${PREFLIGHT}" --repo "${r_non}" --base main 2>&1)"
rc=$?
assert_eq "${rc}" "0" "pr-live-enrollment: non-eshu repo exits 0"
assert_contains "${out}" "pr-live-enrollment | NOT_CHECKED |" "pr-live-enrollment: non-eshu repo emits NOT_CHECKED"

# Seed an eshu-shaped repo with inventory dir and PR workflow spec.
r_enr="$(make_repo enrollment)"
mkdir -p "${r_enr}/scripts/lib/postgres_scheduled_inventory.d" \
	"${r_enr}/specs/ci-pr-workflows.d" \
	"${r_enr}/go/internal/storage/postgres/sub"
printf '{}\n' >"${r_enr}/scripts/lib/postgres_scheduled_inventory.d/claim.json"
printf '{}\n' >"${r_enr}/scripts/lib/postgres_scheduled_inventory.d/readiness.json"
cat >"${r_enr}/specs/ci-pr-workflows.d/postgres-scheduled-live.yml" <<'EOF'
schema_version: 1
workflows:
- file: postgres-scheduled-live.yml
  paths:
  - go/go.mod
  jobs:
  - scheduled-storage
EOF
git -C "${r_enr}" add -A
git -C "${r_enr}" commit -q -m "seed enrollment specs"
git -C "${r_enr}" checkout -q -b feat/live-enroll

# 1b. Unenrolled live test -> FAIL
cat >"${r_enr}/go/internal/storage/postgres/alpha_live_test.go" <<'EOF'
package postgres
import "testing"
func TestAlphaLive(t *testing.T) {}
EOF
git -C "${r_enr}" add -A && git -C "${r_enr}" commit -q -m "add unenrolled live test"
out="$(bash "${PREFLIGHT}" --repo "${r_enr}" --base main 2>&1)"
rc=$?
assert_eq "${rc}" "1" "pr-live-enrollment: unenrolled live test exits 1"
assert_contains "${out}" "pr-live-enrollment | FAIL |" "pr-live-enrollment: reports FAIL when unenrolled"
assert_contains "${out}" "not enrolled in scripts/lib/postgres_scheduled_inventory.d/*.json" "pr-live-enrollment: cites missing inventory"
assert_contains "${out}" "not listed in specs/ci-pr-workflows.d/postgres-scheduled-live.yml" "pr-live-enrollment: cites missing workflow spec"

# 1c. Enrolled in inventory only (missing workflow spec) -> FAIL
cat >"${r_enr}/scripts/lib/postgres_scheduled_inventory.d/claim.json" <<'EOF'
{
  "go/internal/storage/postgres/alpha_live_test.go": {
    "group": "claim",
    "tests": ["TestAlphaLive"]
  }
}
EOF
git -C "${r_enr}" add -A && git -C "${r_enr}" commit -q -m "enroll in claim.json only"
out="$(bash "${PREFLIGHT}" --repo "${r_enr}" --base main 2>&1)"
rc=$?
assert_eq "${rc}" "1" "pr-live-enrollment: missing PR workflow path exits 1"
assert_contains "${out}" "pr-live-enrollment | FAIL |" "pr-live-enrollment: FAIL when missing workflow spec"

# 1d. Enrolled in both inventory and PR workflow spec -> PASS
cat >"${r_enr}/specs/ci-pr-workflows.d/postgres-scheduled-live.yml" <<'EOF'
schema_version: 1
workflows:
- file: postgres-scheduled-live.yml
  paths:
  - go/go.mod
  - go/internal/storage/postgres/alpha_live_test.go
  jobs:
  - scheduled-storage
EOF
git -C "${r_enr}" add -A && git -C "${r_enr}" commit -q -m "enroll in PR workflow spec"
out="$(bash "${PREFLIGHT}" --repo "${r_enr}" --base main 2>&1)"
rc=$?
assert_eq "${rc}" "0" "pr-live-enrollment: enrolled in inventory and workflow exits 0"
assert_contains "${out}" "pr-live-enrollment | PASS |" "pr-live-enrollment: PASS when fully enrolled"

# 1e. readiness.json trap: direct os.Getenv("ESHU_POSTGRES_DISPOSABLE") without fairness opt-in -> FAIL
cat >"${r_enr}/go/internal/storage/postgres/sub/beta_live_test.go" <<'EOF'
package sub
import ("os"; "testing")
func TestBetaLive(t *testing.T) {
	if os.Getenv("ESHU_POSTGRES_DISPOSABLE") != "1" {
		t.Skip("needs disposable")
	}
}
EOF
cat >"${r_enr}/scripts/lib/postgres_scheduled_inventory.d/readiness.json" <<'EOF'
{
  "go/internal/storage/postgres/sub/beta_live_test.go": {
    "group": "readiness",
    "tests": ["TestBetaLive"]
  }
}
EOF
cat >"${r_enr}/specs/ci-pr-workflows.d/postgres-scheduled-live.yml" <<'EOF'
schema_version: 1
workflows:
- file: postgres-scheduled-live.yml
  paths:
  - go/internal/storage/postgres/alpha_live_test.go
  - go/internal/storage/postgres/sub/beta_live_test.go
  jobs:
  - scheduled-storage
EOF
git -C "${r_enr}" add -A && git -C "${r_enr}" commit -q -m "add readiness test with disposable trap"
out="$(bash "${PREFLIGHT}" --repo "${r_enr}" --base main 2>&1)"
rc=$?
assert_eq "${rc}" "1" "pr-live-enrollment: readiness.json direct ESHU_POSTGRES_DISPOSABLE exits 1"
assert_contains "${out}" "pr-live-enrollment | FAIL |" "pr-live-enrollment: FAIL on readiness disposable trap"
assert_contains "${out}" "ESHU_POSTGRES_DISPOSABLE" "pr-live-enrollment: names disposable trap"

# 1f. readiness.json using reducerFairnessProofOptIn -> PASS
cat >"${r_enr}/go/internal/storage/postgres/sub/beta_live_test.go" <<'EOF'
package sub
import ("os"; "testing")
func TestBetaLive(t *testing.T) {
	_ = os.Getenv("ESHU_POSTGRES_DISPOSABLE")
	_ = reducerFairnessProofOptIn(t, "")
}
EOF
git -C "${r_enr}" add -A && git -C "${r_enr}" commit -q -m "use reducerFairnessProofOptIn"
out="$(bash "${PREFLIGHT}" --repo "${r_enr}" --base main 2>&1)"
rc=$?
assert_eq "${rc}" "0" "pr-live-enrollment: readiness.json with reducerFairnessProofOptIn exits 0"
assert_contains "${out}" "pr-live-enrollment | PASS |" "pr-live-enrollment: PASS when using reducerFairnessProofOptIn"

# 1g. Enrolled via specs/live-tests.d/live-tests-readiness*.generated.yaml (runner: live-postgres-readiness) -> PASS
mkdir -p "${r_enr}/specs/live-tests.d"
cat >"${r_enr}/specs/live-tests.d/live-tests-readiness-01.generated.yaml" <<'EOF'
tests:
  - file: go/internal/storage/postgres/gamma_live_test.go
    runner: live-postgres-readiness
EOF
cat >"${r_enr}/go/internal/storage/postgres/gamma_live_test.go" <<'EOF'
package postgres
import "testing"
func TestGammaLive(t *testing.T) {}
EOF
git -C "${r_enr}" add -A && git -C "${r_enr}" commit -q -m "add readiness-runner enrolled live test"
out="$(bash "${PREFLIGHT}" --repo "${r_enr}" --base main 2>&1)"
rc=$?
assert_eq "${rc}" "0" "pr-live-enrollment: readiness-runner generated YAML enrollment exits 0"
assert_contains "${out}" "pr-live-enrollment | PASS |" "pr-live-enrollment: PASS via live-tests-readiness*.generated.yaml"

# 1h. Enrolled via scripts/lib/reducer_contention_inventory.json -> PASS
cat >"${r_enr}/scripts/lib/reducer_contention_inventory.json" <<'EOF'
{
  "go/internal/storage/postgres/delta_live_test.go": {"group": "contention"}
}
EOF
cat >"${r_enr}/go/internal/storage/postgres/delta_live_test.go" <<'EOF'
package postgres
import "testing"
func TestDeltaLive(t *testing.T) {}
EOF
git -C "${r_enr}" add -A && git -C "${r_enr}" commit -q -m "add contention-inventory enrolled live test"
out="$(bash "${PREFLIGHT}" --repo "${r_enr}" --base main 2>&1)"
rc=$?
assert_eq "${rc}" "0" "pr-live-enrollment: reducer_contention_inventory.json enrollment exits 0"
assert_contains "${out}" "pr-live-enrollment | PASS |" "pr-live-enrollment: PASS via reducer_contention_inventory.json"

# 1i. Explicit --base main prefers origin/main when local main is stale behind origin/main
r_stale_pf="$(make_repo stale-base-preflight)"
mkdir -p "${r_stale_pf}/scripts/lib/postgres_scheduled_inventory.d" \
	"${r_stale_pf}/specs/ci-pr-workflows.d" \
	"${r_stale_pf}/go/internal/storage/postgres"
printf '{}\n' >"${r_stale_pf}/scripts/lib/postgres_scheduled_inventory.d/claim.json"
cat >"${r_stale_pf}/specs/ci-pr-workflows.d/postgres-scheduled-live.yml" <<'EOF'
schema_version: 1
workflows:
- file: postgres-scheduled-live.yml
  paths:
  - go/go.mod
EOF
git -C "${r_stale_pf}" add -A && git -C "${r_stale_pf}" commit -q -m "seed specs on local main"
git -C "${r_stale_pf}" checkout -q -b tmp-origin
printf 'package postgres\nimport "testing"\nfunc TestOldLive(t *testing.T) {}\n' >"${r_stale_pf}/go/internal/storage/postgres/old_live_test.go"
git -C "${r_stale_pf}" add -A && git -C "${r_stale_pf}" commit -q -m "merged on origin/main"
origin_sha="$(git -C "${r_stale_pf}" rev-parse HEAD)"
git -C "${r_stale_pf}" update-ref refs/remotes/origin/main "${origin_sha}"
git -C "${r_stale_pf}" checkout -q -b feat/docs "${origin_sha}"
git -C "${r_stale_pf}" branch -D -q tmp-origin
printf 'doc update\n' >>"${r_stale_pf}/README.md"
git -C "${r_stale_pf}" add README.md && git -C "${r_stale_pf}" commit -q -m "doc change"
out="$(bash "${PREFLIGHT}" --repo "${r_stale_pf}" --base main 2>&1)"
rc=$?
assert_eq "${rc}" "0" "preflight --base main: prefers origin/main over stale local main"
assert_contains "${out}" "pr-live-enrollment | PASS |" "preflight --base main: PASS without re-flagging already-merged origin/main live test"

# 1j. Revision expressions (--base HEAD~1, --base HEAD) are NOT rewritten to origin/HEAD~1 even when origin/HEAD exists
git -C "${r_stale_pf}" update-ref refs/remotes/origin/HEAD "${origin_sha}"
out="$(bash "${PREFLIGHT}" --repo "${r_stale_pf}" --base HEAD~1 2>&1)"
rc=$?
assert_eq "${rc}" "0" "preflight --base HEAD~1: stays HEAD~1 when origin/HEAD exists"
assert_contains "${out}" "pr-live-enrollment | PASS |" "preflight --base HEAD~1: does not rewrite to origin/HEAD~1"
out="$(bash "${PREFLIGHT}" --repo "${r_stale_pf}" --base HEAD 2>&1)"
rc=$?
assert_eq "${rc}" "0" "preflight --base HEAD: stays HEAD when origin/HEAD exists"
assert_contains "${out}" "pr-live-enrollment | PASS |" "preflight --base HEAD: does not rewrite to origin/HEAD"

# ============================================================================
# 2. cited-shas
# ============================================================================

r_sha="$(make_repo cited-shas)"
base_sha="$(git -C "${r_sha}" rev-parse HEAD)"
git -C "${r_sha}" checkout -q -b feat/sha
printf 'v1\n' >"${r_sha}/f.txt"
git -C "${r_sha}" add f.txt && git -C "${r_sha}" commit -q -m "pre-rebase commit"
orphan_sha="$(git -C "${r_sha}" rev-parse HEAD)"
# Rewrite commit so orphan_sha remains in git object store but is NOT an ancestor of HEAD.
git -C "${r_sha}" reset -q --hard main
printf 'v2\n' >"${r_sha}/f.txt"
git -C "${r_sha}" add f.txt && git -C "${r_sha}" commit -q -m "rebased commit"
head_sha="$(git -C "${r_sha}" rev-parse HEAD)"

# 2a. Ancestor SHAs (HEAD + base) + sha256 digest + numeric run ID -> PASS
body_ok="${work}/sha-ok.md"
make_pr_body "${body_ok}" "Verified at \`${head_sha:0:12}\` on base \`${base_sha:0:12}\`, image sha256:e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855 and sha256:0dedc6b3d060, run 1234567890"
out="$(bash "${PREFLIGHT}" --repo "${r_sha}" --base main --body "${body_ok}" 2>&1)"
rc=$?
assert_eq "${rc}" "0" "cited-shas: valid ancestors and ignored sha256/run IDs exit 0"
assert_contains "${out}" "cited-shas | PASS |" "cited-shas: PASS on ancestor SHAs and sha256 digests"

# 2b. Orphan pre-rebase commit SHA in backticks (8 chars) -> FAIL
body_orphan_bt="${work}/sha-orphan-bt.md"
make_pr_body "${body_orphan_bt}" "Verified at \`${orphan_sha:0:8}\`"
out="$(bash "${PREFLIGHT}" --repo "${r_sha}" --base main --body "${body_orphan_bt}" 2>&1)"
rc=$?
assert_eq "${rc}" "1" "cited-shas: orphan commit SHA in backticks exits 1"
assert_contains "${out}" "cited-shas | FAIL |" "cited-shas: FAIL on orphan commit SHA in backticks"
assert_contains "${out}" "${orphan_sha:0:8}" "cited-shas: names stale orphan SHA"

# 2c. Non-existent 12-char hex SHA after HEAD= -> FAIL
body_fake_head="${work}/sha-fake-head.md"
make_pr_body "${body_fake_head}" "HEAD=0dedc6b3d060"
out="$(bash "${PREFLIGHT}" --repo "${r_sha}" --base main --body "${body_fake_head}" 2>&1)"
rc=$?
assert_eq "${rc}" "1" "cited-shas: unknown 12-char SHA after HEAD= exits 1"
assert_contains "${out}" "cited-shas | FAIL |" "cited-shas: FAIL on stale HEAD= SHA"
assert_contains "${out}" "0dedc6b3d060" "cited-shas: names stale HEAD= SHA"

# ============================================================================
# 3. removed-sql-refs
# ============================================================================

r_sql="$(make_repo sql-refs)"
mkdir -p "${r_sql}/pkg/query"
cat >"${r_sql}/pkg/query/status.go" <<'EOF'
package query

const statusSQL = `
WITH ranked_generations AS (
	SELECT 1
),
raw_warning_rows AS (
	SELECT 2
)
SELECT * FROM raw_warning_rows
`
EOF
cat >"${r_sql}/pkg/query/status_untouched_test.go" <<'EOF'
package query

import "strings"

func checkMarker(q string) bool {
	return strings.Contains(q, "raw_warning_rows AS")
}
EOF
git -C "${r_sql}" add -A && git -C "${r_sql}" commit -q -m "seed CTE and test"
git -C "${r_sql}" checkout -q -b feat/cte

# 3a. Remove chained CTE while untouched *_test.go still references it -> FAIL
cat >"${r_sql}/pkg/query/status.go" <<'EOF'
package query

const statusSQL = `
WITH ranked_generations AS (
	SELECT 1
),
recent_warning_rows AS (
	SELECT 2
)
SELECT * FROM recent_warning_rows
`
EOF
git -C "${r_sql}" add -A && git -C "${r_sql}" commit -q -m "rename CTE without updating test"
out="$(bash "${PREFLIGHT}" --repo "${r_sql}" --base main 2>&1)"
rc=$?
assert_eq "${rc}" "1" "removed-sql-refs: untouched test referencing removed CTE exits 1"
assert_contains "${out}" "removed-sql-refs | FAIL |" "removed-sql-refs: FAIL on stale CTE reference"
assert_contains "${out}" "status_untouched_test.go" "removed-sql-refs: names untouched test file"
assert_contains "${out}" "raw_warning_rows" "removed-sql-refs: names removed CTE"

# 3b. Updating the referencing test in the branch clears the FAIL -> PASS
cat >"${r_sql}/pkg/query/status_untouched_test.go" <<'EOF'
package query

import "strings"

func checkMarker(q string) bool {
	return strings.Contains(q, "recent_warning_rows AS")
}
EOF
git -C "${r_sql}" add -A && git -C "${r_sql}" commit -q -m "update test to match new CTE"
out="$(bash "${PREFLIGHT}" --repo "${r_sql}" --base main 2>&1)"
rc=$?
assert_eq "${rc}" "0" "removed-sql-refs: updated test exits 0"
assert_contains "${out}" "removed-sql-refs | PASS |" "removed-sql-refs: PASS once test is updated"

# 3c. Reformatting a retained CTE (still on + line) -> PASS
git -C "${r_sql}" checkout -q main
git -C "${r_sql}" checkout -q -b feat/cte-reformat
cat >"${r_sql}/pkg/query/status.go" <<'EOF'
package query

const statusSQL = `
WITH ranked_generations AS (
	SELECT 1
), raw_warning_rows AS (
	SELECT 2
)
SELECT * FROM raw_warning_rows
`
EOF
git -C "${r_sql}" add -A && git -C "${r_sql}" commit -q -m "reformat retained CTE"
out="$(bash "${PREFLIGHT}" --repo "${r_sql}" --base main 2>&1)"
rc=$?
assert_eq "${rc}" "0" "removed-sql-refs: retained CTE on + line exits 0"
assert_contains "${out}" "removed-sql-refs | PASS |" "removed-sql-refs: PASS when CTE retained"

# ============================================================================
# 4. review-context.sh proof_requirements parity
# ============================================================================

check_review_ctx() {
	local name="$1"
	local rel_paths="$2"
	local expected_json="$3"
	local expected_text="$4"
	local dir
	dir="$(make_repo "rctx-${name}")"
	git -C "${dir}" checkout -q -b feat
	for rel in ${rel_paths}; do
		mkdir -p "${dir}/$(dirname "${rel}")"
		printf 'change\n' >"${dir}/${rel}"
	done
	git -C "${dir}" add -A && git -C "${dir}" commit -q -m "touch ${name}"
	local jout tout
	jout="$(cd "${dir}" && bash "${REVIEW_CTX}" --base main --json)"
	tout="$(cd "${dir}" && bash "${REVIEW_CTX}" --base main)"
	if python3 - "${jout}" "${expected_json}" <<'PYEOF'; then
import json, sys
got = json.loads(sys.argv[1])["proof_requirements"]
exp = json.loads(sys.argv[2])
assert got == exp, f"got={got} expected={exp}"
PYEOF
		ok "review-context --json proof_requirements (${name})"
	else
		no "review-context --json proof_requirements (${name})"
	fi
	assert_contains "${tout}" "Proof requirements (reviewd parity): ${expected_text}" "review-context text proof_requirements (${name})"
}

check_review_ctx "docs-only" "docs/notes.md" '[]' "none"
check_review_ctx "behavior-doc" "skills/eshu/demo/SKILL.md" '["focused-tests","contract-golden"]' "focused-tests, contract-golden"
check_review_ctx "postgres-reducer" "go/internal/storage/postgres/store.go go/internal/reducer/r.go" \
	'["focused-tests","race","live-postgres","contention","producer-consumer","scaled-perf","flow-diagram"]' \
	"focused-tests, race, live-postgres, contention, producer-consumer, scaled-perf, flow-diagram"
check_review_ctx "api-handler" "go/internal/query/http_handler.go" '["focused-tests","contract-golden"]' "focused-tests, contract-golden"
check_review_ctx "reducer-handler-not-api" "go/internal/reducer/handler.go" \
	'["focused-tests","race","contention","producer-consumer","scaled-perf","flow-diagram"]' \
	"focused-tests, race, contention, producer-consumer, scaled-perf, flow-diagram"
check_review_ctx "ui-tsx" "web/src/components/Panel.tsx" \
	'["focused-tests","ui-runtime"]' \
	"focused-tests, ui-runtime"
check_review_ctx "ui-ts-in-components" "web/src/components/panel_state.ts" \
	'["focused-tests","ui-runtime"]' \
	"focused-tests, ui-runtime"
check_review_ctx "ui-spec-not-runtime" "web/src/components/Panel.spec.tsx" \
	'["focused-tests"]' \
	"focused-tests"
check_review_ctx "non-ui-ts" "web/src/lib/format.ts" \
	'["focused-tests"]' \
	"focused-tests"

# 6. preflight.sh --title forwards PR title to check-shape.sh and notes body-only runs.
good_body="${work}/pr-good.md"
cp "${KIT_DIR}/skills/eshu/publish/scripts/testdata/pr-good.md" "${good_body}"
out="$(bash "${PREFLIGHT}" --repo "${r_enr}" --base main --body "${good_body}" --title "fix #123" 2>&1)"
rc=$?
assert_eq "${rc}" "1" "preflight --title RED: bare ticket title exits 1"
assert_contains "${out}" "shape | FAIL |" "preflight --title RED: emits shape FAIL"
assert_contains "${out}" "FAIL title:" "preflight --title RED: cites title failure"
out="$(bash "${PREFLIGHT}" --repo "${r_enr}" --base main --body "${good_body}" --title "fix(poller): cancel superseded reviews" 2>&1)"
rc=$?
assert_eq "${rc}" "0" "preflight --title GREEN: descriptive title exits 0"
assert_contains "${out}" "shape | PASS |" "preflight --title GREEN: emits shape PASS"
out="$(bash "${PREFLIGHT}" --repo "${r_enr}" --base main --body "${good_body}" 2>&1)"
rc=$?
assert_eq "${rc}" "0" "preflight body-only GREEN: exits 0"
assert_contains "${out}" "title not checked" "preflight body-only: notes title was not checked"
out="$(bash "${PREFLIGHT}" --repo "${r_enr}" --base main --issue --body "${good_body}" --title "fix #123" 2>&1)"
rc=$?
assert_eq "${rc}" "2" "preflight --issue --title RED: rejects unsupported combination with exit 2"
assert_contains "${out}" "--title is only supported for PR checks" "preflight --issue --title RED: explains rejection"

printf '\nreviewd-parity-preflight: %s passed, %s failed\n' "${passed}" "${failed}"
[[ "${failed}" -eq 0 ]]
