#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# Execution-graded evals (issue #196): each evals/exec/<case> ships a minimal
# hermetic Go fixture with a seeded compliant patch (must go GREEN) and a
# seeded violating patch (must stay RED) under scripts/replay-eval.sh exec.
set -uo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
REPLAY="${KIT_DIR}/scripts/replay-eval.sh"
EXEC_ROOT="${KIT_DIR}/evals/exec"

export TMPDIR="${HOME}/.cache/eshu-goal-tmp"
mkdir -p "${TMPDIR}"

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

if [ ! -x "${REPLAY}" ]; then
	no "scripts/replay-eval.sh is executable"
	printf '\nreplay-exec-eval: %d passed, %d failed\n' "${passed}" "${failed}"
	exit 1
fi

# The four owned skill cases must exist with a case descriptor each.
cases=(
	golang-engineering-exec-1
	postgres-rigor-exec-1
	concurrency-deadlock-rigor-exec-1
	correct-exec-1
)
for c in "${cases[@]}"; do
	if [ -f "${EXEC_ROOT}/${c}/case.json" ]; then
		ok "case present: ${c}"
	else
		no "case present: ${c}"
	fi
done

pass_of() {
	python3 -c 'import json,sys; print("yes" if json.load(sys.stdin).get("pass") is True else "no")'
}

work="$(mktemp -d "${TMPDIR}/replay-exec-eval.XXXXXX")"
trap 'rm -rf "${work}"' EXIT

# RED/GREEN per case: violating stays RED, base stays RED, compliant goes GREEN.
for c in "${cases[@]}"; do
	dir="${EXEC_ROOT}/${c}"
	[ -f "${dir}/case.json" ] || continue
	if bash "${REPLAY}" exec --case "${dir}" --patch violating --json-out "${work}/${c}-bad.json" >/dev/null 2>&1; then
		no "violating patch exits nonzero: ${c}"
	else
		ok "violating patch exits nonzero: ${c}"
	fi
	if [ "$(pass_of <"${work}/${c}-bad.json" 2>/dev/null || echo no)" = "no" ]; then
		ok "violating patch reports pass=false: ${c}"
	else
		no "violating patch reports pass=false: ${c}"
	fi
	if bash "${REPLAY}" exec --case "${dir}" --patch base --json-out "${work}/${c}-base.json" >/dev/null 2>&1; then
		no "base fixture exits nonzero (bug exposed): ${c}"
	else
		ok "base fixture exits nonzero (bug exposed): ${c}"
	fi
	if bash "${REPLAY}" exec --case "${dir}" --patch compliant --json-out "${work}/${c}-good.json" >/dev/null 2>&1; then
		ok "compliant patch exits zero: ${c}"
	else
		no "compliant patch exits zero: ${c}"
	fi
	if [ "$(pass_of <"${work}/${c}-good.json" 2>/dev/null || echo no)" = "yes" ]; then
		ok "compliant patch reports pass=true: ${c}"
	else
		no "compliant patch reports pass=true: ${c}"
	fi
done

# Captured output: the GREEN run must carry the verifier transcript.
if python3 -c 'import json,sys; runs = json.load(open(sys.argv[1])).get("verifiers", []); assert runs and any(r.get("stdout", "") != "" for r in runs)' "${work}/golang-engineering-exec-1-good.json" 2>/dev/null; then
	ok "GREEN result carries captured verifier stdout"
else
	no "GREEN result carries captured verifier stdout"
fi

# Isolation: two back-to-back GREEN runs agree (no shared mutable state).
d0="${EXEC_ROOT}/golang-engineering-exec-1"
if bash "${REPLAY}" exec --case "${d0}" --patch compliant --json-out "${work}/iso-a.json" >/dev/null 2>&1 &&
	bash "${REPLAY}" exec --case "${d0}" --patch compliant --json-out "${work}/iso-b.json" >/dev/null 2>&1 &&
	python3 -c 'import json,sys; a = json.load(open(sys.argv[1])); b = json.load(open(sys.argv[2])); assert a.get("pass") is True and b.get("pass") is True; assert [v["name"] for v in a["verifiers"]] == [v["name"] for v in b["verifiers"]]' "${work}/iso-a.json" "${work}/iso-b.json" 2>/dev/null; then
	ok "repeated runs are isolated and agree"
else
	no "repeated runs are isolated and agree"
fi

# Error surface: unknown case fails loudly with a FIX hint.
if bash "${REPLAY}" exec --case "${EXEC_ROOT}/does-not-exist" --json-out "${work}/missing.json" >/dev/null 2>"${work}/missing.err"; then
	no "unknown case exits nonzero"
else
	ok "unknown case exits nonzero"
fi
if grep -q "FIX:" "${work}/missing.err" 2>/dev/null; then
	ok "unknown case prints a FIX hint"
else
	no "unknown case prints a FIX hint"
fi

