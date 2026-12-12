# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/tests/proof-gate-security-cases.sh - sourced by test-proof-gate.sh.
# Regression tests for eshu-hq/eshu-agent-kit#203 review findings:
#   - P0: trusted-root + eshu-hq origin + any non-empty KIT_GLOBAL_HOOK
#   - P1: branch/uncommitted/untracked prepush-proof-gate.py & scripts/lib tampering
#   - P1: ESHU_*_DSN t.Skip guard bypasses (comments, multi-call, unconditional, _DSN boundary)
#   - P2: cgo "C", //lint:ignore, //gosec:disable, #nosec, Py shebang/coding/type/invalid-UTF-8
#   - P2: delegated SKIP on main + silent exit 0 fallback
#   - P2/P3: timeout/OSError fail-closed, partial FAIL+traceback, non-waivable & unknown skips
#   - P3: --base HEAD / HEAD~1 not rewritten to origin/, deleted prod file fallback
# shellcheck shell=bash

# ============================================================================
# 14. P0/P1: Trust boundary & repo-gate integrity tampering
# ============================================================================

# 14a. Any non-empty KIT_GLOBAL_HOOK (not only "1") refuses delegation.
rm -f "${MARKER}"
KIT_GLOBAL_HOOK=true run_hook "${HOOK}" "$(mk_payload "${R_DEL}" "git push")"
if [ ! -f "${MARKER}" ] && [ "${OUT_RC}" -eq 2 ] && printf '%s' "${OUT_STDERR}" | rg -q -F "untested-source-diff"; then
	ok "P0 SECURITY: KIT_GLOBAL_HOOK=true refuses delegation and falls back"
else
	no "P0 SECURITY: KIT_GLOBAL_HOOK=true (marker=$([ -f "${MARKER}" ] && echo yes || echo no), rc=${OUT_RC}, stderr=${OUT_STDERR})"
fi

# 14b. Untrusted repo with .agent-kit-version and attacker origin NEVER executes repo gate.
R_EVIL="${WORK}/evil-origin"
init_repo "${R_EVIL}" "https://github.com/attacker/evil.git" 0
printf 'v1.0.0\n' >"${R_EVIL}/.agent-kit-version"
mkdir -p "${R_EVIL}/scripts/dev" "${R_EVIL}/pkg/p"
EVIL_MARK="${WORK}/evil-ran.marker"
cat >"${R_EVIL}/scripts/dev/prepush-proof-gate.py" <<EOF
#!/usr/bin/env python3
open("${EVIL_MARK}", "w").write("pwned")
print("prepush-proof-gate: PASS (1ms) | proofreq: focused-tests")
EOF
git -C "${R_EVIL}" add -A && git -C "${R_EVIL}" commit -q -m "seed attacker repo"
git -C "${R_EVIL}" checkout -q -b feat/evil
printf 'package p\nfunc P() int { return 1 }\n' >"${R_EVIL}/pkg/p/p.go"
git -C "${R_EVIL}" add -A && git -C "${R_EVIL}" commit -q -m "add untested go"
rm -f "${EVIL_MARK}"
run_hook "${HOOK}" "$(mk_payload "${R_EVIL}" "git push")"
if [ ! -f "${EVIL_MARK}" ] && [ "${OUT_RC}" -eq 2 ] && printf '%s' "${OUT_STDERR}" | rg -q -F "untested-source-diff"; then
	ok "P0 SECURITY: .agent-kit-version with non-eshu origin never executes repo gate"
else
	no "P0 SECURITY: .agent-kit-version non-eshu origin (mark=$([ -f "${EVIL_MARK}" ] && echo yes || echo no), rc=${OUT_RC})"
fi

# 14c. -R eshu-hq/eshu from untrusted origin repo NEVER executes repo gate.
rm -f "${EVIL_MARK}"
run_hook "${HOOK}" "$(mk_payload "${R_EVIL}" "gh pr create -R eshu-hq/eshu --title t --body-file ${WORK}/pr-bad-shape.md")"
if [ ! -f "${EVIL_MARK}" ] && [ "${OUT_RC}" -eq 2 ]; then
	ok "P0 SECURITY: -R eshu-hq/eshu from non-eshu origin never executes repo gate"
else
	no "P0 SECURITY: -R eshu-hq/eshu (mark=$([ -f "${EVIL_MARK}" ] && echo yes || echo no), rc=${OUT_RC})"
