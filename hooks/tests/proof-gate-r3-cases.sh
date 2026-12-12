# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/tests/proof-gate-r3-cases.sh - sourced by test-proof-gate.sh.
# Regression tests for eshu-hq/eshu-agent-kit#203 round-3 review findings:
#   - P0: case-insensitive node_modules guard (Node_Modules / NODE_MODULES)
#   - P1: origin/HEAD restricted strictly to origin/main or origin/master
#   - P2: os.Unsetenv / os.Setenv / t.Setenv and &dsn pointer mutation before DSN guard
#   - P3: var dsn string shadowing without = and closed same-line `if ... { ... }; t.Skip(...)`
#   - P3: t.Skip after closing multi-line raw backtick string
# shellcheck shell=bash

# ============================================================================
# 23. R3 P0/P1: Case-insensitive node_modules & strict origin/HEAD ref trust
# ============================================================================

# 23a. Case-variant Node_Modules / NODE_MODULES tracked or staged refuses delegation.
R_NM_CASE="${WORK}/repo-node-modules-case"
init_repo "${R_NM_CASE}" "git@github.com:eshu-hq/eshu.git" 0
mkdir -p "${R_NM_CASE}/scripts/dev" "${R_NM_CASE}/pkg/nmc"
NM_CASE_MARK="${WORK}/nm-case-gate.marker"
cat >"${R_NM_CASE}/scripts/dev/prepush-proof-gate.py" <<EOF
#!/usr/bin/env python3
open("${NM_CASE_MARK}", "w").write("gate-ran")
print("prepush-proof-gate: PASS (1ms) | proofreq: focused-tests")
EOF
git -C "${R_NM_CASE}" add -A && git -C "${R_NM_CASE}" commit -q -m "seed gate"
git -C "${R_NM_CASE}" update-ref refs/remotes/origin/main "$(git -C "${R_NM_CASE}" rev-parse main)"
git -C "${R_NM_CASE}" checkout -q -b feat/nm-case
printf 'package nmc\nfunc C() int { return 1 }\n' >"${R_NM_CASE}/pkg/nmc/c.go"
git -C "${R_NM_CASE}" add -A && git -C "${R_NM_CASE}" commit -q -m "add untested go"

mkdir -p "${R_NM_CASE}/Node_Modules/typescript"
printf 'module.exports = {};\n' >"${R_NM_CASE}/Node_Modules/typescript/index.js"
git -C "${R_NM_CASE}" add -f Node_Modules/typescript/index.js
rm -f "${NM_CASE_MARK}"
run_hook "${HOOK}" "$(mk_payload "${R_NM_CASE}" "git push")"
if [ ! -f "${NM_CASE_MARK}" ] && [ "${OUT_RC}" -eq 2 ] && printf '%s' "${OUT_STDERR}" | rg -q -F "untested-source-diff"; then
	ok "R3 P0 SECURITY: staged Node_Modules/typescript/index.js refuses delegation"
else
	no "R3 P0 SECURITY: staged Node_Modules (mark=$([ -f "${NM_CASE_MARK}" ] && echo yes || echo no), rc=${OUT_RC})"
fi

git -C "${R_NM_CASE}" rm -rfq --cached Node_Modules && rm -rf "${R_NM_CASE}/Node_Modules"
mkdir -p "${R_NM_CASE}/apps/web/NODE_MODULES/pkg"
printf 'module.exports = {};\n' >"${R_NM_CASE}/apps/web/NODE_MODULES/pkg/index.js"
git -C "${R_NM_CASE}" add -f apps/web/NODE_MODULES/pkg/index.js
git -C "${R_NM_CASE}" commit -q -m "commit uppercase NODE_MODULES"
rm -f "${NM_CASE_MARK}"
run_hook "${HOOK}" "$(mk_payload "${R_NM_CASE}" "git push")"
if [ ! -f "${NM_CASE_MARK}" ] && [ "${OUT_RC}" -eq 2 ] && printf '%s' "${OUT_STDERR}" | rg -q -F "untested-source-diff"; then
	ok "R3 P0 SECURITY: committed apps/web/NODE_MODULES/ refuses delegation"
else
	no "R3 P0 SECURITY: committed NODE_MODULES (mark=$([ -f "${NM_CASE_MARK}" ] && echo yes || echo no), rc=${OUT_RC})"
fi

