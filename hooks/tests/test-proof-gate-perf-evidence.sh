#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# Regression suite for proof-gate `pr-performance-evidence` check (mirroring
# eshu's scripts/verify-performance-evidence.sh on `gh pr create` / `gh pr edit`).
set -euo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HOOK="${KIT_DIR}/hooks/proof-gate.sh"

PASS=0
FAIL=0
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

ok() {
	printf '  PASS: %s\n' "$1"
	PASS=$((PASS + 1))
}
fail() {
	printf '  FAIL: %s\n' "$1" >&2
	FAIL=$((FAIL + 1))
}

OUT_RC=0
OUT_STDERR=""

run_hook() { # <cwd> <command> [global_flag]
	local cwd="$1" cmd="$2" glob="${3:-}"
	local payload err_file="${WORK}/err.txt"
	payload="$(python3 -c 'import json,sys; print(json.dumps({"session_id":"perf12345678","cwd":sys.argv[1],"tool_name":"Bash","tool_input":{"command":sys.argv[2]}}))' "${cwd}" "${cmd}")"
	set +e
	if [ -n "${glob}" ]; then
		KIT_GLOBAL_HOOK=1 ESHU_SKILLS_TELEMETRY_OFF=1 bash "${HOOK}" <<<"${payload}" >/dev/null 2>"${err_file}"
	else
		KIT_GLOBAL_HOOK= ESHU_SKILLS_TELEMETRY_OFF=1 bash "${HOOK}" <<<"${payload}" >/dev/null 2>"${err_file}"
	fi
	OUT_RC=$?
	set -e
	OUT_STDERR="$(cat "${err_file}")"
}

mk_eshu_repo() { # <dir> [with_gate=1]
	local d="$1" with_gate="${2:-1}"
	mkdir -p "${d}/go/internal/storage/postgres" "${d}/go/internal/misc" "${d}/deploy/helm/eshu"
	git -C "${d}" init -q -b main
	git -C "${d}" config user.name "Test"
	git -C "${d}" config user.email "test@example.com"
	git -C "${d}" remote add origin "https://github.com/eshu-hq/eshu.git"
	printf 'v0.0.0\n' >"${d}/.agent-kit-version"
	if [ "${with_gate}" = "1" ]; then
		mkdir -p "${d}/scripts"
		printf '#!/usr/bin/env bash\nexit 0\n' >"${d}/scripts/verify-performance-evidence.sh"
	fi
	printf 'package postgres\n\nfunc Foo() int { return 1 }\n' >"${d}/go/internal/storage/postgres/foo.go"
	printf 'package postgres\n\nimport "testing"\nfunc TestFoo(t *testing.T) {}\n' >"${d}/go/internal/storage/postgres/foo_test.go"
	printf 'package misc\n\nfunc Bar() int { return 1 }\n' >"${d}/go/internal/misc/bar.go"
	printf 'package misc\n\nimport "testing"\nfunc TestBar(t *testing.T) {}\n' >"${d}/go/internal/misc/bar_test.go"
	printf 'workers: 1\n' >"${d}/deploy/helm/eshu/values.yaml"
	git -C "${d}" add -A
	git -C "${d}" commit -q -m "base"
	git -C "${d}" update-ref refs/remotes/origin/main HEAD
	git -C "${d}" checkout -q -b feat/test
}

