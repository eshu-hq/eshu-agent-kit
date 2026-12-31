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

# 1. Registration checks across hooks.json and .pre-commit-hooks.yaml (stage parity).
for cfg in hooks/hooks.json hooks/agy/hooks.json hooks/muse/hooks.json; do
	if python3 -m json.tool "${KIT_DIR}/${cfg}" >/dev/null 2>&1 &&
		rg -q 'public-hygiene\.sh' "${KIT_DIR}/${cfg}"; then
		ok "registered in ${cfg}"
	else
		no "registered in ${cfg}"
	fi
done

if python3 - "${KIT_DIR}/.pre-commit-hooks.yaml" <<'PY'; then
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
blocks = re.split(r"(?m)^(?=- id: )", text)
entries = {}
for b in blocks:
    m_id = re.search(r"^- id:\s*(\S+)", b)
    m_entry = re.search(r"(?m)^\s*entry:\s*(.+)$", b)
    m_stages = re.search(r"(?m)^\s*stages:\s*\[([^\]]+)\]", b)
    if m_id and m_entry and m_stages:
        entries[m_id.group(1)] = (m_entry.group(1).strip(), [s.strip() for s in m_stages.group(1).split(",")])
assert entries.get("public-hygiene") == ("hooks/lib/public-hygiene-check.py --mode pre-commit", ["pre-commit"]), entries
assert entries.get("public-hygiene-push") == ("hooks/lib/public-hygiene-check.py --mode pre-push", ["pre-push"]), entries
PY
	ok ".pre-commit-hooks.yaml maps pre-commit and pre-push stages to matching modes"
else
	no ".pre-commit-hooks.yaml maps pre-commit and pre-push stages to matching modes"
fi

# 2. Negative (blocking) cases in --mode pre-commit: sprint codes, accented Ifá, tracker leaks, AI jargon.
repo_neg="${work}/repo-neg"
init_repo "${repo_neg}"

for sample in \
	"sprint-b7|README.md|See B-7 gate output." \
	"sprint-c14|README.md|Verify C-14 before release." \
	"sprint-pra1|README.md|Landed in PR-A1." \
	"sprint-r4|README.md|Track R-4 migration." \
	"sprint-ifa-p3|README.md|Run Ifa P3 matrix." \
	"sprint-ifa-accented|README.md|Run Ifá P6 matrix." \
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

# 2b. Diff-header spoofing via added "++ b/CHANGELOG.md" still fails.
printf '++ b/CHANGELOG.md\nSee B-12 and #13598 and Lane-1b.\n' >"${repo_neg}/README.md"
git -C "${repo_neg}" add README.md
rc=0
err="$(python3 "${CHECKER}" --mode pre-commit --repo-root "${repo_neg}" 2>&1)" || rc=$?
git -C "${repo_neg}" reset -q -- README.md && git -C "${repo_neg}" checkout -q -- README.md
if [ "${rc}" -eq 1 ] && printf '%s' "${err}" | rg -q 'B-12' && printf '%s' "${err}" | rg -q '#13598'; then
	ok "blocks diff-header spoofing (++ b/CHANGELOG.md)"
else
	no "blocks diff-header spoofing (rc=${rc}, err=${err})"
fi

# 2c. Unicode filename under docs/public/ and diff.mnemonicPrefix=true.
git -C "${repo_neg}" config core.quotepath true
git -C "${repo_neg}" config diff.mnemonicPrefix true
mkdir -p "${repo_neg}/docs/public"
printf 'Fixed in #13598.\n' >"${repo_neg}/docs/public/café.md"
git -C "${repo_neg}" add "docs/public/café.md"
rc=0
err="$(python3 "${CHECKER}" --mode pre-commit --repo-root "${repo_neg}" 2>&1)" || rc=$?
git -C "${repo_neg}" reset -q -- "docs/public/café.md" && rm -f "${repo_neg}/docs/public/café.md"
if [ "${rc}" -eq 1 ] && printf '%s' "${err}" | rg -q 'docs/public/café\.md:1' && ! printf '%s' "${err}" | rg -q 'i/docs/'; then
	ok "blocks tracker leak in Unicode docs/public/café.md under quotepath+mnemonicPrefix"
else
	no "blocks Unicode docs/public/café.md (rc=${rc}, err=${err})"