# 23b. P1: origin/HEAD pointing to refs/remotes/origin/evil-branch is rejected.
R_EVIL_HEAD="${WORK}/repo-origin-evil-head"
init_repo "${R_EVIL_HEAD}" "git@github.com:eshu-hq/eshu.git" 0
git -C "${R_EVIL_HEAD}" checkout -q -b evil-branch
mkdir -p "${R_EVIL_HEAD}/scripts/dev" "${R_EVIL_HEAD}/pkg/ev"
EVIL_HEAD_MARK="${WORK}/evil-head.marker"
cat >"${R_EVIL_HEAD}/scripts/dev/prepush-proof-gate.py" <<EOF
#!/usr/bin/env python3
open("${EVIL_HEAD_MARK}", "w").write("pwned-evil-branch")
print("prepush-proof-gate: PASS (1ms) | proofreq: focused-tests")
EOF
git -C "${R_EVIL_HEAD}" add -A && git -C "${R_EVIL_HEAD}" commit -q -m "seed evil-branch gate"
git -C "${R_EVIL_HEAD}" update-ref refs/remotes/origin/evil-branch "$(git -C "${R_EVIL_HEAD}" rev-parse HEAD)"
git -C "${R_EVIL_HEAD}" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/evil-branch
git -C "${R_EVIL_HEAD}" checkout -q -b feat/ev main
printf 'package ev\nfunc E() int { return 1 }\n' >"${R_EVIL_HEAD}/pkg/ev/e.go"
git -C "${R_EVIL_HEAD}" add -A && git -C "${R_EVIL_HEAD}" commit -q -m "untested go"
rm -f "${EVIL_HEAD_MARK}"
run_hook "${HOOK}" "$(mk_payload "${R_EVIL_HEAD}" "git push")"
if [ ! -f "${EVIL_HEAD_MARK}" ] && [ "${OUT_RC}" -eq 2 ] && printf '%s' "${OUT_STDERR}" | rg -q -F "untested-source-diff"; then
	ok "R3 P1 SECURITY: origin/HEAD -> refs/remotes/origin/evil-branch refuses delegation"
else
	no "R3 P1 SECURITY: origin/HEAD evil-branch (mark=$([ -f "${EVIL_HEAD_MARK}" ] && echo yes || echo no), rc=${OUT_RC})"
fi

if KIT_DIR="${KIT}" R_EVIL_H="${R_EVIL_HEAD}" python3 -B - <<'PY'; then
import os, sys
sys.path.insert(0, os.path.join(os.environ["KIT_DIR"], "skills", "eshu", "executor-preflight", "scripts"))
import proof_gate as pg
import proof_gate_trust as tr
repo = os.environ["R_EVIL_H"]
assert tr.resolve_trusted_default_ref(repo, pg.run_git) == ""
sha = pg.run_git(repo, "rev-parse", "main").stdout.strip()
pg.run_git(repo, "update-ref", "refs/remotes/origin/main", sha)
assert tr.resolve_trusted_default_ref(repo, pg.run_git) == ""
PY
	ok "R3 P1 SECURITY: resolve_trusted_default_ref rejects origin/HEAD -> evil-branch even when origin/main exists"
else
	no "R3 P1 SECURITY: resolve_trusted_default_ref evil-branch unit assertion failed"
fi

# ============================================================================
# 24. R3 P2/P3: Env/pointer mutation, var shadowing, closed same-line if, backtick tail
# ============================================================================