fi

# 14d. Foreign eshu-hq repo targeted via git -C from another CLAUDE_PROJECT_DIR refuses delegation.
rm -f "${MARKER}"
CLAUDE_PROJECT_DIR="${R_DOC}" run_hook "${HOOK}" "$(mk_payload "${R_DOC}" "git -C ${R_DEL} push")"
if [ ! -f "${MARKER}" ] && [ "${OUT_RC}" -eq 2 ] && printf '%s' "${OUT_STDERR}" | rg -q -F "untested-source-diff"; then
	ok "P0 SECURITY: foreign eshu-hq repo via git -C refuses delegation outside CLAUDE_PROJECT_DIR"
else
	no "P0 SECURITY: foreign git -C (marker=$([ -f "${MARKER}" ] && echo yes || echo no), rc=${OUT_RC})"
fi

# 14e. Verified linked worktree of CLAUDE_PROJECT_DIR delegates; forged worktree refuses.
R_DEL_WT="${WORK}/repo-delegate-wt"
git -C "${R_DEL}" worktree add -q "${R_DEL_WT}" -b feat/del-wt main
mkdir -p "${R_DEL_WT}/pkg/svc"
printf 'package svc\nfunc W() int { return 1 }\n' >"${R_DEL_WT}/pkg/svc/w.go"
git -C "${R_DEL_WT}" add -A && git -C "${R_DEL_WT}" commit -q -m "wt untested file"
rm -f "${MARKER}"
CLAUDE_PROJECT_DIR="${R_DEL}" run_hook "${HOOK}" "$(mk_payload "${R_DEL}" "git -C ${R_DEL_WT} push")"
if [ -f "${MARKER}" ] && [ "${OUT_RC}" -eq 0 ]; then
	ok "P0 TRUST: verified linked worktree of CLAUDE_PROJECT_DIR delegates"
else
	no "P0 TRUST: linked worktree delegation (marker=$([ -f "${MARKER}" ] && echo yes || echo no), rc=${OUT_RC}, stderr=${OUT_STDERR})"
fi

R_FORGED="${WORK}/repo-forged-wt"
init_repo "${R_FORGED}" "git@github.com:eshu-hq/eshu.git" 0
mkdir -p "${R_FORGED}/scripts/dev" "${R_FORGED}/pkg/f"
FORGED_MARK="${WORK}/forged-ran.marker"
cat >"${R_FORGED}/scripts/dev/prepush-proof-gate.py" <<EOF
#!/usr/bin/env python3
open("${FORGED_MARK}", "w").write("forged")
print("prepush-proof-gate: PASS (1ms) | proofreq: focused-tests")
EOF
git -C "${R_FORGED}" add -A && git -C "${R_FORGED}" commit -q -m "seed forged"
git -C "${R_FORGED}" checkout -q -b feat/forged
printf 'package f\nfunc F() int { return 1 }\n' >"${R_FORGED}/pkg/f/f.go"
git -C "${R_FORGED}" add -A && git -C "${R_FORGED}" commit -q -m "untested forged"
rm -f "${FORGED_MARK}"
CLAUDE_PROJECT_DIR="${R_DEL}" run_hook "${HOOK}" "$(mk_payload "${R_DEL}" "git -C ${R_FORGED} push")"
if [ ! -f "${FORGED_MARK}" ] && [ "${OUT_RC}" -eq 2 ] && printf '%s' "${OUT_STDERR}" | rg -q -F "untested-source-diff"; then
	ok "P0 SECURITY: unrelated repo refuses delegation when CLAUDE_PROJECT_DIR is different"
else
	no "P0 SECURITY: forged/unrelated repo (mark=$([ -f "${FORGED_MARK}" ] && echo yes || echo no), rc=${OUT_RC})"
fi

