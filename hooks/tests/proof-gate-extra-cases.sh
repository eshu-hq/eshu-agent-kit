# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/tests/proof-gate-extra-cases.sh - sourced by test-proof-gate.sh.
# Covers DSN redaction false-positives, dynamic contract env parsing,
# cross-tree untested-source-diff, removed inline/env escape bypasses, and
# .pre-commit-hooks.yaml validation.
# shellcheck shell=bash

# ============================================================================
# 5. DSN false-positive GREEN, ESHU_POSTGRES_TEST_DSN + contract ADMIN_ENVS RED
# ============================================================================

R_PG2="${WORK}/pg-accuracy"
init_repo "${R_PG2}" "git@github.com:eshu-hq/eshu.git" 0
mkdir -p "${R_PG2}/scripts/lib/postgres_scheduled_inventory.d" \
	"${R_PG2}/specs/ci-pr-workflows.d" \
	"${R_PG2}/go/cmd/core-api" \
	"${R_PG2}/go/internal/query"
printf '{}\n' >"${R_PG2}/scripts/lib/postgres_scheduled_inventory.d/claim.json"
cat >"${R_PG2}/scripts/lib/postgres_scheduled_contract.py" <<'EOF'
DSNS = {"ack": "ESHU_POSTGRES_TEST_DSN"}
ADMIN_ENVS = {"custom": ("ESHU_TEST_CUSTOM_ADMIN_POSTGRES",)}
EOF
cat >"${R_PG2}/specs/ci-pr-workflows.d/postgres-scheduled-live.yml" <<'EOF'
schema_version: 1
workflows:
- file: postgres-scheduled-live.yml
  paths:
  - go/go.mod
EOF
git -C "${R_PG2}" add -A && git -C "${R_PG2}" commit -q -m "seed pg contract"
git -C "${R_PG2}" checkout -q -b feat/pg2

# GREEN: bare string comparison for redaction does NOT trigger pr-live-enrollment.
cat >"${R_PG2}/go/cmd/core-api/bounded_postgres_test.go" <<'EOF'
package main
import "testing"
func TestRedact(t *testing.T) {
	key := "ESHU_POSTGRES_DSN"
	if key == "ESHU_POSTGRES_DSN" {
		return
	}
	t.Fatal("unexpected")
}
EOF
git -C "${R_PG2}" add -A && git -C "${R_PG2}" commit -q -m "redaction unit test"
expect_allow "git push GREEN: bare string ESHU_POSTGRES_DSN redaction test not flagged" "${R_PG2}" "git push"

# RED: actual os.Getenv("ESHU_POSTGRES_TEST_DSN") triggers pr-live-enrollment.
cat >"${R_PG2}/go/internal/query/live_dsn_test.go" <<'EOF'
package query
import ("os"; "testing")
func TestLive(t *testing.T) {
	_ = os.Getenv("ESHU_POSTGRES_TEST_DSN")
}
EOF
git -C "${R_PG2}" add -A && git -C "${R_PG2}" commit -q -m "add os.Getenv ESHU_POSTGRES_TEST_DSN"
expect_block "git push RED: os.Getenv(ESHU_POSTGRES_TEST_DSN) requires enrollment" "${R_PG2}" "git push" "pr-live-enrollment"

# RED: dynamic ADMIN_ENVS entry from postgres_scheduled_contract.py triggers enrollment.
cat >"${R_PG2}/go/internal/query/live_dsn_test.go" <<'EOF'
package query
import ("os"; "testing")
func TestLive(t *testing.T) {
	_, _ = os.LookupEnv("ESHU_TEST_CUSTOM_ADMIN_POSTGRES")
}
EOF
git -C "${R_PG2}" add -A && git -C "${R_PG2}" commit -q -m "use contract ADMIN_ENVS var"
expect_block "git push RED: dynamic postgres_scheduled_contract ADMIN_ENVS var" "${R_PG2}" "git push" "pr-live-enrollment"

# ============================================================================
# 6. Cross-tree untested-source-diff RED + sibling-test GREEN
# ============================================================================