fi

# 3. Positive (passing) cases: clean docs, hex/CSS colors, URL fragment, semver rc, nested internal README, CHANGELOG, testdata.
repo_pos="${work}/repo-pos"
init_repo "${repo_pos}"
mkdir -p "${repo_pos}/docs/public" "${repo_pos}/docs/internal" "${repo_pos}/observability/dashboards" "${repo_pos}/testdata"
cat >"${repo_pos}/README.md" <<'MD'
# Eshu Demo

Runs the Conformance Suite, Determinism Matrix, Fault-Injection Suite, and
End-to-End Integration Suite against the Expected Snapshot and named Scenarios.
Release tag v1.2.3-rc-1 is published. Reference anchor: https://example.com/#1234.
MD
printf '{"color": "#333", "bg": "#ffffff", "accent": "#456", "style": "border: 1px solid #369"}\n' >"${repo_pos}/observability/dashboards/theme.json"
printf 'Internal package note referencing #1234.\n' >"${repo_pos}/docs/internal/README.md"
printf '## Unreleased\n- Fixed B-7 and #13598 in changelog history.\n' >"${repo_pos}/CHANGELOG.md"
printf 'Synthetic fixture: B-12 Odù #9999\n' >"${repo_pos}/testdata/sample.txt"
git -C "${repo_pos}" add README.md observability/dashboards/theme.json docs/internal/README.md CHANGELOG.md testdata/sample.txt
if python3 "${CHECKER}" --mode pre-commit --repo-root "${repo_pos}" >/dev/null 2>&1; then
	ok "allows clean docs, hex/CSS colors, URL fragment, semver rc, nested internal README, CHANGELOG, testdata"
else
	no "allows clean docs, hex/CSS colors, URL fragment, semver rc, nested internal README, CHANGELOG, testdata"
fi

# 3b. --mode files positive and negative checks.
bad_file="${work}/bad-doc.md"
printf 'See B-7 gate.\n' >"${bad_file}"
rc=0
python3 "${CHECKER}" --mode files "${bad_file}" >/dev/null 2>&1 || rc=$?
if [ "${rc}" -eq 1 ] && python3 "${CHECKER}" --mode files "${repo_pos}/README.md" >/dev/null 2>&1; then
	ok "--mode files blocks B-7 and passes clean README"
else
	no "--mode files check failed (rc=${rc})"
fi

# 4. PreToolUse hook mode: git push, git commit, commit flag-value parsing, overrides, non-eshu fail-open.
repo_push="${work}/repo-push"
init_repo "${repo_push}"
printf '\nSee B-12 snapshot.\n' >>"${repo_push}/README.md"
git -C "${repo_push}" add README.md

# 4a. git commit hook mode + flag value bypasses (-m "--dry-run", -m "-h", -m"add note").
for cmd in 'git commit -m "add note"' 'git commit -m "--dry-run"' 'git commit -m "-h"' 'git commit -m "--help"'; do
	pl="$(python3 -c 'import json,sys; print(json.dumps({"tool_name":"Bash","cwd":sys.argv[1],"session_id":"s1","tool_input":{"command":sys.argv[2]}}))' "${repo_push}" "${cmd}")"
	rc=0
	err="$(printf '%s' "${pl}" | bash "${HOOK}" 2>&1)" || rc=$?
	if [ "${rc}" -eq 2 ] && printf '%s' "${err}" | rg -q 'B-12'; then
		ok "hook blocks ${cmd} with staged B-12"
	else
		no "hook blocks ${cmd} (rc=${rc}, err=${err})"
	fi
done

# Attached -m"add note" must not set include_all and scan unstaged files.
git -C "${repo_push}" reset -q -- README.md
printf 'clean note\n' >"${repo_push}/clean.md"
git -C "${repo_push}" add clean.md
pl_attached="$(python3 -c 'import json,sys; print(json.dumps({"tool_name":"Bash","cwd":sys.argv[1],"tool_input":{"command":"git commit -m\"add note\""}}))' "${repo_push}")"
if printf '%s' "${pl_attached}" | bash "${HOOK}" >/dev/null 2>&1; then
	ok 'hook does not misread -m"add note" as -a'
else
	no 'hook does not misread -m"add note" as -a'
