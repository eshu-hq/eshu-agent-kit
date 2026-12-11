#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/tests/test-proof-gate.sh - hermetic RED/GREEN tests for
# hooks/proof-gate.sh, skills/eshu/executor-preflight/scripts/proof_gate.py,
# hooks/muse/proof-gate.sh, hooks/agy/proof-gate.sh, and .pre-commit-hooks.yaml.
set -uo pipefail

export ESHU_SKILLS_TELEMETRY_OFF=1
unset KIT_PROOF_GATE_OFF CLAUDE_HOOK_ALLOW ESHU_PROOF_GATE_ALLOW_NO_TEST_DIFF \
	KIT_GLOBAL_HOOK KIT_HARNESS

KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PROOF_PY="${KIT}/skills/eshu/executor-preflight/scripts/proof_gate.py"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
export HOME="${WORK}/home" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
	GIT_AUTHOR_DATE="2026-01-01T00:00:00Z" GIT_COMMITTER_DATE="2026-01-01T00:00:00Z"
mkdir -p "${HOME}"

PASS=0
FAIL=0
ok() {
	PASS=$((PASS + 1))
	printf 'ok   %s\n' "$1"
}
no() {
	FAIL=$((FAIL + 1))
	printf 'FAIL %s\n' "$1" >&2
}

init_repo() { # <dir> [remote_url] [install_hooks:0|1]
	local dir="$1" remote="${2:-}" inst="${3:-0}"
	mkdir -p "${dir}"
	git -C "${dir}" init -q -b main
	git -C "${dir}" config user.email "dev@example.com"
	git -C "${dir}" config user.name "Test Dev"
	printf 'init\n' >"${dir}/README.md"
	git -C "${dir}" add README.md
	git -C "${dir}" commit -q -m "initial"
	[ -n "${remote}" ] && git -C "${dir}" remote add origin "${remote}"
	if [ "${inst}" = "1" ]; then
		"${KIT}/install.sh" --hooks --repo "${dir}" >/dev/null 2>&1
	fi
}

mk_payload() { # <cwd> <cmd> [tool_name]
	CWD_ARG="$1" CMD_ARG="$2" TOOL_ARG="${3:-Bash}" python3 - <<'PY'
import json, os
print(json.dumps({
    "session_id": "test-proof-gate-session",
    "tool_name": os.environ["TOOL_ARG"],
    "cwd": os.environ["CWD_ARG"],
    "tool_input": {"command": os.environ["CMD_ARG"]},
}))
PY
}

mk_agy_payload() { # <cwd> <cmd>
	CWD_ARG="$1" CMD_ARG="$2" python3 - <<'PY'
import json, os
print(json.dumps({
    "hookEventName": "PreToolUse",
    "conversationId": "agy-conv-proof-gate",
    "cwd": os.environ["CWD_ARG"],
    "toolCall": {
        "id": "call-1",
        "name": "run_command",
        "args": {"CommandLine": os.environ["CMD_ARG"]},
    },
}))
PY
}

# Install hooks once into a pinned repo to test installed symlinks and wrappers.
PINNED="${WORK}/pinned-eshu"
init_repo "${PINNED}" "git@github.com:eshu-hq/eshu.git" 1
HOOK="${PINNED}/.claude/hooks/proof-gate.sh"
MUSE_HOOK="${PINNED}/.muse/hooks/proof-gate.sh"
AGY_HOOK="${PINNED}/.agy/hooks/proof-gate.sh"

run_hook() { # <hook_path> <payload>
	local h="$1" pl="$2"
	OUT_STDERR=""
	OUT_RC=0
	OUT_STDERR="$(printf '%s' "${pl}" | bash "${h}" 2>&1 >/dev/null)" || OUT_RC=$?
}