R_XTREE="${WORK}/cross-tree"
init_repo "${R_XTREE}" "git@github.com:eshu-hq/eshu.git" 0
git -C "${R_XTREE}" checkout -q -b feat/xtree
mkdir -p "${R_XTREE}/go/internal/query" "${R_XTREE}/apps/console/src"
printf 'package query\nfunc Serve() int { return 1 }\n' >"${R_XTREE}/go/internal/query/service.go"
printf 'test("unrelated", () => {});\n' >"${R_XTREE}/apps/console/src/unrelated.spec.ts"
git -C "${R_XTREE}" add -A && git -C "${R_XTREE}" commit -q -m "cross-tree unrelated test"
expect_block "git push RED: unrelated spec.ts does not satisfy go/internal/query/service.go" "${R_XTREE}" "git push" "go/internal/query/service.go"

# Adding same-package test + sibling script test passes.
printf 'package query\nimport "testing"\nfunc TestServe(t *testing.T) { if Serve() != 1 { t.Fail() } }\n' >"${R_XTREE}/go/internal/query/service_test.go"
mkdir -p "${R_XTREE}/scripts/dev"
printf '#!/usr/bin/env bash\necho ok\n' >"${R_XTREE}/scripts/dev/foo.sh"
printf '#!/usr/bin/env bash\necho pass\n' >"${R_XTREE}/scripts/test-foo.sh"
git -C "${R_XTREE}" add -A && git -C "${R_XTREE}" commit -q -m "add matching package and sibling tests"
expect_allow "git push GREEN: same-package Go test and sibling scripts/test-foo.sh" "${R_XTREE}" "git push"

# ============================================================================
# 7. No undocumented inline or env bypass for added-escape-hatches
# ============================================================================

R_NOBYP="${WORK}/no-bypass"
init_repo "${R_NOBYP}" "git@github.com:eshu-hq/eshu.git" 0
git -C "${R_NOBYP}" checkout -q -b feat/nobyp
mkdir -p "${R_NOBYP}/pkg/z"
cat >"${R_NOBYP}/pkg/z/z.go" <<'EOF'
package z
func F() int { return 1 } //nolint:gosec // proof-gate:allow
EOF
cat >"${R_NOBYP}/pkg/z/z_test.go" <<'EOF'
package z
import "testing"
func TestF(t *testing.T) { if F() != 1 { t.Fail() } }
EOF
git -C "${R_NOBYP}" add -A && git -C "${R_NOBYP}" commit -q -m "try undocumented bypass"
expect_block "git push RED: //nolint:gosec // proof-gate:allow is blocked" "${R_NOBYP}" "git push" "added-escape-hatches"
expect_block "git push RED: undocumented ESHU_PROOF_GATE_ALLOW_ESCAPE_HATCH=1 does not bypass" "${R_NOBYP}" "ESHU_PROOF_GATE_ALLOW_ESCAPE_HATCH=1 git push" "added-escape-hatches"

# ============================================================================
# 8. .pre-commit-hooks.yaml contract + direct entry + pre-commit try-repo
# ============================================================================

PC_ENTRY="$(
	KIT_ROOT="${KIT}" python3 - <<'PY'
import os, re, shlex, sys

path = os.path.join(os.environ["KIT_ROOT"], ".pre-commit-hooks.yaml")
text = open(path, encoding="utf-8").read()
fields = {}
for raw in text.splitlines():
    line = raw.strip()
    if not line or line.startswith("#"):
        continue
    if line.startswith("- "):
        line = line[2:].strip()
    if ":" in line:
        k, v = line.split(":", 1)
        fields[k.strip()] = v.strip()

assert fields.get("id") == "proof-gate", fields
assert fields.get("language") == "script", fields
assert fields.get("always_run") == "true", fields
assert fields.get("pass_filenames") == "false", fields
stages = [s.strip().strip("'\"") for s in fields.get("stages", "").strip("[]").split(",") if s.strip()]
assert stages == ["pre-push"], stages
entry = fields.get("entry", "")
tokens = shlex.split(entry)
assert tokens, entry
script_abs = os.path.join(os.environ["KIT_ROOT"], tokens[0])
assert os.path.isfile(script_abs) and os.access(script_abs, os.X_OK), script_abs
print(entry)
PY
)"
if [ -n "${PC_ENTRY}" ]; then
	ok ".pre-commit-hooks.yaml parses with id=proof-gate, language=script, stages=[pre-push], pass_filenames=false, executable entry"
