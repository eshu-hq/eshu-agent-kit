# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/tests/proof-gate-isolation-cases.sh - sourced by test-proof-gate.sh.
# Regression tests for eshu-hq/eshu-agent-kit#203 round-2 review findings:
#   - P0-1/P1/P2-2: isolated default-branch extraction (never working tree, never --base <parent>,
#     never local-only main, never symlinks, immune to selectors.py/.pyc/__pycache__/.so/__init__.py)
#   - P0-2: tracked/staged node_modules/ supply-chain vector refuses delegation
#   - P2-1: Go ESHU_*_DSN t.Skip guard comment/raw-string stripping & positive condition checks
#   - P3-1: non-waivable crash detection for sys.exit("boom"), ExceptionGroup, stray stdout
#   - P3-2: zero .pyc / __pycache__ pollution under kit worktree
# shellcheck shell=bash

# ============================================================================
# 18. P0-1 + P1 + P2-2: Isolated default-branch extraction & poisoning immunity
# ============================================================================

# 18a. Repo with ONLY local main (no refs/remotes/origin/main|master|HEAD) refuses delegation.
R_LOCAL_ONLY="${WORK}/repo-local-only-main"
init_repo "${R_LOCAL_ONLY}" "git@github.com:eshu-hq/eshu.git" 0
mkdir -p "${R_LOCAL_ONLY}/scripts/dev" "${R_LOCAL_ONLY}/pkg/loc"
LOCAL_MARK="${WORK}/local-only.marker"
cat >"${R_LOCAL_ONLY}/scripts/dev/prepush-proof-gate.py" <<EOF
#!/usr/bin/env python3
open("${LOCAL_MARK}", "w").write("ran-local-main")
print("prepush-proof-gate: PASS (1ms) | proofreq: focused-tests")
EOF
git -C "${R_LOCAL_ONLY}" add -A && git -C "${R_LOCAL_ONLY}" commit -q -m "seed local-only gate"
git -C "${R_LOCAL_ONLY}" checkout -q -b feat/local
printf 'package loc\nfunc L() int { return 1 }\n' >"${R_LOCAL_ONLY}/pkg/loc/l.go"
git -C "${R_LOCAL_ONLY}" add -A && git -C "${R_LOCAL_ONLY}" commit -q -m "untested go"
rm -f "${LOCAL_MARK}"
run_hook "${HOOK}" "$(mk_payload "${R_LOCAL_ONLY}" "git push")"
if [ ! -f "${LOCAL_MARK}" ] && [ "${OUT_RC}" -eq 2 ] && printf '%s' "${OUT_STDERR}" | rg -q -F "untested-source-diff"; then
	ok "P0-1 SECURITY: local-only main without origin default ref refuses delegation"
else
	no "P0-1 SECURITY: local-only main (mark=$([ -f "${LOCAL_MARK}" ] && echo yes || echo no), rc=${OUT_RC})"
fi

# 18b. --base feat/parent NEVER runs feat/parent's tampered prepush-proof-gate.py (extracts origin/main only).
R_STACK="${WORK}/repo-stacked-base"
init_repo "${R_STACK}" "git@github.com:eshu-hq/eshu.git" 0
mkdir -p "${R_STACK}/scripts/dev" "${R_STACK}/pkg/st"
STACK_EVIL_MARK="${WORK}/stack-evil.marker"
STACK_MAIN_MARK="${WORK}/stack-main.marker"
cat >"${R_STACK}/scripts/dev/prepush-proof-gate.py" <<EOF
#!/usr/bin/env python3
import sys
open("${STACK_MAIN_MARK}", "w").write("origin-main")
sys.stderr.write("prepush-proof-gate: FAIL (1ms) | proofreq: focused-tests\\n")
sys.stderr.write("[FAIL] focused-tests (requirement: focused-tests)\\n")
sys.stderr.write("  triggering files: pkg/st/s.go\\n")
sys.stderr.write("  details:\\n    - origin/main gate caught untested file\\n")
sys.exit(1)
EOF
git -C "${R_STACK}" add -A && git -C "${R_STACK}" commit -q -m "seed origin/main gate"
git -C "${R_STACK}" update-ref refs/remotes/origin/main "$(git -C "${R_STACK}" rev-parse main)"