expect_block() { # <name> <cwd> <cmd> [must_contain]
	local name="$1" cwd="$2" cmd="$3" want="${4:-}"
	run_hook "${HOOK}" "$(mk_payload "${cwd}" "${cmd}")"
	if [ "${OUT_RC}" -eq 2 ] && { [ -z "${want}" ] || printf '%s' "${OUT_STDERR}" | rg -q -F -- "${want}"; }; then
		ok "${name}"
	else
		no "${name} (rc=${OUT_RC}, stderr=${OUT_STDERR})"
	fi
}

expect_allow() { # <name> <cwd> <cmd>
	local name="$1" cwd="$2" cmd="$3"
	run_hook "${HOOK}" "$(mk_payload "${cwd}" "${cmd}")"
	if [ "${OUT_RC}" -eq 0 ]; then
		ok "${name}"
	else
		no "${name} (rc=${OUT_RC}, stderr=${OUT_STDERR})"
	fi
}

# ============================================================================
# 1. git push RED: untested source diff, escape hatches, SQL CTE, enrollment
# ============================================================================

# 1a. Untested Go source diff -> BLOCK; also verify direct proof_gate.py with no --repo.
R_UNTESTED="${WORK}/untested-go"
init_repo "${R_UNTESTED}" "git@github.com:eshu-hq/eshu-api.git" 0
git -C "${R_UNTESTED}" checkout -q -b feat/untested
mkdir -p "${R_UNTESTED}/pkg/svc"
printf 'package svc\nfunc Run() int { return 1 }\n' >"${R_UNTESTED}/pkg/svc/run.go"
git -C "${R_UNTESTED}" add -A && git -C "${R_UNTESTED}" commit -q -m "add untested go"
expect_block "git push RED: untested Go source diff" "${R_UNTESTED}" "git push origin feat/untested" "untested-source-diff"
expect_block "git -C push RED: from unrelated cwd" "${WORK}" "git -C ${R_UNTESTED} push origin feat/untested" "untested-source-diff"
expect_allow "git push GREEN: ESHU_PROOF_GATE_ALLOW_NO_TEST_DIFF=1 override" "${R_UNTESTED}" "ESHU_PROOF_GATE_ALLOW_NO_TEST_DIFF=1 git push origin feat/untested"
expect_allow "git push GREEN: CLAUDE_HOOK_ALLOW=1 prefix override" "${R_UNTESTED}" "CLAUDE_HOOK_ALLOW=1 git push origin feat/untested"
expect_allow "git push GREEN: --dry-run skipped" "${R_UNTESTED}" "git push --dry-run origin feat/untested"
expect_allow "git push GREEN: --delete skipped" "${R_UNTESTED}" "git push --delete origin feat/untested"
expect_allow "git push GREEN: :branch deletion refspec skipped" "${R_UNTESTED}" "git push origin :feat/untested"

# Direct CLI check with NO --repo flag (pre-commit contract)
if (cd "${R_UNTESTED}" && "${PROOF_PY}" --mode push >/dev/null 2>&1); then
	no "proof_gate.py direct no --repo RED on untested Go diff"
else
	ok "proof_gate.py direct no --repo RED on untested Go diff"
fi

# 1b. Added Go escape hatches (t.Skip(, //nolint, #nosec, time.Sleep() -> BLOCK
R_ESC="${WORK}/escape-hatch"
init_repo "${R_ESC}" "git@github.com:eshu-hq/eshu.git" 0
git -C "${R_ESC}" checkout -q -b feat/esc
mkdir -p "${R_ESC}/pkg/x"
cat >"${R_ESC}/pkg/x/x.go" <<'EOF'
package x
import "time"
func Do() {
	time.Sleep(time.Second)
}
EOF
cat >"${R_ESC}/pkg/x/x_test.go" <<'EOF'
package x
import "testing"
func TestDo(t *testing.T) {
	t.Skip("later")
}
EOF
git -C "${R_ESC}" add -A && git -C "${R_ESC}" commit -q -m "add escape hatches"
expect_block "git push RED: added t.Skip( and time.Sleep(" "${R_ESC}" "git push" "added-escape-hatches"

