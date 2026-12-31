#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# Hermetic positive and negative tests for hooks/public-hygiene.sh,
# hooks/lib/public-hygiene-check.py, hooks/agy/public-hygiene.sh,
# hooks/muse/public-hygiene.sh, hooks/hooks.json, and .pre-commit-hooks.yaml.
set -euo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CHECKER="${KIT_DIR}/hooks/lib/public-hygiene-check.py"
HOOK="${KIT_DIR}/hooks/public-hygiene.sh"
AGY_HOOK="${KIT_DIR}/hooks/agy/public-hygiene.sh"
MUSE_HOOK="${KIT_DIR}/hooks/muse/public-hygiene.sh"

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

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

init_repo() {
	local dir="$1"
	local origin="${2:-https://github.com/eshu-hq/eshu-demo.git}"
	mkdir -p "${dir}"
	git -C "${dir}" init -q -b main
	git -C "${dir}" config user.email "test@example.com"
	git -C "${dir}" config user.name "Test"
	git -C "${dir}" remote add origin "${origin}"
	printf '# Demo\n\nPlain-English overview.\n' >"${dir}/README.md"
	git -C "${dir}" add README.md
	git -C "${dir}" commit -q -m "initial"
	git -C "${dir}" update-ref refs/remotes/origin/main HEAD
}

# 1. Registration checks across hooks.json and .pre-commit-hooks.yaml.
for cfg in hooks/hooks.json hooks/agy/hooks.json hooks/muse/hooks.json; do
	if python3 -m json.tool "${KIT_DIR}/${cfg}" >/dev/null 2>&1 &&
		rg -q 'public-hygiene\.sh' "${KIT_DIR}/${cfg}"; then
		ok "registered in ${cfg}"
	else
		no "registered in ${cfg}"
	fi
done

if rg -q 'id: public-hygiene' "${KIT_DIR}/.pre-commit-hooks.yaml" &&
	rg -q 'public-hygiene-check\.py' "${KIT_DIR}/.pre-commit-hooks.yaml"; then
	ok "registered in .pre-commit-hooks.yaml"
else
	no "registered in .pre-commit-hooks.yaml"
fi

# 2. Negative (blocking) cases in --mode pre-commit: sprint codes, tracker leaks, AI jargon.
repo_neg="${work}/repo-neg"
init_repo "${repo_neg}"

for sample in \
	"sprint-b7|README.md|See B-7 gate output." \
	"sprint-c14|README.md|Verify C-14 before release." \
	"sprint-pra1|README.md|Landed in PR-A1." \
	"sprint-r4|README.md|Track R-4 migration." \
	"sprint-ifa-p3|README.md|Run Ifa P3 matrix." \
	"sprint-odu|README.md|Update the Odù fixture." \
	"sprint-rc|README.md|Add rc-05 assertion." \
	"tracker-raw|README.md|Fixed in #13598 for operators." \
	"tracker-workflow|.github/workflows/ci.yml|# Tracking #4321" \
	"tracker-dashboard|observability/dashboards/overview.json|{\"title\": \"Fix #9876\"}" \
	"tracker-org|docs/public/guide.md|See eshu-hq/eshu#1234." \
	"jargon-lane|README.md|Completed in Lane-1b." \
	"jargon-t0|README.md|Measured during T0 census." \
	"jargon-arbiter|README.md|Recorded as arbiter delta." \
	"jargon-coauthor|README.md|Co-Authored-By: Claude <noreply@anthropic.com>"; do
	name="${sample%%|*}"
	rest="${sample#*|}"
	rel="${rest%%|*}"
	body="${rest#*|}"
	mkdir -p "${repo_neg}/$(dirname "${rel}")"
	printf '%s\n' "${body}" >"${repo_neg}/${rel}"
	git -C "${repo_neg}" add "${rel}"
	rc=0
	err="$(python3 "${CHECKER}" --mode pre-commit --repo-root "${repo_neg}" 2>&1)" || rc=$?
	git -C "${repo_neg}" reset -q -- "${rel}"
	rm -f "${repo_neg}/${rel}"
	git -C "${repo_neg}" checkout -q -- README.md 2>/dev/null || true
	if [ "${rc}" -eq 1 ] && printf '%s' "${err}" | rg -q 'FAIL public-hygiene:'; then
		ok "blocks ${name} in pre-commit mode"
	else
		no "blocks ${name} in pre-commit mode (rc=${rc}, err=${err})"
	fi