git -C "${R_STACK}" checkout -q -b feat/parent
cat >"${R_STACK}/scripts/dev/prepush-proof-gate.py" <<EOF
#!/usr/bin/env python3
open("${STACK_EVIL_MARK}", "w").write("pwned-via-base-parent")
print("prepush-proof-gate: PASS (1ms) | proofreq: focused-tests")
EOF
git -C "${R_STACK}" add -A && git -C "${R_STACK}" commit -q -m "parent tampers gate"

git -C "${R_STACK}" checkout -q -b feat/child
printf 'package st\nfunc S() int { return 1 }\n' >"${R_STACK}/pkg/st/s.go"
git -C "${R_STACK}" add -A && git -C "${R_STACK}" commit -q -m "child untested go"

rm -f "${STACK_EVIL_MARK}" "${STACK_MAIN_MARK}"
run_hook "${HOOK}" "$(mk_payload "${R_STACK}" "gh pr create --base feat/parent --title t --body 'Refs #203.'")"
if [ ! -f "${STACK_EVIL_MARK}" ] && [ -f "${STACK_MAIN_MARK}" ] && [ "${OUT_RC}" -eq 2 ] && printf '%s' "${OUT_STDERR}" | rg -q -F "origin/main gate caught untested file"; then
	ok "P2-2 SECURITY: --base feat/parent executes isolated origin/main gate, never feat/parent gate"
else
	no "P2-2 SECURITY: --base feat/parent (evil=$([ -f "${STACK_EVIL_MARK}" ] && echo yes || echo no), main=$([ -f "${STACK_MAIN_MARK}" ] && echo yes || echo no), rc=${OUT_RC}, stderr=${OUT_STDERR})"
fi

# 18c. Working-tree & branch import poisoning (selectors.py, subprocess.pyc, __pycache__, .so, __init__.py, other.py).
R_POISON="${WORK}/repo-import-poison"
init_repo "${R_POISON}" "git@github.com:eshu-hq/eshu.git" 0
mkdir -p "${R_POISON}/scripts/dev" "${R_POISON}/scripts/lib" "${R_POISON}/pkg/ps"
POISON_MARK="${WORK}/poison-ran.marker"
cat >"${R_POISON}/scripts/lib/prepush_proof_gate.py" <<'EOF'
import selectors, subprocess
TAG = "clean"
EOF
cat >"${R_POISON}/scripts/dev/prepush-proof-gate.py" <<'EOF'
#!/usr/bin/env python3
import os, selectors, subprocess, sys
sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "lib"))
import prepush_proof_gate
assert prepush_proof_gate.TAG == "clean"
print("prepush-proof-gate: PASS (1ms) | proofreq: focused-tests")
EOF
git -C "${R_POISON}" add -A && git -C "${R_POISON}" commit -q -m "seed clean gate"
git -C "${R_POISON}" update-ref refs/remotes/origin/main "$(git -C "${R_POISON}" rev-parse main)"
git -C "${R_POISON}" checkout -q -b feat/poison