# Clean code with string literal containing "t.Skip(" does NOT false-positive.
cat >"${R_ESC}/pkg/x/x.go" <<'EOF'
package x
func Do() string { return "t.Skip( and //nolint" }
EOF
cat >"${R_ESC}/pkg/x/x_test.go" <<'EOF'
package x
import "testing"
func TestDo(t *testing.T) {
	if Do() == "" {
		t.Fatal("empty")
	}
}
EOF
git -C "${R_ESC}" add -A && git -C "${R_ESC}" commit -q -m "remove escape hatches"
expect_allow "git push GREEN: clean Go diff with test and literal string" "${R_ESC}" "git push"

# 1c. Unenrolled DSN-gated test + readiness.json ESHU_POSTGRES_DISPOSABLE trap
R_PG="${WORK}/pg-enroll"
init_repo "${R_PG}" "git@github.com:eshu-hq/eshu.git" 0
mkdir -p "${R_PG}/scripts/lib/postgres_scheduled_inventory.d" \
	"${R_PG}/specs/ci-pr-workflows.d" \
	"${R_PG}/go/internal/storage/postgres" \
	"${R_PG}/go/internal/reducer"
printf '{}\n' >"${R_PG}/scripts/lib/postgres_scheduled_inventory.d/claim.json"
printf '{}\n' >"${R_PG}/scripts/lib/postgres_scheduled_inventory.d/readiness.json"
cat >"${R_PG}/specs/ci-pr-workflows.d/postgres-scheduled-live.yml" <<'EOF'
schema_version: 1
workflows:
- file: postgres-scheduled-live.yml
  paths:
  - go/go.mod
EOF
git -C "${R_PG}" add -A && git -C "${R_PG}" commit -q -m "seed pg specs"
git -C "${R_PG}" checkout -q -b feat/pg

cat >"${R_PG}/go/internal/reducer/dsn_test.go" <<'EOF'
package reducer
import ("os"; "testing")
func TestDSN(t *testing.T) {
	_ = os.Getenv("ESHU_POSTGRES_DSN")
}
EOF
git -C "${R_PG}" add -A && git -C "${R_PG}" commit -q -m "add unenrolled DSN test"
expect_block "git push RED: unenrolled DSN-gated *_test.go" "${R_PG}" "git push" "pr-live-enrollment"

# Enroll in readiness.json with direct ESHU_POSTGRES_DISPOSABLE trap -> still BLOCK
cat >"${R_PG}/go/internal/reducer/dsn_test.go" <<'EOF'
package reducer
import ("os"; "testing")
func TestDSN(t *testing.T) {
	_ = os.Getenv("ESHU_POSTGRES_DISPOSABLE")
}
EOF
cat >"${R_PG}/scripts/lib/postgres_scheduled_inventory.d/readiness.json" <<'EOF'
{
  "go/internal/reducer/dsn_test.go": {"group": "readiness", "tests": ["TestDSN"]}
}
EOF
cat >"${R_PG}/specs/ci-pr-workflows.d/postgres-scheduled-live.yml" <<'EOF'
schema_version: 1
workflows:
- file: postgres-scheduled-live.yml
  paths:
  - go/internal/reducer/dsn_test.go
EOF
git -C "${R_PG}" add -A && git -C "${R_PG}" commit -q -m "enroll with readiness disposable trap"
expect_block "git push RED: readiness.json ESHU_POSTGRES_DISPOSABLE trap" "${R_PG}" "git push" "readiness.json"