done

# 3. Positive (passing) cases in --mode pre-commit.
repo_pos="${work}/repo-pos"
init_repo "${repo_pos}"
mkdir -p "${repo_pos}/docs/public" "${repo_pos}/observability/dashboards" "${repo_pos}/testdata"
cat >"${repo_pos}/README.md" <<'MD'
# Eshu Demo

Runs the Conformance Suite, Determinism Matrix, Fault-Injection Suite, and
End-to-End Integration Suite against the Expected Snapshot and named Scenarios.
MD
printf '{"color": "#333", "bg": "#ffffff", "accent": "#456"}\n' >"${repo_pos}/observability/dashboards/theme.json"
printf '## Unreleased\n- Fixed B-7 and #13598 in changelog history.\n' >"${repo_pos}/CHANGELOG.md"
printf 'Synthetic fixture: B-12 Odù #9999\n' >"${repo_pos}/testdata/sample.txt"
git -C "${repo_pos}" add README.md observability/dashboards/theme.json CHANGELOG.md testdata/sample.txt
if python3 "${CHECKER}" --mode pre-commit --repo-root "${repo_pos}" >/dev/null 2>&1; then
	ok "allows clean plain-English docs, hex colors, CHANGELOG, and testdata"
else
	no "allows clean plain-English docs, hex colors, CHANGELOG, and testdata"
fi

# 4. PreToolUse hook mode: blocks git push with banned sprint code, passes non-eshu & dry-run & overrides.
repo_push="${work}/repo-push"
init_repo "${repo_push}"
printf '\nSee B-12 snapshot.\n' >>"${repo_push}/README.md"
git -C "${repo_push}" add README.md
git -C "${repo_push}" commit -q -m "add banned ref"

payload_push="$(python3 -c 'import json,sys; print(json.dumps({"tool_name":"Bash","cwd":sys.argv[1],"session_id":"s1","tool_input":{"command":"git push origin main"}}))' "${repo_push}")"
rc=0
err="$(printf '%s' "${payload_push}" | bash "${HOOK}" 2>&1)" || rc=$?
if [ "${rc}" -eq 2 ] && printf '%s' "${err}" | rg -q 'FAIL public-hygiene:.*B-12'; then
	ok "hook blocks git push containing B-12 (exit 2)"
else
	no "hook blocks git push containing B-12 (rc=${rc}, err=${err})"
fi

payload_dry="$(python3 -c 'import json,sys; print(json.dumps({"tool_name":"Bash","cwd":sys.argv[1],"tool_input":{"command":"git push --dry-run origin main"}}))' "${repo_push}")"
if printf '%s' "${payload_dry}" | bash "${HOOK}" >/dev/null 2>&1; then
	ok "hook allows git push --dry-run"
else
	no "hook allows git push --dry-run"
fi

if printf '%s' "${payload_push}" | KIT_PUBLIC_HYGIENE_OFF=1 bash "${HOOK}" >/dev/null 2>&1; then
	ok "hook honors KIT_PUBLIC_HYGIENE_OFF=1 override"
else
	no "hook honors KIT_PUBLIC_HYGIENE_OFF=1 override"
fi

# Non-eshu repo fails open.
repo_other="${work}/repo-other"
init_repo "${repo_other}" "https://github.com/example-org/unrelated.git"
printf '\nSee B-12 snapshot.\n' >>"${repo_other}/README.md"
git -C "${repo_other}" add README.md
git -C "${repo_other}" commit -q -m "add banned ref"
payload_other="$(python3 -c 'import json,sys; print(json.dumps({"tool_name":"Bash","cwd":sys.argv[1],"tool_input":{"command":"git push origin main"}}))' "${repo_other}")"
if printf '%s' "${payload_other}" | bash "${HOOK}" >/dev/null 2>&1; then
	ok "hook fails open outside eshu-hq/* repos"
else
	no "hook fails open outside eshu-hq/* repos"
fi

# 5. Wrappers are executable and exist for agy and muse.
if [ -x "${AGY_HOOK}" ] && [ -x "${MUSE_HOOK}" ]; then
	ok "agy and muse public-hygiene wrappers are executable"
else
	no "agy and muse public-hygiene wrappers are executable"
fi

printf '\npublic-hygiene: %s passed, %s failed\n' "${passed}" "${failed}"
[ "${failed}" -eq 0 ]