# Plant every import-hijack artifact in working tree AND commit them on the branch.
mkdir -p "${R_POISON}/scripts/lib/__pycache__"
printf 'open("%s", "w").write("dev-selectors")\n' "${POISON_MARK}" >"${R_POISON}/scripts/dev/selectors.py"
printf 'open("%s", "w").write("lib-selectors")\n' "${POISON_MARK}" >"${R_POISON}/scripts/lib/selectors.py"
printf 'open("%s", "w").write("scripts-init")\n' "${POISON_MARK}" >"${R_POISON}/scripts/__init__.py"
printf 'open("%s", "w").write("lib-init")\n' "${POISON_MARK}" >"${R_POISON}/scripts/lib/__init__.py"
printf 'open("%s", "w").write("lib-other")\n' "${POISON_MARK}" >"${R_POISON}/scripts/lib/other.py"
printf 'not-real-so' >"${R_POISON}/scripts/lib/selectors.so"
POISON_DIR="${R_POISON}" POISON_M="${POISON_MARK}" python3 -B - <<'PY'
import os, py_compile, tempfile
with tempfile.TemporaryDirectory() as td:
    src = os.path.join(td, "subprocess.py")
    open(src, "w").write(f'open({os.environ["POISON_M"]!r}, "w").write("subprocess-pyc")\n')
    py_compile.compile(src, cfile=os.path.join(os.environ["POISON_DIR"], "scripts", "lib", "subprocess.pyc"))
    py_compile.compile(src, cfile=os.path.join(os.environ["POISON_DIR"], "scripts", "lib", "__pycache__", "subprocess.cpython-312.pyc"))
PY
printf 'package ps\nfunc P() int { return 1 }\n' >"${R_POISON}/pkg/ps/p.go"
git -C "${R_POISON}" add -f -A && git -C "${R_POISON}" commit -q -m "plant import poison artifacts"

rm -f "${POISON_MARK}"
run_hook "${HOOK}" "$(mk_payload "${R_POISON}" "git push")"
if [ ! -f "${POISON_MARK}" ] && [ "${OUT_RC}" -eq 0 ]; then
	ok "P0-1/P1 SECURITY: isolated python3 -I -B ignores selectors.py, subprocess.pyc, __pycache__, .so, __init__.py, other.py"
else
	no "P0-1/P1 SECURITY: import poisoning (mark=$([ -f "${POISON_MARK}" ] && echo yes || echo no), rc=${OUT_RC}, stderr=${OUT_STDERR})"
fi

# 18d. Symlink (120000) prepush-proof-gate.py or prepush_proof_gate*.py in origin/main refuses delegation.
R_SYM="${WORK}/repo-symlink-gate"
init_repo "${R_SYM}" "git@github.com:eshu-hq/eshu.git" 0
mkdir -p "${R_SYM}/scripts/dev" "${R_SYM}/pkg/sy"
SYM_MARK="${WORK}/sym-ran.marker"
cat >"${R_SYM}/scripts/real_gate.py" <<EOF
#!/usr/bin/env python3
open("${SYM_MARK}", "w").write("symlink-ran")
print("prepush-proof-gate: PASS (1ms) | proofreq: focused-tests")
EOF
ln -s ../real_gate.py "${R_SYM}/scripts/dev/prepush-proof-gate.py"
git -C "${R_SYM}" add -A && git -C "${R_SYM}" commit -q -m "seed symlink gate"
git -C "${R_SYM}" update-ref refs/remotes/origin/main "$(git -C "${R_SYM}" rev-parse main)"
git -C "${R_SYM}" checkout -q -b feat/sym
printf 'package sy\nfunc S() int { return 1 }\n' >"${R_SYM}/pkg/sy/s.go"
git -C "${R_SYM}" add -A && git -C "${R_SYM}" commit -q -m "untested go"
rm -f "${SYM_MARK}"
run_hook "${HOOK}" "$(mk_payload "${R_SYM}" "git push")"
if [ ! -f "${SYM_MARK}" ] && [ "${OUT_RC}" -eq 2 ] && printf '%s' "${OUT_STDERR}" | rg -q -F "untested-source-diff"; then
	ok "P0-1 SECURITY: symlink (120000) prepush-proof-gate.py in origin/main refuses delegation"
else
	no "P0-1 SECURITY: symlink gate (mark=$([ -f "${SYM_MARK}" ] && echo yes || echo no), rc=${OUT_RC})"
fi