# Fix trap using reducerFairnessProofOptIn -> GREEN
cat >"${R_PG}/go/internal/reducer/dsn_test.go" <<'EOF'
package reducer
import ("os"; "testing")
func TestDSN(t *testing.T) {
	_ = os.Getenv("ESHU_POSTGRES_DISPOSABLE")
	_ = reducerFairnessProofOptIn(t, "")
}
EOF
git -C "${R_PG}" add -A && git -C "${R_PG}" commit -q -m "fix disposable trap"
expect_allow "git push GREEN: enrolled live test with reducerFairnessProofOptIn" "${R_PG}" "git push"

# 1d. Removed SQL CTE referenced by untouched *_test.go -> BLOCK
R_SQL="${WORK}/sql-cte"
init_repo "${R_SQL}" "git@github.com:eshu-hq/eshu.git" 0
mkdir -p "${R_SQL}/pkg/q"
cat >"${R_SQL}/pkg/q/query.go" <<'EOF'
package q
const sqlText = `
WITH old_cte_rows AS (SELECT 1)
SELECT * FROM old_cte_rows
`
EOF
cat >"${R_SQL}/pkg/q/other_test.go" <<'EOF'
package q
import "strings"
func checkSQL(s string) bool { return strings.Contains(s, "old_cte_rows") }
EOF
cat >"${R_SQL}/pkg/q/query_test.go" <<'EOF'
package q
import "testing"
func TestQ(t *testing.T) {}
EOF
git -C "${R_SQL}" add -A && git -C "${R_SQL}" commit -q -m "seed sql cte"
git -C "${R_SQL}" checkout -q -b feat/sql
cat >"${R_SQL}/pkg/q/query.go" <<'EOF'
package q
const sqlText = `
WITH new_cte_rows AS (SELECT 1)
SELECT * FROM new_cte_rows
`
EOF
printf '// touched\n' >>"${R_SQL}/pkg/q/query_test.go"
git -C "${R_SQL}" add -A && git -C "${R_SQL}" commit -q -m "remove old_cte_rows"
expect_block "git push RED: dangling removed SQL CTE ref" "${R_SQL}" "git push" "removed-sql-refs"

# ============================================================================
# 2. Doc-only diff, non-eshu repo, and collector-repo scenario
# ============================================================================

R_DOC="${WORK}/doc-only"
init_repo "${R_DOC}" "git@github.com:eshu-hq/eshu-cli.git" 0
git -C "${R_DOC}" checkout -q -b feat/docs
printf 'Updated docs.\n' >>"${R_DOC}/README.md"
git -C "${R_DOC}" add -A && git -C "${R_DOC}" commit -q -m "doc update"
expect_allow "git push GREEN: doc-only diff" "${R_DOC}" "git push"

R_OTHER="${WORK}/other-org"
init_repo "${R_OTHER}" "git@github.com:other-org/random-repo.git" 0
git -C "${R_OTHER}" checkout -q -b feat/x
printf 'package p\nfunc F() {}\n' >"${R_OTHER}/f.go"
git -C "${R_OTHER}" add -A && git -C "${R_OTHER}" commit -q -m "untested in non-eshu repo"
expect_allow "git push GREEN: non-eshu repo silent pass" "${R_OTHER}" "git push"

# Collector repo: eshu-hq/* remote, NO .pre-commit-config.yaml, NO .agent-kit-version
R_COLL="${WORK}/eshu-collector-aws-cloud"
init_repo "${R_COLL}" "git@github.com:eshu-hq/eshu-collector-aws-cloud.git" 0
git -C "${R_COLL}" checkout -q -b feat/aws
mkdir -p "${R_COLL}/internal/aws"
printf 'package aws\nfunc Collect() int { return 42 }\n' >"${R_COLL}/internal/aws/collect.go"
git -C "${R_COLL}" add -A && git -C "${R_COLL}" commit -q -m "add collector code without tests"
expect_block "collector repo RED: untested Go diff without .agent-kit-version" "${R_COLL}" "git push origin feat/aws" "untested-source-diff"
printf 'package aws\nimport "testing"\nfunc TestCollect(t *testing.T) { if Collect() != 42 { t.Fail() } }\n' >"${R_COLL}/internal/aws/collect_test.go"
git -C "${R_COLL}" add -A && git -C "${R_COLL}" commit -q -m "add collector test"
expect_allow "collector repo GREEN: with Go test" "${R_COLL}" "git push origin feat/aws"