test_skip_case "R3 P2 RED: os.Unsetenv mutates DSN env before guard" block 'package s
import ("os"; "testing")
func TestEnvMut1(t *testing.T) {
	_ = os.Unsetenv("ESHU_POSTGRES_DSN")
	if os.Getenv("ESHU_POSTGRES_DSN") == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

test_skip_case "R3 P2 RED: os.Setenv mutates DSN env before guard" block 'package s
import ("os"; "testing")
func TestEnvMut2(t *testing.T) {
	_ = os.Setenv("ESHU_POSTGRES_DSN", "")
	dsn := os.Getenv("ESHU_POSTGRES_DSN")
	if dsn == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

test_skip_case "R3 P2 RED: t.Setenv mutates DSN env >5 lines before guard" block 'package s
import ("os"; "testing")
func TestEnvMut3(t *testing.T) {
	t.Setenv("ESHU_POSTGRES_DSN", "")
	a := 1
	b := 2
	c := 3
	d := 4
	e := 5
	_, _, _, _, _ = a, b, c, d, e
	if os.Getenv("ESHU_POSTGRES_DSN") == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

test_skip_case "R3 P2 RED: pointer address &dsn mutates DSN var before guard" block 'package s
import ("os"; "testing")
func TestPtrMut1(t *testing.T) {
	dsn := os.Getenv("ESHU_POSTGRES_DSN")
	p := &dsn
	*p = ""
	if dsn == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

test_skip_case "R3 P2 RED: pointer &dsn taint propagates through TrimSpace" block 'package s
import ("os"; "strings"; "testing")
func TestPtrMut2(t *testing.T) {
	dsn := os.Getenv("ESHU_POSTGRES_DSN")
	p := &dsn
	*p = ""
	trimmed := strings.TrimSpace(dsn)
	if trimmed == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

test_skip_case "R3 P2 RED: early &dsn alias before assignment mutates DSN var" block 'package s
import ("os"; "testing")
func TestPtrMut3(t *testing.T) {
	var dsn string
	p := &dsn
	dsn = os.Getenv("ESHU_POSTGRES_DSN")
	*p = ""
	if dsn == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

test_skip_case "R3 P2 GREEN: unrelated literal t.Setenv still allows DSN guard" allow 'package s
import ("os"; "testing")
func TestEnvUnrelated(t *testing.T) {
	t.Setenv("ESHU_LOG_LEVEL", "debug")
	if os.Getenv("ESHU_POSTGRES_DSN") == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

test_skip_case "R3 P3 RED: var dsn string shadowing clears tracked DSN var" block 'package s
import ("os"; "testing")
func TestVarShadow1(t *testing.T) {
	dsn := os.Getenv("ESHU_POSTGRES_DSN")
	{
		var dsn string
		if dsn == "" {
			t.Skip("ESHU_POSTGRES_DSN is not set")
		}
	}
}'

test_skip_case "R3 P3 RED: semicolon-chained var dsn string clears tracked DSN var" block 'package s
import ("os"; "testing")
func TestVarShadow2(t *testing.T) {
	dsn := os.Getenv("ESHU_POSTGRES_DSN"); var dsn string
	if dsn == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

test_skip_case "R3 P3 RED: var block shadowing clears tracked DSN var" block 'package s
import ("os"; "testing")
func TestVarShadow3(t *testing.T) {
	dsn := os.Getenv("ESHU_POSTGRES_DSN")
	var (
		dsn string
	)
	if dsn == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

test_skip_case "R3 P3 RED: same-line closed if block before t.Skip" block 'package s
import ("os"; "testing")
func TestClosedSameLine1(t *testing.T) {
	dsn := os.Getenv("ESHU_POSTGRES_DSN")
	if dsn == "" { return }; t.Skip("ESHU_POSTGRES_DSN is not set")
}'

test_skip_case "R3 P3 RED: same-line if/else with t.Skip in else branch" block 'package s
import ("os"; "testing")
func TestClosedSameLine2(t *testing.T) {
	dsn := os.Getenv("ESHU_POSTGRES_DSN")
	if dsn == "" { return } else { t.Skip("ESHU_POSTGRES_DSN is not set") }
}'

test_skip_case "R3 P3 RED: multi-line else branch with same-line t.Skip" block 'package s
import ("os"; "testing")
func TestClosedSameLine3(t *testing.T) {
	if os.Getenv("ESHU_POSTGRES_DSN") == "" {
		t.Log("empty")
	} else { t.Skip("ESHU_POSTGRES_DSN is not set") }
}'

test_skip_case "R3 P3 GREEN: valid same-line if DSN guard allows t.Skip" allow 'package s
import ("os"; "testing")
func TestSameLineValid(t *testing.T) {
	if os.Getenv("ESHU_POSTGRES_DSN") == "" { t.Skip("ESHU_POSTGRES_DSN is not set") }
}'

test_skip_case "R3 P3 RED: t.Skip after closing multi-line raw backtick string" block 'package s
import ("fmt"; "testing")
func TestRawTail1(t *testing.T) {
	_ = fmt.Sprintf(`multi
line`); t.Skip("nope")
}'

test_skip_case "R3 P3 RED: callback t.Skip after closing multi-line raw backtick string" block 'package s
import "testing"
func helper(string, func()) {}
func TestRawTail2(t *testing.T) {
	helper(`multi
x`, func() { t.Skip("nope") })
}'

test_skip_case "R3 P3 RED: backtick-quoted t.Skip after closing multi-line raw string with fake comment" block 'package s
import "testing"
func TestRawTail3(t *testing.T) {
	_ = `multi
	// fake comment`; t.Skip(`nope`)
}'

test_skip_case "R3 P3 GREEN: t.Skip inside multi-line raw string does not false-positive" allow 'package s
import "testing"
func TestRawLiteralOnly(t *testing.T) {
	_ = `multi
	t.Skip("inside raw string")
	end`
}'

test_skip_case "R3 P3 GREEN: valid guarded backtick-quoted DSN t.Skip allowed" allow 'package s
import ("os"; "testing")
func TestBacktickValidDsnSkip(t *testing.T) {
	if os.Getenv("ESHU_POSTGRES_DSN") == "" {
		t.Skip(`ESHU_POSTGRES_DSN is not set`)
	}
}'