write_base_pr_body() { # <path> <extra-lines>
	cat >"$1" <<EOF
Refs #123

**Update storage query path and tests.**

| At a glance | |
| --- | --- |
| Scope | \`go/internal/storage/postgres\` |
| Risk | Low |

## Proof

- focused-tests: \`go test ./internal/storage/postgres/...\` PASS
- live-postgres: \`ESHU_POSTGRES_DSN=... go test ./internal/storage/postgres/...\` PASS
- scaled-perf: 10ms -> 5ms (2x faster)
${2}
EOF
}

# 1. Hot postgres change without markers -> RED.
R1="${WORK}/r1"
mk_eshu_repo "${R1}" 1
printf 'package postgres\n\nfunc Foo() int { return 2 }\n' >"${R1}/go/internal/storage/postgres/foo.go"
printf 'package postgres\n\nimport "testing"\nfunc TestFoo(t *testing.T) { _ = Foo() }\n' >"${R1}/go/internal/storage/postgres/foo_test.go"
git -C "${R1}" add -A && git -C "${R1}" commit -q -m "hot change"

write_base_pr_body "${WORK}/body_none.md" ""
run_hook "${R1}" "gh pr create --title 't' --body-file ${WORK}/body_none.md"
if [ "${OUT_RC}" -eq 2 ] && grep -q 'pr-performance-evidence' <<<"${OUT_STDERR}" && grep -q 'No-Regression Evidence:' <<<"${OUT_STDERR}" && grep -q 'Observability Evidence:' <<<"${OUT_STDERR}"; then
	ok "RED: hot postgres PR missing both markers is blocked"
else
	fail "RED: expected pr-performance-evidence block (rc=${OUT_RC}, stderr=${OUT_STDERR})"
fi

# 2. Only Performance marker, missing Observability marker -> RED.
write_base_pr_body "${WORK}/body_perf_only.md" "- No-Regression Evidence: unchanged plan (5ms -> 5ms)"
run_hook "${R1}" "gh pr edit 42 --body-file ${WORK}/body_perf_only.md"
if [ "${OUT_RC}" -eq 2 ] && grep -q 'pr-performance-evidence' <<<"${OUT_STDERR}" && grep -q 'Observability Evidence:' <<<"${OUT_STDERR}"; then
	ok "RED: gh pr edit with only performance marker blocks for missing observability marker"
else
	fail "RED: expected observability marker block (rc=${OUT_RC}, stderr=${OUT_STDERR})"
fi

# 3. Works identically under KIT_GLOBAL_HOOK=1 (pure Python, zero repo execution).
run_hook "${R1}" "gh pr create --title 't' --body-file ${WORK}/body_none.md" 1
if [ "${OUT_RC}" -eq 2 ] && grep -q 'pr-performance-evidence' <<<"${OUT_STDERR}"; then
	ok "RED: KIT_GLOBAL_HOOK=1 still enforces pr-performance-evidence"
else
	fail "RED: KIT_GLOBAL_HOOK=1 missed pr-performance-evidence (rc=${OUT_RC}, stderr=${OUT_STDERR})"
fi

# 4. Both markers present -> GREEN.
write_base_pr_body "${WORK}/body_both.md" $'- No-Regression Evidence: unchanged plan (5ms -> 5ms)\n- Observability Evidence: existing metrics unchanged'
run_hook "${R1}" "gh pr create --title 't' --body-file ${WORK}/body_both.md"
if [ "${OUT_RC}" -eq 0 ]; then
	ok "GREEN: hot postgres PR with both markers passes"
else
	fail "GREEN: expected pass with both markers (rc=${OUT_RC}, stderr=${OUT_STDERR})"
fi

# 5. Bold/bracketed marker variant (`**No-Regression Evidence (PR4b):**` + `**No-Observability-Change:**`) -> GREEN.
write_base_pr_body "${WORK}/body_bold.md" $'- **No-Regression Evidence (PR4b):** 5ms -> 5ms\n- **No-Observability-Change:** no new stage'
run_hook "${R1}" "gh pr create --title 't' --body-file ${WORK}/body_bold.md"
if [ "${OUT_RC}" -eq 0 ]; then
	ok "GREEN: bold/parenthesized markers match verify-performance-evidence.sh regex"
else
	fail "GREEN: bold/parenthesized markers failed (rc=${OUT_RC}, stderr=${OUT_STDERR})"
fi

# 6. Per-check waiver via KIT_PROOF_GATE_SKIP=pr-performance-evidence -> GREEN.
run_hook "${R1}" "KIT_PROOF_GATE_SKIP=pr-performance-evidence gh pr create --title 't' --body-file ${WORK}/body_none.md"
if [ "${OUT_RC}" -eq 0 ]; then
	ok "GREEN: KIT_PROOF_GATE_SKIP=pr-performance-evidence waives check"
else
	fail "GREEN: waiver failed (rc=${OUT_RC}, stderr=${OUT_STDERR})"
fi

# 7. Comment-only change in hot file -> GREEN even without markers.
R2="${WORK}/r2"
mk_eshu_repo "${R2}" 1
printf 'package postgres\n\n// comment only\nfunc Foo() int { return 1 }\n' >"${R2}/go/internal/storage/postgres/foo.go"
git -C "${R2}" add -A && git -C "${R2}" commit -q -m "comment only"
run_hook "${R2}" "gh pr create --title 't' --body-file ${WORK}/body_none.md"
if [ "${OUT_RC}" -eq 0 ]; then
	ok "GREEN: comment-only change in hot file does not require markers"
else
	fail "GREEN: comment-only change falsely blocked (rc=${OUT_RC}, stderr=${OUT_STDERR})"
fi

# 8. Content-hot file outside hot prefixes (ON CONFLICT / errgroup) -> RED without markers.
R3="${WORK}/r3"
mk_eshu_repo "${R3}" 1
printf 'package misc\n\nconst q = "INSERT INTO t VALUES (1) ON CONFLICT DO NOTHING"\nfunc Bar() int { return 2 }\n' >"${R3}/go/internal/misc/bar.go"
printf 'package misc\n\nimport "testing"\nfunc TestBar(t *testing.T) { _ = Bar() }\n' >"${R3}/go/internal/misc/bar_test.go"
git -C "${R3}" add -A && git -C "${R3}" commit -q -m "content hot"
run_hook "${R3}" "gh pr create --title 't' --body-file ${WORK}/body_none.md"
if [ "${OUT_RC}" -eq 2 ] && grep -q 'pr-performance-evidence' <<<"${OUT_STDERR}"; then
	ok "RED: content-hot go/internal/misc file with ON CONFLICT requires markers"
else
	fail "RED: content-hot file was not caught (rc=${OUT_RC}, stderr=${OUT_STDERR})"
fi

# 9. Runtime Helm config with ESHU_WORKERS -> RED without markers.
R4="${WORK}/r4"
mk_eshu_repo "${R4}" 1
printf 'env:\n  ESHU_WORKERS: "8"\n' >"${R4}/deploy/helm/eshu/values.yaml"
git -C "${R4}" add -A && git -C "${R4}" commit -q -m "helm workers"
run_hook "${R4}" "gh pr create --title 't' --body-file ${WORK}/body_none.md"
if [ "${OUT_RC}" -eq 2 ] && grep -q 'pr-performance-evidence' <<<"${OUT_STDERR}"; then
	ok "RED: Helm runtime config with ESHU_WORKERS requires markers"
else
	fail "RED: Helm runtime config was not caught (rc=${OUT_RC}, stderr=${OUT_STDERR})"
fi

# 10. Repo without scripts/verify-performance-evidence.sh -> NOT_CHECKED (GREEN).
R5="${WORK}/r5"
mk_eshu_repo "${R5}" 0
printf 'package postgres\n\nfunc Foo() int { return 2 }\n' >"${R5}/go/internal/storage/postgres/foo.go"
printf 'package postgres\n\nimport "testing"\nfunc TestFoo(t *testing.T) { _ = Foo() }\n' >"${R5}/go/internal/storage/postgres/foo_test.go"
git -C "${R5}" add -A && git -C "${R5}" commit -q -m "hot without gate script"
run_hook "${R5}" "gh pr create --title 't' --body-file ${WORK}/body_none.md"
if [ "${OUT_RC}" -eq 0 ]; then
	ok "GREEN: repo without scripts/verify-performance-evidence.sh skips check"
else
	fail "GREEN: repo without gate script falsely blocked (rc=${OUT_RC}, stderr=${OUT_STDERR})"
fi

# 11. Removal of hot token (ON CONFLICT) outside hot prefixes -> RED without markers.
R6="${WORK}/r6"
mk_eshu_repo "${R6}" 1
git -C "${R6}" checkout -q main
printf 'package misc\n\nconst q = "INSERT INTO t VALUES (1) ON CONFLICT DO NOTHING"\nfunc Bar() int { return 1 }\n' >"${R6}/go/internal/misc/bar.go"
git -C "${R6}" add -A && git -C "${R6}" commit -q -m "seed hot token in misc"
git -C "${R6}" update-ref refs/remotes/origin/main HEAD
git -C "${R6}" checkout -q -B feat/test main
printf 'package misc\n\nfunc Bar() int { return 2 }\n' >"${R6}/go/internal/misc/bar.go"
printf 'package misc\n\nimport "testing"\nfunc TestBar(t *testing.T) { _ = Bar() }\n' >"${R6}/go/internal/misc/bar_test.go"
git -C "${R6}" add -A && git -C "${R6}" commit -q -m "remove ON CONFLICT from misc"
run_hook "${R6}" "gh pr create --title 't' --body-file ${WORK}/body_none.md"
if [ "${OUT_RC}" -eq 2 ] && grep -q 'pr-performance-evidence' <<<"${OUT_STDERR}"; then
	ok "RED: removing hot ON CONFLICT token outside hot prefixes still requires markers"
else
	fail "RED: hot token removal was missed (rc=${OUT_RC}, stderr=${OUT_STDERR})"
fi

printf '\nResults: %d passed, %d failed\n' "${PASS}" "${FAIL}"
[ "${FAIL}" -eq 0 ]