# Malformed shapes: loud _fail with a FIX hint, no bare traceback.
m1="${work}/malformed-no-patches"
mkdir -p "${m1}/base"
cat >"${m1}/case.json" <<'EOF'
{"id": "malformed-no-patches", "base": "base", "verifiers": [{"name": "go-test", "run": ["go", "test", "./..."]}]}
EOF
if bash "${REPLAY}" exec --case "${m1}" --patch compliant --json-out "${work}/m1.json" >/dev/null 2>"${work}/m1.err"; then
	no "missing patches key exits nonzero"
else
	ok "missing patches key exits nonzero"
fi
if grep -q "FIX:" "${work}/m1.err" 2>/dev/null; then
	ok "missing patches key prints a FIX hint"
else
	no "missing patches key prints a FIX hint"
fi
if grep -qi "traceback" "${work}/m1.err" 2>/dev/null; then
	no "missing patches key has no traceback"
else
	ok "missing patches key has no traceback"
fi

m2="${work}/malformed-no-run"
mkdir -p "${m2}/base"
touch "${m2}/c.patch" "${m2}/v.patch"
cat >"${m2}/case.json" <<'EOF'
{"id": "malformed-no-run", "base": "base", "patches": {"compliant": "c.patch", "violating": "v.patch"}, "verifiers": [{"name": "go-test"}]}
EOF
if bash "${REPLAY}" exec --case "${m2}" --patch compliant --json-out "${work}/m2.json" >/dev/null 2>"${work}/m2.err"; then
	no "verifier without run exits nonzero"
else
	ok "verifier without run exits nonzero"
fi
if grep -q "FIX:" "${work}/m2.err" 2>/dev/null; then
	ok "verifier without run prints a FIX hint"
else
	no "verifier without run prints a FIX hint"
fi
if grep -qi "traceback" "${work}/m2.err" 2>/dev/null; then
	no "verifier without run has no traceback"
else
	ok "verifier without run has no traceback"
fi

# Missing patch binary: hide it behind a PATH shim (python3+dirname present, patch absent).
mkdir -p "${work}/nopatc/bin"
ln -sf "$(command -v python3)" "${work}/nopatc/bin/python3"
ln -sf "$(command -v dirname)" "${work}/nopatc/bin/dirname"
bash_bin="$(command -v bash)"
if PATH="${work}/nopatc/bin" "${bash_bin}" "${REPLAY}" exec --case "${d0}" --patch compliant --json-out "${work}/m3.json" >/dev/null 2>"${work}/m3.err"; then
	no "missing patch binary exits nonzero"
else
	ok "missing patch binary exits nonzero"
fi
if grep -q "FIX:" "${work}/m3.err" 2>/dev/null && grep -qi "install" "${work}/m3.err" 2>/dev/null; then
	ok "missing patch binary prints a FIX hint naming the install step"
else
	no "missing patch binary prints a FIX hint naming the install step"
fi
if grep -qi "traceback" "${work}/m3.err" 2>/dev/null; then
	no "missing patch binary has no traceback"
else
	ok "missing patch binary has no traceback"
fi

# timeout_s must be a positive int (bools rejected): loud _fail with a FIX
# hint naming timeout_s, no bare traceback.
m4="${work}/malformed-timeout-tmpl"
mkdir -p "${m4}/base"
touch "${m4}/c.patch" "${m4}/v.patch"
n=0
for bad in '"foo"' '0' '-1' 'true'; do
	n=$((n + 1))
	m4case="${work}/malformed-timeout-${n}"
	rm -rf "${m4case}"
	cp -r "${m4}" "${m4case}"
	cat >"${m4case}/case.json" <<EOF
{"id": "malformed-timeout", "base": "base", "patches": {"compliant": "c.patch", "violating": "v.patch"}, "verifiers": [{"name": "go-test", "run": ["go", "test", "./..."]}], "timeout_s": ${bad}}
EOF
	if bash "${REPLAY}" exec --case "${m4case}" --patch compliant --json-out "${work}/m4-${n}.json" >/dev/null 2>"${work}/m4-${n}.err"; then
		no "bad timeout_s ${bad} exits nonzero"
	else
		ok "bad timeout_s ${bad} exits nonzero"
	fi
	if grep -q "FIX:" "${work}/m4-${n}.err" 2>/dev/null && grep -q "timeout_s" "${work}/m4-${n}.err" 2>/dev/null; then
		ok "bad timeout_s ${bad} prints a FIX hint naming timeout_s"
	else
		no "bad timeout_s ${bad} prints a FIX hint naming timeout_s"
	fi
	if grep -qi "traceback" "${work}/m4-${n}.err" 2>/dev/null; then
		no "bad timeout_s ${bad} has no traceback"
	else
		ok "bad timeout_s ${bad} has no traceback"
	fi
done

# Sweep: --all runs every case GREEN on its compliant patch.
if bash "${REPLAY}" exec --all --exec-root "${EXEC_ROOT}" --json-out "${work}/all.json" >/dev/null 2>&1; then
	ok "exec --all exits zero"
else
	no "exec --all exits zero"
fi

printf '\nreplay-exec-eval: %d passed, %d failed\n' "${passed}" "${failed}"
[ "${failed}" -eq 0 ]