# ============================================================================
# 3. gh pr create / gh pr edit RED & GREEN
# ============================================================================

R_PR="${WORK}/pr-reducer"
init_repo "${R_PR}" "git@github.com:eshu-hq/eshu.git" 0
git -C "${R_PR}" checkout -q -b feat/reducer
mkdir -p "${R_PR}/go/internal/reducer"
printf 'package reducer\nfunc Step() int { return 1 }\n' >"${R_PR}/go/internal/reducer/step.go"
git -C "${R_PR}" add -A && git -C "${R_PR}" commit -q -m "orphan commit"
ORPHAN_SHA="$(git -C "${R_PR}" rev-parse --short=10 HEAD)"
git -C "${R_PR}" reset -q --hard main
mkdir -p "${R_PR}/go/internal/reducer"
printf 'package reducer\nfunc Step() int { return 2 }\n' >"${R_PR}/go/internal/reducer/step.go"
printf 'package reducer\nimport "testing"\nfunc TestStep(t *testing.T) { if Step() != 2 { t.Fail() } }\n' >"${R_PR}/go/internal/reducer/step_test.go"
git -C "${R_PR}" add -A && git -C "${R_PR}" commit -q -m "final reducer change"
HEAD_SHA="$(git -C "${R_PR}" rev-parse --short=10 HEAD)"

cat >"${WORK}/pr-missing-race-perf.md" <<EOF
Refs #180.

**Updates reducer step logic for deterministic batching.**

| At a glance | |
|---|---|
| Scope | Reducer step logic |

## Proof