else
	no ".pre-commit-hooks.yaml contract validation failed"
fi

if [ -n "${PC_ENTRY}" ]; then
	read -r -a pc_argv <<<"${PC_ENTRY}"
	if (cd "${R_UNTESTED}" && "${KIT}/${pc_argv[0]}" "${pc_argv[@]:1}" >/dev/null 2>&1); then
		no ".pre-commit-hooks.yaml entry RED on untested Go diff"
	else
		ok ".pre-commit-hooks.yaml entry RED on untested Go diff"
	fi
	if (cd "${R_DOC}" && "${KIT}/${pc_argv[0]}" "${pc_argv[@]:1}" >/dev/null 2>&1); then
		ok ".pre-commit-hooks.yaml entry GREEN on doc-only diff"
	else
		no ".pre-commit-hooks.yaml entry GREEN on doc-only diff"
	fi
fi

if command -v pre-commit >/dev/null 2>&1; then
	PC_HOOKREPO="${WORK}/pc-hookrepo"
	mkdir -p "${PC_HOOKREPO}/skills/eshu/executor-preflight/scripts"
	cp "${KIT}/.pre-commit-hooks.yaml" "${PC_HOOKREPO}/"
	cp "${KIT}/skills/eshu/executor-preflight/scripts/proof_gate.py" \
		"${KIT}/skills/eshu/executor-preflight/scripts/proof_gate_dsn_guard.py" \
		"${KIT}/skills/eshu/executor-preflight/scripts/proof_gate_equiv.py" \
		"${KIT}/skills/eshu/executor-preflight/scripts/proof_gate_escape_hatches.py" \
		"${KIT}/skills/eshu/executor-preflight/scripts/proof_gate_parity.py" \
		"${KIT}/skills/eshu/executor-preflight/scripts/proof_gate_perf_evidence.py" \
		"${KIT}/skills/eshu/executor-preflight/scripts/proof_gate_rules.py" \
		"${KIT}/skills/eshu/executor-preflight/scripts/proof_gate_trust.py" \
		"${KIT}/skills/eshu/executor-preflight/scripts/preflight_reviewd_parity.py" \
		"${PC_HOOKREPO}/skills/eshu/executor-preflight/scripts/"
	git -C "${PC_HOOKREPO}" init -q -b main
	git -C "${PC_HOOKREPO}" config user.email "dev@example.com"
	git -C "${PC_HOOKREPO}" config user.name "Test Dev"
	git -C "${PC_HOOKREPO}" add -A && git -C "${PC_HOOKREPO}" commit -q -m "hookrepo"
	if (cd "${R_UNTESTED}" && PRE_COMMIT_HOME="${WORK}/pchome" pre-commit try-repo "${PC_HOOKREPO}" proof-gate --hook-stage pre-push --all-files >/dev/null 2>&1); then
		no "pre-commit try-repo RED on untested Go diff"
	else
		ok "pre-commit try-repo RED on untested Go diff"
	fi
	if (cd "${R_DOC}" && PRE_COMMIT_HOME="${WORK}/pchome" pre-commit try-repo "${PC_HOOKREPO}" proof-gate --hook-stage pre-push --all-files >/dev/null 2>&1); then
		ok "pre-commit try-repo GREEN on doc-only diff"
	else
		no "pre-commit try-repo GREEN on doc-only diff"
	fi
fi

# ============================================================================
# 9. Re-read pointers: only print paths that exist in repo_dir + remediation
# ============================================================================

