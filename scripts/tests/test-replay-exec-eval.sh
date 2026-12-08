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

# Sweep: --all runs every case GREEN on its compliant patch.
if bash "${REPLAY}" exec --all --exec-root "${EXEC_ROOT}" --json-out "${work}/all.json" >/dev/null 2>&1; then
	ok "exec --all exits zero"
else
	no "exec --all exits zero"
fi

printf '\nreplay-exec-eval: %d passed, %d failed\n' "${passed}" "${failed}"
[ "${failed}" -eq 0 ]