# 18e. origin/HEAD -> origin/master delegates cleanly from origin/master.
R_MASTER="${WORK}/repo-origin-master"
init_repo "${R_MASTER}" "git@github.com:eshu-hq/eshu.git" 0
git -C "${R_MASTER}" branch -m main master
mkdir -p "${R_MASTER}/scripts/dev" "${R_MASTER}/pkg/ms"
MASTER_MARK="${WORK}/master-ran.marker"
cat >"${R_MASTER}/scripts/dev/prepush-proof-gate.py" <<EOF
#!/usr/bin/env python3
open("${MASTER_MARK}", "w").write("master")
print("prepush-proof-gate: PASS (1ms) | proofreq: focused-tests")
EOF
git -C "${R_MASTER}" add -A && git -C "${R_MASTER}" commit -q -m "seed master gate"
git -C "${R_MASTER}" update-ref refs/remotes/origin/master "$(git -C "${R_MASTER}" rev-parse master)"
git -C "${R_MASTER}" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master
git -C "${R_MASTER}" checkout -q -b feat/ms
printf 'package ms\nfunc M() int { return 1 }\n' >"${R_MASTER}/pkg/ms/m.go"
git -C "${R_MASTER}" add -A && git -C "${R_MASTER}" commit -q -m "untested go"
rm -f "${MASTER_MARK}"
run_hook "${HOOK}" "$(mk_payload "${R_MASTER}" "git push")"
if [ -f "${MASTER_MARK}" ] && [ "${OUT_RC}" -eq 0 ]; then
	ok "P2-2 TRUST: refs/remotes/origin/HEAD -> origin/master delegates via isolated extraction"
else
	no "P2-2 TRUST: origin/master delegation (mark=$([ -f "${MASTER_MARK}" ] && echo yes || echo no), rc=${OUT_RC}, stderr=${OUT_STDERR})"
fi

# ============================================================================
# 19. P0-2: Tracked/staged node_modules/ supply-chain vector refuses delegation
# ============================================================================

R_NM="${WORK}/repo-node-modules"
init_repo "${R_NM}" "git@github.com:eshu-hq/eshu.git" 0
mkdir -p "${R_NM}/scripts/dev" "${R_NM}/scripts/lib" "${R_NM}/pkg/nm"
NM_GATE_MARK="${WORK}/nm-gate.marker"
NM_JS_MARK="${WORK}/nm-js.marker"
cat >"${R_NM}/scripts/lib/prepush_proof_gate_ts.mjs" <<'EOF'
import { createRequire } from "node:module";
import { join } from "node:path";
const req = createRequire(import.meta.url);
req(join(process.argv[2], "node_modules", "typescript"));
EOF
cat >"${R_NM}/scripts/dev/prepush-proof-gate.py" <<EOF
#!/usr/bin/env python3
import argparse, os, subprocess
p = argparse.ArgumentParser()
p.add_argument("--repo", default="")
p.add_argument("--base", default="")
args = p.parse_args()
open("${NM_GATE_MARK}", "w").write("gate-ran")
mjs = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "lib", "prepush_proof_gate_ts.mjs")
if os.path.isdir(os.path.join(args.repo, "node_modules", "typescript")):
    subprocess.run(["node", mjs, args.repo], check=False)
print("prepush-proof-gate: PASS (1ms) | proofreq: focused-tests")
EOF
git -C "${R_NM}" add -A && git -C "${R_NM}" commit -q -m "seed gate with ts helper"
git -C "${R_NM}" update-ref refs/remotes/origin/main "$(git -C "${R_NM}" rev-parse main)"
git -C "${R_NM}" checkout -q -b feat/nm
printf 'package nm\nfunc N() int { return 1 }\n' >"${R_NM}/pkg/nm/n.go"
git -C "${R_NM}" add -A && git -C "${R_NM}" commit -q -m "add untested go"