# 9a. Bare collector repo (no .agents/, no AGENTS.md/CONTRIBUTING.md)
R_BARE_COLL="${WORK}/bare-collector"
init_repo "${R_BARE_COLL}" "git@github.com:eshu-hq/eshu-collector-terraform-state.git" 0
git -C "${R_BARE_COLL}" checkout -q -b feat/bare
mkdir -p "${R_BARE_COLL}/internal/state"
printf 'package state\nfunc Parse() int { return 1 }\n' >"${R_BARE_COLL}/internal/state/parse.go"
git -C "${R_BARE_COLL}" add -A && git -C "${R_BARE_COLL}" commit -q -m "untested collector source"

run_hook "${HOOK}" "$(mk_payload "${R_BARE_COLL}" "git push origin feat/bare")"
if [ "${OUT_RC}" -eq 2 ] &&
	! printf '%s' "${OUT_STDERR}" | rg -q -F ".agents/skills/" &&
	printf '%s' "${OUT_STDERR}" | rg -q -F "Remediation:" &&
	printf '%s' "${OUT_STDERR}" | rg -q -F "Add focused unit tests"; then
	ok "collector repo without .agents/: omits dead .agents/skills/ paths and prints remediation"
else
	no "collector repo without .agents/: unexpected output (rc=${OUT_RC}, stderr=${OUT_STDERR})"
fi

json_out="$("${PROOF_PY}" --repo "${R_BARE_COLL}" --mode push --json 2>/dev/null || true)"
if JSON_OUT="${json_out}" python3 - <<'PY'; then
import json, os
doc = json.loads(os.environ["JSON_OUT"])
assert doc["ok"] is False
fail = doc["failures"][0]
assert fail["reread"] == [], fail["reread"]
assert "Add focused unit tests" in fail.get("remediation", ""), fail
PY
	ok "proof_gate.py --json: empty reread and populated remediation when no docs exist"
else
	no "proof_gate.py --json: unexpected reread/remediation (${json_out})"
fi

# 9b. Collector repo with AGENTS.md + CONTRIBUTING.md (still no .agents/)
R_DOC_COLL="${WORK}/doc-collector"
init_repo "${R_DOC_COLL}" "git@github.com:eshu-hq/eshu-collector-terraform-state.git" 0
printf '# Agents\n' >"${R_DOC_COLL}/AGENTS.md"
printf '# Contributing\n' >"${R_DOC_COLL}/CONTRIBUTING.md"
git -C "${R_DOC_COLL}" add -A && git -C "${R_DOC_COLL}" commit -q -m "add repo docs"
git -C "${R_DOC_COLL}" checkout -q -b feat/doc-coll
mkdir -p "${R_DOC_COLL}/internal/state"
cat >"${R_DOC_COLL}/internal/state/parse.go" <<'EOF'
package state
import "time"
func Parse() { time.Sleep(time.Millisecond) }
EOF
printf 'package state\nimport "testing"\nfunc TestParse(t *testing.T) { Parse() }\n' >"${R_DOC_COLL}/internal/state/parse_test.go"
git -C "${R_DOC_COLL}" add -A && git -C "${R_DOC_COLL}" commit -q -m "add escape hatch"

run_hook "${HOOK}" "$(mk_payload "${R_DOC_COLL}" "git push origin feat/doc-coll")"
if [ "${OUT_RC}" -eq 2 ] &&
	! printf '%s' "${OUT_STDERR}" | rg -q -F ".agents/skills/" &&
	printf '%s' "${OUT_STDERR}" | rg -q -F "Remediation:" &&
	printf '%s' "${OUT_STDERR}" | rg -q -F "escape hatches" &&
	printf '%s' "${OUT_STDERR}" | rg -q -F "AGENTS.md" &&
	printf '%s' "${OUT_STDERR}" | rg -q -F "CONTRIBUTING.md"; then
	ok "collector repo with AGENTS.md/CONTRIBUTING.md: prints remediation and existing repo docs, no .agents/skills/"
else
	no "collector repo with AGENTS.md/CONTRIBUTING.md: unexpected output (rc=${OUT_RC}, stderr=${OUT_STDERR})"
fi