fi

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

if printf '%s' "${payload_push}" | KIT_PUBLIC_HYGIENE_OFF=1 bash "${HOOK}" >/dev/null 2>&1 &&
	printf '%s' "${payload_push}" | CLAUDE_HOOK_ALLOW=1 bash "${HOOK}" >/dev/null 2>&1; then
	ok "hook honors KIT_PUBLIC_HYGIENE_OFF=1 and CLAUDE_HOOK_ALLOW=1 overrides"
else
	no "hook honors overrides"
fi

# Non-eshu repo fails open unless KIT_PUBLIC_HYGIENE_FORCE=1.
repo_other="${work}/repo-other"
init_repo "${repo_other}" "https://github.com/example-org/unrelated.git"
printf '\nSee B-12 snapshot.\n' >>"${repo_other}/README.md"
git -C "${repo_other}" add README.md
git -C "${repo_other}" commit -q -m "add banned ref"
payload_other="$(python3 -c 'import json,sys; print(json.dumps({"tool_name":"Bash","cwd":sys.argv[1],"tool_input":{"command":"git push origin main"}}))' "${repo_other}")"
rc_force=0
printf '%s' "${payload_other}" | KIT_PUBLIC_HYGIENE_FORCE=1 bash "${HOOK}" >/dev/null 2>&1 || rc_force=$?
if printf '%s' "${payload_other}" | bash "${HOOK}" >/dev/null 2>&1 && [ "${rc_force}" -eq 2 ]; then
	ok "hook fails open outside eshu-hq/* repos and enforces with KIT_PUBLIC_HYGIENE_FORCE=1"
else
	no "hook non-eshu fail-open / force behavior (rc_force=${rc_force})"
fi

# 5. Functional wrapper tests for agy (JSON deny) and muse (exit 2).
agy_pl="$(python3 -c 'import json,sys; print(json.dumps({"cwd":sys.argv[1],"conversationId":"c1","toolCall":{"name":"run_command","args":{"CommandLine":"git push origin main"}}}))' "${repo_push}")"
agy_out="$(printf '%s' "${agy_pl}" | bash "${AGY_HOOK}" 2>/dev/null || true)"
if printf '%s' "${agy_out}" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d.get("decision")=="deny" and "B-12" in d.get("reason","")'; then
	ok "agy wrapper returns JSON decision deny on B-12 push"
else
	no "agy wrapper returns JSON decision deny (out=${agy_out})"
fi

muse_pl="$(python3 -c 'import json,sys; print(json.dumps({"tool_name":"bash","cwd":sys.argv[1],"tool_input":{"command":"git push origin main"}}))' "${repo_push}")"
rc_muse=0
muse_err="$(printf '%s' "${muse_pl}" | bash "${MUSE_HOOK}" 2>&1)" || rc_muse=$?
if [ "${rc_muse}" -eq 2 ] && printf '%s' "${muse_err}" | rg -q 'B-12'; then
	ok "muse wrapper exits 2 with B-12 finding on push"
else
	no "muse wrapper exits 2 (rc=${rc_muse}, err=${muse_err})"
fi

# 6. resolve_push_base warns when falling back to HEAD~1 (no origin/upstream ref).
repo_local="${work}/repo-local"
mkdir -p "${repo_local}"
git -C "${repo_local}" init -q -b main
git -C "${repo_local}" config user.email "test@example.com"
git -C "${repo_local}" config user.name "Test"
printf '# Demo\n' >"${repo_local}/README.md"
git -C "${repo_local}" add README.md && git -C "${repo_local}" commit -q -m "c1"
printf 'clean\n' >>"${repo_local}/README.md"
git -C "${repo_local}" add README.md && git -C "${repo_local}" commit -q -m "c2"
warn_out="$(python3 "${CHECKER}" --mode pre-push --repo-root "${repo_local}" 2>&1)"
if printf '%s' "${warn_out}" | rg -q 'WARN public-hygiene:.*HEAD~1'; then
	ok "pre-push warns on stderr when falling back to HEAD~1"
else
	no "pre-push warns on stderr when falling back to HEAD~1 (out=${warn_out})"
fi

printf '\npublic-hygiene: %s passed, %s failed\n' "${passed}" "${failed}"
[ "${failed}" -eq 0 ]