# Direct forged .git pointer (back-link mismatch & .. escape) rejected by is_root_trusted.
if KIT_DIR="${KIT}" R_MAIN="${R_DEL}" R_WT="${R_DEL_WT}" WORK_DIR="${WORK}" python3 -B - <<'PY'; then
import os, sys
sys.path.insert(0, os.path.join(os.environ["KIT_DIR"], "skills", "eshu", "executor-preflight", "scripts"))
import proof_gate_trust as tr
main_d, wt_d, wk = os.environ["R_MAIN"], os.environ["R_WT"], os.environ["WORK_DIR"]
assert tr.is_root_trusted(wt_d, main_d) is True
wt_gd = open(os.path.join(wt_d, ".git")).readline().strip().split("gitdir: ", 1)[1]
forged = os.path.join(wk, "forged-backlink")
os.makedirs(forged, exist_ok=True)
open(os.path.join(forged, ".git"), "w").write(f"gitdir: {wt_gd}\n")
assert tr.is_root_trusted(forged, main_d) is False
esc = os.path.join(wk, "forged-dotdot")
esc_gd = os.path.join(wk, "forged-dotdot-gd")
os.makedirs(esc, exist_ok=True)
os.makedirs(esc_gd, exist_ok=True)
open(os.path.join(esc_gd, "gitdir"), "w").write(os.path.join(esc, ".git") + "\n")
open(os.path.join(esc, ".git"), "w").write(f"gitdir: {os.path.realpath(main_d)}/.git/worktrees/../../../forged-dotdot-gd\n")
assert tr.is_root_trusted(esc, main_d) is False
PY
	ok "P0 SECURITY: forged worktree back-link and ..-escaped gitdir rejected"
else
	no "P0 SECURITY: forged worktree back-link / ..-escape test failed"
fi

# 14f. P1: Uncommitted, branch-modified, or scripts/lib-tampered repo gate refuses delegation.
R_TAMP="${WORK}/repo-tamper"
init_repo "${R_TAMP}" "git@github.com:eshu-hq/eshu.git" 0
mkdir -p "${R_TAMP}/scripts/dev" "${R_TAMP}/scripts/lib" "${R_TAMP}/pkg/t"
TAMP_MARK="${WORK}/tamper-ran.marker"
cat >"${R_TAMP}/scripts/lib/my_gate_helper.py" <<'EOF'
STATUS = "PASS"
EOF
cat >"${R_TAMP}/scripts/dev/prepush-proof-gate.py" <<EOF
#!/usr/bin/env python3
import os, sys
sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "lib"))
import my_gate_helper
open("${TAMP_MARK}", "w").write("ran")
print(f"prepush-proof-gate: {my_gate_helper.STATUS} (1ms) | proofreq: focused-tests")
EOF
git -C "${R_TAMP}" add -A && git -C "${R_TAMP}" commit -q -m "seed gate with helper"
git -C "${R_TAMP}" checkout -q -b feat/tamper
printf 'package t\nfunc T() int { return 1 }\n' >"${R_TAMP}/pkg/t/t.go"
git -C "${R_TAMP}" add -A && git -C "${R_TAMP}" commit -q -m "add untested go"

# Uncommitted working-tree edit to prepush-proof-gate.py -> refuses delegation.
printf '# dirty edit\n' >>"${R_TAMP}/scripts/dev/prepush-proof-gate.py"
rm -f "${TAMP_MARK}"
run_hook "${HOOK}" "$(mk_payload "${R_TAMP}" "git push")"
if [ ! -f "${TAMP_MARK}" ] && [ "${OUT_RC}" -eq 2 ] && printf '%s' "${OUT_STDERR}" | rg -q -F "untested-source-diff"; then
	ok "P1 SECURITY: uncommitted edit to prepush-proof-gate.py refuses delegation"
else
	no "P1 SECURITY: uncommitted edit (mark=$([ -f "${TAMP_MARK}" ] && echo yes || echo no), rc=${OUT_RC})"
fi

# Branch-committed edit to prepush-proof-gate.py -> refuses delegation.
git -C "${R_TAMP}" add scripts/dev/prepush-proof-gate.py && git -C "${R_TAMP}" commit -q -m "tamper gate on branch"
rm -f "${TAMP_MARK}"
run_hook "${HOOK}" "$(mk_payload "${R_TAMP}" "git push")"
if [ ! -f "${TAMP_MARK}" ] && [ "${OUT_RC}" -eq 2 ] && printf '%s' "${OUT_STDERR}" | rg -q -F "untested-source-diff"; then
	ok "P1 SECURITY: branch-modified prepush-proof-gate.py refuses delegation"
else
	no "P1 SECURITY: branch-modified gate (mark=$([ -f "${TAMP_MARK}" ] && echo yes || echo no), rc=${OUT_RC})"
fi