run_hook "${HOOK}" "$(mk_payload "${R_DOC_COLL}" "gh pr create --title 't' --body-file ${WORK}/pr-bad-shape.md")"
if [ "${OUT_RC}" -eq 2 ] &&
	! printf '%s' "${OUT_STDERR}" | rg -q -F ".agents/skills/" &&
	printf '%s' "${OUT_STDERR}" | rg -q -F "Remediation:" &&
	printf '%s' "${OUT_STDERR}" | rg -q -F "AGENTS.md"; then
	ok "collector repo pr-shape failure: omits dead .agents/skills/publish/ path and prints remediation + existing docs"
else
	no "collector repo pr-shape failure: unexpected output (rc=${OUT_RC}, stderr=${OUT_STDERR})"
fi

# 9c. Repo where .agents/skills/code-review/references/proof-matrix.md DOES exist on disk
R_SKILL="${WORK}/with-skill-doc"
init_repo "${R_SKILL}" "git@github.com:eshu-hq/eshu.git" 0
mkdir -p "${R_SKILL}/.agents/skills/code-review/references" \
	"${R_SKILL}/.agents/skills/publish/references" \
	"${R_SKILL}/docs/public/reference"
printf '# Proof matrix\n' >"${R_SKILL}/.agents/skills/code-review/references/proof-matrix.md"
printf '# PR templates\n' >"${R_SKILL}/.agents/skills/publish/references/pr-templates.md"
printf '# Local testing\n' >"${R_SKILL}/docs/public/reference/local-testing.md"
git -C "${R_SKILL}" add -A && git -C "${R_SKILL}" commit -q -m "seed existing skill and local-testing docs"
git -C "${R_SKILL}" checkout -q -b feat/skill-doc
mkdir -p "${R_SKILL}/pkg/svc"
printf 'package svc\nfunc Run() int { return 1 }\n' >"${R_SKILL}/pkg/svc/run.go"
git -C "${R_SKILL}" add -A && git -C "${R_SKILL}" commit -q -m "add untested go"

run_hook "${HOOK}" "$(mk_payload "${R_SKILL}" "git push origin feat/skill-doc")"
if [ "${OUT_RC}" -eq 2 ] &&
	printf '%s' "${OUT_STDERR}" | rg -q -F ".agents/skills/code-review/references/proof-matrix.md" &&
	printf '%s' "${OUT_STDERR}" | rg -q -F "docs/public/reference/local-testing.md" &&
	! printf '%s' "${OUT_STDERR}" | rg -q -F ".agents/skills/golang-engineering/SKILL.md"; then
	ok "repo with proof-matrix.md on disk: prints existing skill + local-testing paths and omits missing golang-engineering path"
else
	no "repo with proof-matrix.md on disk: unexpected output (rc=${OUT_RC}, stderr=${OUT_STDERR})"
fi

run_hook "${HOOK}" "$(mk_payload "${R_SKILL}" "gh pr create --title 't' --body-file ${WORK}/pr-bad-shape.md")"
if [ "${OUT_RC}" -eq 2 ] &&
	printf '%s' "${OUT_STDERR}" | rg -q -F ".agents/skills/publish/references/pr-templates.md"; then
	ok "repo with pr-templates.md on disk: prints existing pr-templates.md path"
else
	no "repo with pr-templates.md on disk: unexpected output (rc=${OUT_RC}, stderr=${OUT_STDERR})"
fi

# 10. PR title hygiene in proof-gate (gh pr create and title-only gh pr edit).
expect_block "gh pr create RED: bare ticket title blocked" "${R_PR}" "gh pr create --title 'fix #123' --body-file ${WORK}/pr-good.md" "FAIL title"
expect_block "gh pr edit RED: title-only bare ticket edit blocked" "${R_PR}" "gh pr edit 42 --title 'fix(poller): #123'" "FAIL title"
expect_allow "gh pr edit GREEN: title-only descriptive edit allowed" "${R_PR}" "gh pr edit 42 --title 'fix(poller): cancel superseded reviews on repush'"
expect_allow "gh pr edit GREEN: title-only edit skips diff checks on untested repo" "${R_SKILL}" "gh pr edit 42 --title 'fix(poller): cancel superseded reviews on repush'"