Ran \`go test ./go/internal/reducer/...\` (PASS) at \`${HEAD_SHA}\`.
Contention, producer-consumer, and flow-diagram topology unchanged.

**NOT_CHECKED:** live cluster run.
EOF

expect_block "gh pr create RED: missing -race and scaled-perf numbers" "${R_PR}" "gh pr create --title 't' --body-file ${WORK}/pr-missing-race-perf.md" "scaled-perf"
expect_block "gh pr create RED: flags missing race" "${R_PR}" "gh pr create --title 't' --body-file ${WORK}/pr-missing-race-perf.md" "\`race\`"

cat >"${WORK}/pr-stale-sha.md" <<EOF
Refs #180.

**Updates reducer step logic for deterministic batching.**

| At a glance | |
|---|---|
| Scope | Verified at \`${ORPHAN_SHA}\` |

## Proof

- focused-tests: \`go test -race ./go/internal/reducer/...\` PASS at \`${ORPHAN_SHA}\`
- scaled-perf: before 120ms -> after 18ms (p95 on 10k rows)
- contention: 16 concurrent workers passed
- producer-consumer: replay quiesced
- flow-diagram: topology unchanged

**NOT_CHECKED:** live cluster run.
EOF
expect_block "gh pr create RED: stale pre-rebase cited SHA" "${R_PR}" "gh pr create --title 't' --body-file ${WORK}/pr-stale-sha.md" "cited-shas"

cat >"${WORK}/pr-bad-shape.md" <<'EOF'
Just a flat line with no Refs or glance table.
EOF
expect_block "gh pr create RED: bad PR body shape" "${R_PR}" "gh pr create --title 't' --body-file ${WORK}/pr-bad-shape.md" "check-shape.sh --pr"
expect_block "gh pr edit RED: body-editing gh pr edit blocks bad body" "${R_PR}" "gh pr edit 42 --body-file ${WORK}/pr-bad-shape.md" "check-shape.sh --pr"

cat >"${WORK}/pr-good.md" <<EOF
Refs #180.

**Updates reducer step logic for deterministic batching.**

| At a glance | |
|---|---|
| Scope | Reducer step logic and unit test |
| Proof | Verified at \`${HEAD_SHA}\` |

## Proof

- focused-tests: \`go test -race ./go/internal/reducer/...\` PASS at \`${HEAD_SHA}\`
- race: \`go test -race ./go/internal/reducer/...\` PASS
- scaled-perf: before 120ms -> after 18ms (p95 on 10k rows)
- contention: 16 concurrent workers contention test passed
- producer-consumer: replay quiesced with zero re-enqueues
- flow-diagram: topology unchanged (work stays inside reducer stage)

**NOT_CHECKED:** live cluster run (hermetic unit run only).
EOF
expect_allow "gh pr create GREEN: valid PR body with proof rows and HEAD SHA" "${R_PR}" "gh pr create --title 't' --body-file ${WORK}/pr-good.md"
expect_allow "gh pr edit GREEN: body-editing with valid body" "${R_PR}" "gh pr edit 42 --body-file ${WORK}/pr-good.md"
cat >"${WORK}/pr-not-run.md" <<EOF
Refs #180.

**Updates reducer step logic for deterministic batching.**

| At a glance | |
|---|---|
| Scope | Reducer step logic and unit test |
| Proof | Verified at \`${HEAD_SHA}\` |

## Proof

- focused-tests: \`go test ./go/internal/reducer/...\` PASS at \`${HEAD_SHA}\`
- race: not_run (needs the full race lane; CI go-race runs it)
- scaled-perf: not_run (no QA corpus until this is deployed; owed after deploy)
- contention: not_run (needs a live Postgres, not available locally)
- producer-consumer: not_run (replay needs the deployed pipeline)
- flow-diagram: topology unchanged (work stays inside reducer stage)

**NOT_CHECKED:** live cluster run.
EOF
expect_allow "gh pr create GREEN: honest not_run rows with a reason are accepted" "${R_PR}" "gh pr create --title 't' --body-file ${WORK}/pr-not-run.md"

cat >"${WORK}/pr-not-run-bare.md" <<EOF
Refs #180.

**Updates reducer step logic for deterministic batching.**

| At a glance | |
|---|---|
| Scope | Reducer step logic and unit test |

## Proof

- focused-tests: \`go test ./go/internal/reducer/...\` PASS at \`${HEAD_SHA}\`
- race: not_run
- scaled-perf: not_run
- contention: not_run
- producer-consumer: not_run
- flow-diagram: topology unchanged

**NOT_CHECKED:** live cluster run.
EOF
expect_block "gh pr create RED: not_run without a reason is not accepted" "${R_PR}" "gh pr create --title 't' --body-file ${WORK}/pr-not-run-bare.md" "needs a reason"

cat >"${WORK}/pr-not-run-one.md" <<EOF
Refs #180.

**Updates reducer step logic for deterministic batching.**

| At a glance | |
|---|---|
| Scope | Reducer step logic and unit test |

## Proof

- focused-tests: \`go test ./go/internal/reducer/...\` PASS at \`${HEAD_SHA}\`
- race: not_run (needs the full race lane; CI go-race runs it)

**NOT_CHECKED:** live cluster run.
EOF
expect_block "gh pr create RED: a not_run row for race does not cover scaled-perf" "${R_PR}" "gh pr create --title 't' --body-file ${WORK}/pr-not-run-one.md" "scaled-perf"

expect_allow "gh pr edit GREEN: non-body edit (--add-label) ignored" "${R_PR}" "gh pr edit 42 --add-label bug"
expect_allow "gh pr create GREEN: cross-repo unrelated org fails open" "${R_PR}" "gh pr create --repo other-org/other --title 't' --body-file ${WORK}/pr-bad-shape.md"

# Piped stdin `--body-file -`: fails open on body checks, STILL runs diff checks!
expect_block "gh pr create piped stdin RED: still runs diff checks on untested repo" "${R_UNTESTED}" "cat ${WORK}/pr-bad-shape.md | gh pr create --title 't' --body-file -" "untested-source-diff"
expect_allow "gh pr create piped stdin GREEN: fails open on body checks when diff clean" "${R_PR}" "cat ${WORK}/pr-bad-shape.md | gh pr create --title 't' --body-file -"

# ui-runtime trigger check
R_UI="${WORK}/ui-repo"
init_repo "${R_UI}" "git@github.com:eshu-hq/eshu-ui.git" 0
git -C "${R_UI}" checkout -q -b feat/ui
mkdir -p "${R_UI}/web/src/components"
printf 'export function Card() { return <div/>; }\n' >"${R_UI}/web/src/components/Card.tsx"
printf 'test("card", () => {});\n' >"${R_UI}/web/src/components/Card.spec.tsx"
git -C "${R_UI}" add -A && git -C "${R_UI}" commit -q -m "add ui card"
cat >"${WORK}/pr-ui-missing.md" <<'EOF'
Refs #180.

**Adds Card component.**

| At a glance | |
|---|---|
| Scope | Card component |

## Proof

- focused-tests: `npm test` PASS

**NOT_CHECKED:** browser run.
EOF
expect_block "gh pr create RED: ui-runtime missing for .tsx component" "${R_UI}" "gh pr create --title 't' --body-file ${WORK}/pr-ui-missing.md" "ui-runtime"

# ============================================================================
# 4. Muse and agy adapter wrappers + <1000ms timing check
# ============================================================================

run_hook "${MUSE_HOOK}" "$(mk_payload "${R_UNTESTED}" "git push origin feat/untested" "bash")"
if [ "${OUT_RC}" -eq 2 ] && printf '%s' "${OUT_STDERR}" | rg -q -F "untested-source-diff"; then
	ok "muse wrapper blocks untested git push with exit 2"
else
	no "muse wrapper blocks untested git push (rc=${OUT_RC}, stderr=${OUT_STDERR})"
fi

agy_out="$(printf '%s' "$(mk_agy_payload "${R_UNTESTED}" "git push origin feat/untested")" | bash "${AGY_HOOK}" 2>/dev/null)"
agy_rc=$?
if [ "${agy_rc}" -eq 0 ] && printf '%s' "${agy_out}" | rg -q '"decision": "deny"' && printf '%s' "${agy_out}" | rg -q 'untested-source-diff'; then
	ok "agy wrapper emits decision=deny JSON and exits 0"
else
	no "agy wrapper emits decision=deny JSON (rc=${agy_rc}, out=${agy_out})"
fi

# Timing check: full hook execution on gh pr create with body must be < 1000ms.
elapsed_ms="$(
	HOOK_PATH="${HOOK}" PAYLOAD="$(mk_payload "${R_PR}" "gh pr create --title t --body-file ${WORK}/pr-good.md")" python3 - <<'PY'
import os, subprocess, time
t0 = time.monotonic()
res = subprocess.run(["bash", os.environ["HOOK_PATH"]], input=os.environ["PAYLOAD"], text=True, capture_output=True)
ms = int((time.monotonic() - t0) * 1000)
assert res.returncode == 0, (res.returncode, res.stderr)
print(ms)
PY
)"
if [ -n "${elapsed_ms}" ] && [ "${elapsed_ms}" -lt 1000 ]; then
	ok "timing: hook completed in ${elapsed_ms}ms (<1000ms)"
else
	no "timing: hook took ${elapsed_ms:-error}ms (>=1000ms)"
fi

# shellcheck source=hooks/tests/proof-gate-extra-cases.sh
. "${KIT}/hooks/tests/proof-gate-extra-cases.sh"

printf '\ntest-proof-gate: %d passed, %d failed\n' "${PASS}" "${FAIL}"
[ "${FAIL}" -eq 0 ]