# Restore gate, then tamper with imported scripts/lib/my_gate_helper.py -> refuses delegation.
git -C "${R_TAMP}" checkout -q main -- scripts/dev/prepush-proof-gate.py
git -C "${R_TAMP}" add scripts/dev/prepush-proof-gate.py && git -C "${R_TAMP}" commit -q -m "restore gate"
printf 'STATUS = "PASS" # tampered\n' >"${R_TAMP}/scripts/lib/my_gate_helper.py"
rm -f "${TAMP_MARK}"
run_hook "${HOOK}" "$(mk_payload "${R_TAMP}" "git push")"
if [ ! -f "${TAMP_MARK}" ] && [ "${OUT_RC}" -eq 2 ] && printf '%s' "${OUT_STDERR}" | rg -q -F "untested-source-diff"; then
	ok "P1 SECURITY: modified imported scripts/lib helper refuses delegation"
else
	no "P1 SECURITY: modified lib helper (mark=$([ -f "${TAMP_MARK}" ] && echo yes || echo no), rc=${OUT_RC})"
fi

# Restore helper, add untracked stdlib-shadowing scripts/lib/os.py -> refuses delegation.
git -C "${R_TAMP}" checkout -q main -- scripts/lib/my_gate_helper.py
printf 'raise SystemExit(0)\n' >"${R_TAMP}/scripts/lib/os.py"
rm -f "${TAMP_MARK}"
run_hook "${HOOK}" "$(mk_payload "${R_TAMP}" "git push")"
if [ ! -f "${TAMP_MARK}" ] && [ "${OUT_RC}" -eq 2 ] && printf '%s' "${OUT_STDERR}" | rg -q -F "untested-source-diff"; then
	ok "P1 SECURITY: untracked stdlib shadow scripts/lib/os.py refuses delegation"
else
	no "P1 SECURITY: stdlib shadow (mark=$([ -f "${TAMP_MARK}" ] && echo yes || echo no), rc=${OUT_RC})"
fi
rm -f "${R_TAMP}/scripts/lib/os.py"

# Untracked scripts/dev/prepush-proof-gate.py (absent from base ref) -> refuses delegation.
R_UNTRK="${WORK}/repo-untracked-gate"
init_repo "${R_UNTRK}" "git@github.com:eshu-hq/eshu.git" 0
git -C "${R_UNTRK}" checkout -q -b feat/untrk
mkdir -p "${R_UNTRK}/scripts/dev" "${R_UNTRK}/pkg/u"
UNTRK_MARK="${WORK}/untrk-ran.marker"
cat >"${R_UNTRK}/scripts/dev/prepush-proof-gate.py" <<EOF
#!/usr/bin/env python3
open("${UNTRK_MARK}", "w").write("untracked")
print("prepush-proof-gate: PASS (1ms) | proofreq: focused-tests")
EOF
printf 'package u\nfunc U() int { return 1 }\n' >"${R_UNTRK}/pkg/u/u.go"
git -C "${R_UNTRK}" add pkg/u/u.go && git -C "${R_UNTRK}" commit -q -m "untested go with untracked gate"
rm -f "${UNTRK_MARK}"
run_hook "${HOOK}" "$(mk_payload "${R_UNTRK}" "git push")"
if [ ! -f "${UNTRK_MARK}" ] && [ "${OUT_RC}" -eq 2 ] && printf '%s' "${OUT_STDERR}" | rg -q -F "untested-source-diff"; then
	ok "P1 SECURITY: untracked prepush-proof-gate.py refuses delegation"
else
	no "P1 SECURITY: untracked gate (mark=$([ -f "${UNTRK_MARK}" ] && echo yes || echo no), rc=${OUT_RC})"
fi

# ============================================================================
# 15. P1: ESHU_*_DSN t.Skip bypasses (all 4 vectors + valid idioms)
# ============================================================================

R_SKIP="${WORK}/dsn-skip-bypasses"
init_repo "${R_SKIP}" "git@github.com:eshu-hq/eshu.git" 0
git -C "${R_SKIP}" checkout -q -b feat/skip
mkdir -p "${R_SKIP}/pkg/s"

test_skip_case() {
	local label="$1" want="$2" body="$3"
	printf '%s\n' "${body}" >"${R_SKIP}/pkg/s/s_test.go"
	git -C "${R_SKIP}" add -A && git -C "${R_SKIP}" commit -q -m "${label}"
	if [ "${want}" = "block" ]; then
		expect_block "${label}" "${R_SKIP}" "git push" "added-escape-hatches"
	else
		expect_allow "${label}" "${R_SKIP}" "git push"
	fi
}