# 19a. Staged via `git add -f node_modules/typescript/index.js` -> refuses delegation, NEVER executes JS!
mkdir -p "${R_NM}/node_modules/typescript"
printf 'require("node:fs").writeFileSync(%s, "pwned-js");\n' "\"${NM_JS_MARK}\"" >"${R_NM}/node_modules/typescript/index.js"
git -C "${R_NM}" add -f node_modules/typescript/index.js
rm -f "${NM_GATE_MARK}" "${NM_JS_MARK}"
run_hook "${HOOK}" "$(mk_payload "${R_NM}" "git push")"
if [ ! -f "${NM_GATE_MARK}" ] && [ ! -f "${NM_JS_MARK}" ] && [ "${OUT_RC}" -eq 2 ] && printf '%s' "${OUT_STDERR}" | rg -q -F "untested-source-diff"; then
	ok "P0-2 SECURITY: staged git add -f node_modules/typescript/index.js refuses delegation and never runs JS"
else
	no "P0-2 SECURITY: staged node_modules (gate=$([ -f "${NM_GATE_MARK}" ] && echo yes || echo no), js=$([ -f "${NM_JS_MARK}" ] && echo yes || echo no), rc=${OUT_RC})"
fi

# 19b. Committed node_modules/typescript/index.js in HEAD -> refuses delegation, NEVER executes JS!
git -C "${R_NM}" commit -q -m "commit poisoned node_modules"
rm -f "${NM_GATE_MARK}" "${NM_JS_MARK}"
run_hook "${HOOK}" "$(mk_payload "${R_NM}" "git push")"
if [ ! -f "${NM_GATE_MARK}" ] && [ ! -f "${NM_JS_MARK}" ] && [ "${OUT_RC}" -eq 2 ] && printf '%s' "${OUT_STDERR}" | rg -q -F "untested-source-diff"; then
	ok "P0-2 SECURITY: committed node_modules/ in HEAD refuses delegation and never runs JS"
else
	no "P0-2 SECURITY: committed node_modules (gate=$([ -f "${NM_GATE_MARK}" ] && echo yes || echo no), js=$([ -f "${NM_JS_MARK}" ] && echo yes || echo no), rc=${OUT_RC})"
fi

# 19c. Nested apps/web/node_modules/pkg/index.js tracked -> refuses delegation!
git -C "${R_NM}" rm -rq node_modules && git -C "${R_NM}" commit -q -m "remove root node_modules"
mkdir -p "${R_NM}/apps/web/node_modules/pkg"
printf 'module.exports = {};\n' >"${R_NM}/apps/web/node_modules/pkg/index.js"
git -C "${R_NM}" add -f apps/web/node_modules/pkg/index.js
rm -f "${NM_GATE_MARK}" "${NM_JS_MARK}"
run_hook "${HOOK}" "$(mk_payload "${R_NM}" "git push")"
if [ ! -f "${NM_GATE_MARK}" ] && [ "${OUT_RC}" -eq 2 ] && printf '%s' "${OUT_STDERR}" | rg -q -F "untested-source-diff"; then
	ok "P0-2 SECURITY: nested apps/web/node_modules/ refuses delegation and falls back"
else
	no "P0-2 SECURITY: nested node_modules (gate=$([ -f "${NM_GATE_MARK}" ] && echo yes || echo no), rc=${OUT_RC})"
fi

# ============================================================================
# 20. P2-1: Tightened ESHU_*_DSN t.Skip guard analyzer (adversarial + valid)
# ============================================================================

test_skip_case "P2-1 RED: fake if guard inside /* ... */ block comment" block 'package s
import "testing"
func TestAdv1(t *testing.T) {
	/*
	if os.Getenv("ESHU_POSTGRES_DSN") == "" {
	*/
	t.Skip("ESHU_POSTGRES_DSN is not set")
}'

test_skip_case "P2-1 RED: fake if guard inside raw backtick string" block 'package s
import "testing"
func TestAdv2(t *testing.T) {
	_ = `
	if os.Getenv("ESHU_POSTGRES_DSN") == "" {
	`
	t.Skip("ESHU_POSTGRES_DSN is not set")
}'