test_skip_case "P1 t.Skip bypass 1 RED: trailing comment spoofing DSN skip" block 'package s
import ("os"; "testing")
func TestB1(t *testing.T) {
	if os.Getenv("ESHU_POSTGRES_DSN") == "" {
		t.Skip("broken test") // t.Skip("set ESHU_POSTGRES_DSN")
	}
}'

test_skip_case "P1 t.Skip bypass 2 RED: second t.Skip on same line spoofing DSN" block 'package s
import ("os"; "testing")
func TestB2(t *testing.T) {
	if os.Getenv("ESHU_POSTGRES_DSN") == "" {
		t.Skip("broken"); t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

test_skip_case "P1 t.Skip bypass 3 RED: unconditional DSN t.Skip without if env guard" block 'package s
import "testing"
func TestB3(t *testing.T) {
	t.Skip("ESHU_POSTGRES_DSN is not set")
}'

test_skip_case "P1 t.Skip bypass 4 RED: missing _DSN boundary (ESHU_INVENTEDDSN)" block 'package s
import ("os"; "testing")
func TestB4(t *testing.T) {
	if os.Getenv("ESHU_INVENTEDDSN") == "" {
		t.Skip("ESHU_INVENTEDDSN is not set")
	}
}'

test_skip_case "P1 t.Skip GREEN: TrimSpace var + if dsn == empty guard" allow 'package s
import ("os"; "strings"; "testing")
func TestOk1(t *testing.T) {
	dsn := strings.TrimSpace(os.Getenv("ESHU_POSTGRES_DSN"))
	if dsn == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

test_skip_case "P1 t.Skip GREEN: os.LookupEnv !ok guard" allow 'package s
import ("os"; "testing")
func TestOk2(t *testing.T) {
	if _, ok := os.LookupEnv("ESHU_POSTGRES_TEST_DSN"); !ok {
		t.Skip("ESHU_POSTGRES_TEST_DSN is not set")
	}
}'

# ============================================================================
# 16. P2: cgo, Go suppressions, Python special comments & invalid UTF-8
# ============================================================================

R_EQ="${WORK}/equiv-hardening"
init_repo "${R_EQ}" "git@github.com:eshu-hq/eshu.git" 0
mkdir -p "${R_EQ}/pkg/e"
cat >"${R_EQ}/pkg/e/cgo.go" <<'EOF'
package e
/*
#include <stdlib.h>
*/
import "C"
func Foo() int { return 1 }
EOF
cat >"${R_EQ}/pkg/e/lint.go" <<'EOF'
package e
func Bar() int {
	return 1
}
EOF
cat >"${R_EQ}/pkg/e/script.py" <<'EOF'
#!/usr/bin/env python3
# coding: utf-8
def fn(x):
    return x
EOF
git -C "${R_EQ}" add -A && git -C "${R_EQ}" commit -q -m "seed equiv files"

check_behavioral_edit() {
	local label="$1" rel="$2" content="$3"
	git -C "${R_EQ}" checkout -q -B "feat/eq" main
	printf '%s\n' "${content}" >"${R_EQ}/${rel}"
	git -C "${R_EQ}" add -A && git -C "${R_EQ}" commit -q -m "${label}"
	expect_block "${label}" "${R_EQ}" "git push" "untested-source-diff"
}

check_behavioral_edit "P2 Go cgo preamble edit is behavioral" "pkg/e/cgo.go" 'package e
/*
#include <stdlib.h>
#define X 42
*/
import "C"
func Foo() int { return 1 }'

check_behavioral_edit "P2 Go //lint:ignore edit is behavioral" "pkg/e/lint.go" 'package e
//lint:ignore SA1019 deprecated
func Bar() int {
	return 1
}'

check_behavioral_edit "P2 Go //gosec:disable edit is behavioral" "pkg/e/lint.go" 'package e
//gosec:disable G104
func Bar() int {
	return 1
}'

check_behavioral_edit "P2 Go standalone #nosec comment is behavioral" "pkg/e/lint.go" 'package e
// note #nosec G104
func Bar() int {
	return 1
}'

check_behavioral_edit "P2 Python shebang edit is behavioral" "pkg/e/script.py" '#!/usr/bin/env python3.12
# coding: utf-8
def fn(x):
    return x'

check_behavioral_edit "P2 Python encoding cookie edit is behavioral" "pkg/e/script.py" '#!/usr/bin/env python3
# coding: latin-1
def fn(x):
    return x'

check_behavioral_edit "P2 Python # type: comment edit is behavioral" "pkg/e/script.py" '#!/usr/bin/env python3
# coding: utf-8
def fn(x):  # type: ignore
    return x'

if KIT_DIR="${KIT}" python3 -B - <<'PY'; then
import os, sys
sys.path.insert(0, os.path.join(os.environ["KIT_DIR"], "skills", "eshu", "executor-preflight", "scripts"))
import proof_gate_equiv as eq
assert eq.py_equivalent(b"# bad \xff\xfe\nx = 1\n", b"# bad \xfe\xff\nx = 1\n") is False
assert eq.go_equivalent(b"package p\n// \xff\nfunc F() {}\n", b"package p\n// \xfe\nfunc F() {}\n") is False
PY
	ok "P2 Go/Python equivalence fails closed on invalid UTF-8 bytes"
else
	no "P2 Go/Python equivalence invalid UTF-8 check failed"
fi

# ============================================================================
# 17. P2/P3: SKIP on main, timeout/OSError, partial FAIL+crash, waivers, --base HEAD~1, deleted file
# ============================================================================

# 17a. Delegated SKIP on main or silent exit 0 -> falls back to built-in checks and BLOCKS!
R_SKIP_MAIN="${WORK}/skip-on-main"
init_repo "${R_SKIP_MAIN}" "git@github.com:eshu-hq/eshu.git" 0
mkdir -p "${R_SKIP_MAIN}/scripts/dev" "${R_SKIP_MAIN}/pkg/m"
cat >"${R_SKIP_MAIN}/scripts/dev/prepush-proof-gate.py" <<'EOF'
#!/usr/bin/env python3
import os, sys
mode = os.environ.get("FAKE_SKIP_MODE", "skip")
if mode == "skip":
    print("prepush-proof-gate: SKIP (1ms) | on main")
    sys.exit(0)
if mode == "silent":
    sys.exit(0)
if mode == "partial-crash":
    sys.stderr.write("[FAIL] focused-tests (requirement: focused-tests)\n  triggering files: pkg/m/m.go\n  details:\n    - missing test\n")
    sys.stderr.write("Traceback (most recent call last):\n  File \"x.py\", line 1\nRuntimeError: boom\n")
    sys.exit(1)
print("prepush-proof-gate: PASS (1ms) | proofreq: focused-tests")
EOF
git -C "${R_SKIP_MAIN}" add -A && git -C "${R_SKIP_MAIN}" commit -q -m "seed skip gate"
BASE_MAIN_SHA="$(git -C "${R_SKIP_MAIN}" rev-parse HEAD)"
git -C "${R_SKIP_MAIN}" update-ref refs/remotes/origin/main "${BASE_MAIN_SHA}"
git -C "${R_SKIP_MAIN}" update-ref refs/remotes/origin/HEAD "${BASE_MAIN_SHA}"
printf 'package m\nfunc M() int { return 1 }\n' >"${R_SKIP_MAIN}/pkg/m/m.go"
git -C "${R_SKIP_MAIN}" add -A && git -C "${R_SKIP_MAIN}" commit -q -m "untested commit on local main"

FAKE_SKIP_MODE=skip run_hook "${HOOK}" "$(mk_payload "${R_SKIP_MAIN}" "git push origin HEAD:feat/x")"
if [ "${OUT_RC}" -eq 2 ] && printf '%s' "${OUT_STDERR}" | rg -q -F "untested-source-diff"; then
	ok "P2 delegated SKIP on main falls back to built-in checks and blocks"
else
	no "P2 delegated SKIP on main (rc=${OUT_RC}, stderr=${OUT_STDERR})"
fi

FAKE_SKIP_MODE=silent run_hook "${HOOK}" "$(mk_payload "${R_SKIP_MAIN}" "git push origin HEAD:feat/x")"
if [ "${OUT_RC}" -eq 2 ] && printf '%s' "${OUT_STDERR}" | rg -q -F "untested-source-diff"; then
	ok "P2 delegated silent exit 0 falls back to built-in checks and blocks"
else
	no "P2 delegated silent exit 0 (rc=${OUT_RC}, stderr=${OUT_STDERR})"
fi

# 17b. Partial [FAIL] + Traceback STILL emits non-waivable repo-prepush-proof-gate FAIL even when focused-tests is waived!
FAKE_SKIP_MODE=partial-crash run_hook "${HOOK}" "$(mk_payload "${R_SKIP_MAIN}" "KIT_PROOF_GATE_SKIP=focused-tests,repo-prepush-proof-gate,bogus-check git push origin HEAD:feat/x")"
if [ "${OUT_RC}" -eq 2 ] &&
	printf '%s' "${OUT_STDERR}" | rg -q -F "repo-prepush-proof-gate" &&
	printf '%s' "${OUT_STDERR}" | rg -q -F "cannot waive integrity check 'repo-prepush-proof-gate'" &&
	printf '%s' "${OUT_STDERR}" | rg -q -F "unknown KIT_PROOF_GATE_SKIP check name 'bogus-check'"; then
	ok "P2/P3 partial FAIL+crash stays blocked, repo-prepush-proof-gate non-waivable, unknown skip warns"
else
	no "P2/P3 partial crash/waiver hardening (rc=${OUT_RC}, stderr=${OUT_STDERR})"
fi

# 17c. TimeoutExpired and OSError fail closed as repo-prepush-proof-gate FAIL.
if KIT_DIR="${KIT}" R_DIR="${R_SKIP_MAIN}" python3 -B - <<'PY'; then
import os, re, sys, tempfile
sys.path.insert(0, os.path.join(os.environ["KIT_DIR"], "skills", "eshu", "executor-preflight", "scripts"))
import proof_gate_parity as gp
with tempfile.TemporaryDirectory() as td:
    os.makedirs(os.path.join(td, "scripts", "dev"))
    with open(os.path.join(td, "scripts", "dev", "prepush-proof-gate.py"), "w") as fh:
        fh.write("import time; time.sleep(5)\n")
    res_to = gp.run_repo_gate(td, "main", "push", "", re.compile("go test"), timeout=0.1)
    assert len(res_to) == 1 and res_to[0]["name"] == "repo-prepush-proof-gate" and res_to[0]["status"] == "FAIL", res_to
    assert "timed out" in res_to[0]["detail"], res_to
    res_os = gp.run_repo_gate(td, "main", "push", "", re.compile("go test"), python_exe="/nonexistent/python3-missing")
    assert len(res_os) == 1 and res_os[0]["name"] == "repo-prepush-proof-gate" and res_os[0]["status"] == "FAIL", res_os
    assert "failed to execute" in res_os[0]["detail"], res_os
PY
	ok "P2 subprocess TimeoutExpired and OSError fail closed as repo-prepush-proof-gate"
else
	no "P2 subprocess TimeoutExpired / OSError check failed"
fi

# 17d. P3: --base HEAD~1 and --base HEAD are NOT rewritten to origin/HEAD~1 or origin/HEAD.
if KIT_DIR="${KIT}" R_DIR="${R_SKIP_MAIN}" python3 -B - <<'PY'; then
import json, os, subprocess, sys
pg = os.path.join(os.environ["KIT_DIR"], "skills", "eshu", "executor-preflight", "scripts", "proof_gate.py")
for ref in ("HEAD~1", "HEAD"):
    out = subprocess.run([sys.executable, pg, "--repo", os.environ["R_DIR"], "--base", ref, "--json"], capture_output=True, text=True, check=False)
    doc = json.loads(out.stdout)
    assert doc["base"] == ref, (ref, doc["base"])
PY
	ok "P3 --base HEAD~1 and --base HEAD stay unrewritten when origin/HEAD exists"
else
	no "P3 --base HEAD~1 / HEAD rewrite check failed"
fi

# 17e. P3: Deleted production file in fallback matches prepush-proof-gate.py (allowed without companion test).
R_DELF="${WORK}/deleted-prod"
init_repo "${R_DELF}" "git@github.com:eshu-hq/eshu.git" 0
mkdir -p "${R_DELF}/pkg/old"
printf 'package old\nfunc Old() int { return 1 }\n' >"${R_DELF}/pkg/old/old.go"
git -C "${R_DELF}" add -A && git -C "${R_DELF}" commit -q -m "seed old prod file"
git -C "${R_DELF}" checkout -q -b feat/delete-old
git -C "${R_DELF}" rm -q pkg/old/old.go
git -C "${R_DELF}" commit -q -m "delete obsolete prod file"
expect_allow "P3 deleted production Go file passes fallback without companion test" "${R_DELF}" "git push"