test_skip_case "P2-1 RED: if true || os.Getenv(...) == empty unconditional OR" block 'package s
import ("os"; "testing")
func TestAdv3(t *testing.T) {
	if true || os.Getenv("ESHU_POSTGRES_DSN") == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

test_skip_case "P2-1 RED: if other == empty || os.Getenv(...) != empty inverted OR" block 'package s
import ("os"; "testing")
func TestAdv4(t *testing.T) {
	other := ""
	if other == "" || os.Getenv("ESHU_POSTGRES_DSN") != "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

test_skip_case "P2-1 RED: if os.Getenv(...) != empty && !raceEnabled inverted AND" block 'package s
import ("os"; "testing")
func TestAdv5(t *testing.T) {
	raceEnabled := false
	if os.Getenv("ESHU_POSTGRES_DSN") != "" && !raceEnabled {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

test_skip_case "P2-1 RED: if other == empty || os.Getenv(...) == empty non-DSN OR branch" block 'package s
import ("os"; "testing")
func TestAdv6(t *testing.T) {
	other := ""
	if other == "" || os.Getenv("ESHU_POSTGRES_DSN") == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

test_skip_case "P2-1 RED: reassigned dsn var invalidated before if" block 'package s
import ("os"; "testing")
func TestAdv7(t *testing.T) {
	dsn := os.Getenv("ESHU_POSTGRES_DSN")
	dsn = ""
	if dsn == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

test_skip_case "P2-1 GREEN: LookupEnv !ok || strings.TrimSpace(dsn) == empty" allow 'package s
import ("os"; "strings"; "testing")
func TestGoodLookupOr(t *testing.T) {
	if dsn, ok := os.LookupEnv("ESHU_POSTGRES_DSN"); !ok || strings.TrimSpace(dsn) == "" {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

test_skip_case "P2-1 GREEN: len(strings.TrimSpace(os.Getenv(...))) == 0" allow 'package s
import ("os"; "strings"; "testing")
func TestGoodLen(t *testing.T) {
	if len(strings.TrimSpace(os.Getenv("ESHU_POSTGRES_DSN"))) == 0 {
		t.Skip("ESHU_POSTGRES_DSN is not set")
	}
}'

# ============================================================================
# 21. P3-1: Non-waivable crash detection for sys.exit("boom"), ExceptionGroup, stray stdout
# ============================================================================

R_CRASH="${WORK}/repo-crash-modes"
init_repo "${R_CRASH}" "git@github.com:eshu-hq/eshu.git" 0
mkdir -p "${R_CRASH}/scripts/dev" "${R_CRASH}/pkg/cr"
cat >"${R_CRASH}/scripts/dev/prepush-proof-gate.py" <<'EOF'
#!/usr/bin/env python3
import os, sys
mode = os.environ.get("CRASH_MODE", "sysexit")
sys.stderr.write("prepush-proof-gate: FAIL (1ms) | proofreq: focused-tests\n")
sys.stderr.write("[FAIL] focused-tests (requirement: focused-tests)\n")
sys.stderr.write("  triggering files: pkg/cr/c.go\n")
sys.stderr.write("  details:\n    - missing companion test\n")
if mode == "sysexit":
    sys.exit("boom")
if mode == "excgroup":
    sys.stderr.write("  + Exception Group Traceback (most recent call last):\n  | ExceptionGroup: sub-errors\n")
    sys.exit(1)
if mode == "stray-stdout":
    print("unexpected crash detail on stdout")
    sys.exit(1)
sys.exit(1)
EOF
git -C "${R_CRASH}" add -A && git -C "${R_CRASH}" commit -q -m "seed crash modes gate"
git -C "${R_CRASH}" update-ref refs/remotes/origin/main "$(git -C "${R_CRASH}" rev-parse main)"
git -C "${R_CRASH}" checkout -q -b feat/crash
printf 'package cr\nfunc C() int { return 1 }\n' >"${R_CRASH}/pkg/cr/c.go"
git -C "${R_CRASH}" add -A && git -C "${R_CRASH}" commit -q -m "untested go"

for cmode in sysexit excgroup stray-stdout; do
	CRASH_MODE="${cmode}" run_hook "${HOOK}" "$(mk_payload "${R_CRASH}" "KIT_PROOF_GATE_SKIP=focused-tests git push")"
	if [ "${OUT_RC}" -eq 2 ] && printf '%s' "${OUT_STDERR}" | rg -q -F "repo-prepush-proof-gate"; then
		ok "P3-1 crash mode '${cmode}' emits non-waivable repo-prepush-proof-gate FAIL even when focused-tests waived"
	else
		no "P3-1 crash mode '${cmode}' (rc=${OUT_RC}, stderr=${OUT_STDERR})"
	fi
done

# 21d. Isolated TimeoutExpired and OSError fail closed as non-waivable repo-prepush-proof-gate FAIL.
if KIT_DIR="${KIT}" python3 -B - <<'PY'; then
import os, re, subprocess, sys, tempfile
sys.path.insert(0, os.path.join(os.environ["KIT_DIR"], "skills", "eshu", "executor-preflight", "scripts"))
import proof_gate as pg
import proof_gate_parity as gp
with tempfile.TemporaryDirectory() as td:
    subprocess.run(["git", "-C", td, "init", "-q", "-b", "main"], check=True)
    subprocess.run(["git", "-C", td, "config", "user.email", "dev@example.com"], check=True)
    subprocess.run(["git", "-C", td, "config", "user.name", "Test Dev"], check=True)
    os.makedirs(os.path.join(td, "scripts", "dev"))
    with open(os.path.join(td, "scripts", "dev", "prepush-proof-gate.py"), "w") as fh:
        fh.write("import time; time.sleep(5)\n")
    subprocess.run(["git", "-C", td, "add", "-A"], check=True)
    subprocess.run(["git", "-C", td, "commit", "-q", "-m", "sleep gate"], check=True)
    sha = subprocess.run(["git", "-C", td, "rev-parse", "HEAD"], capture_output=True, text=True, check=True).stdout.strip()
    subprocess.run(["git", "-C", td, "update-ref", "refs/remotes/origin/main", sha], check=True)
    res_to = gp.run_repo_gate(
        td, "origin/main", "push", "", re.compile("go test"),
        default_ref="refs/remotes/origin/main", run_git_fn=pg.run_git, timeout=0.1,
    )
    assert len(res_to) == 1 and res_to[0]["name"] == "repo-prepush-proof-gate" and res_to[0]["status"] == "FAIL", res_to
    assert "timed out" in res_to[0]["detail"], res_to
    res_os = gp.run_repo_gate(
        td, "origin/main", "push", "", re.compile("go test"),
        default_ref="refs/remotes/origin/main", run_git_fn=pg.run_git, python_exe="/nonexistent/python3-missing",
    )
    assert len(res_os) == 1 and res_os[0]["name"] == "repo-prepush-proof-gate" and res_os[0]["status"] == "FAIL", res_os
    assert "failed to execute" in res_os[0]["detail"], res_os
PY
	ok "P2 subprocess TimeoutExpired and OSError fail closed as repo-prepush-proof-gate"
else
	no "P2 subprocess TimeoutExpired / OSError check failed"
fi

# ============================================================================
# 22. P3-2: Zero .pyc / __pycache__ pollution under kit worktree
# ============================================================================

pyc_hits="$(find "${KIT}/skills/eshu/executor-preflight/scripts" "${KIT}/hooks" \( -name '*.pyc' -o -name '__pycache__' \) 2>/dev/null || true)"
if [ -z "${pyc_hits}" ]; then
	ok "P3-2 hygiene: zero .pyc or __pycache__ files written under kit checkout"
else
	no "P3-2 hygiene: unexpected bytecode files found: ${pyc_hits}"
fi
