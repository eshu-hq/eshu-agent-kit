#!/usr/bin/env bash
# Regression coverage for kit content parity with the eshu review regime.
#
# Guards two ported behaviors:
# 1. The fixed-awaiting-push transfer and the fix-every-red-GHA / reviewd-required
#    policy live in the kit review skills (no pre-existing/inherited-breakage
#    waiver for red GHA checks).
# 2. No skill links into docs/eshu: installed skills are symlinks, so a
#    relative ../../../docs/eshu link dangles outside the kit. Skills under
#    skills/eshu/ name real Eshu process docs and kit mirrors directly, with
#    zero unresolved [fill-in: ...] placeholders under skills/, docs/, rules/,
#    or templates/.
set -uo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SKILLS="${repo_root}/skills/eshu"
ADAPTER="${repo_root}/templates/repo-overlay/eshu-adapter.md"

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

# 1. No relative link into docs/eshu survives under skills/.
dangling=$(rg -l --no-heading '\]\([^)]*docs/eshu' -g '*.md' "${repo_root}/skills" 2>/dev/null || true)
if [ -z "${dangling}" ]; then
	ok "no skill links into docs/eshu"
else
	no "no skill links into docs/eshu (found in: ${dangling})"
fi

# 2. Zero unresolved [fill-in: ...] placeholders remain under skills/, docs/,
# rules/, or templates/.
unresolved=$(rg -l --no-heading '\[fill-in:' -g '*.md' \
	"${repo_root}/skills" "${repo_root}/docs" "${repo_root}/rules" "${repo_root}/templates" 2>/dev/null || true)
if [ -z "${unresolved}" ]; then
	ok "zero unresolved fill-in placeholders under skills/, docs/, rules/, templates/"
else
	no "zero unresolved fill-in placeholders (found in: ${unresolved})"
fi

# 2b. Every process-doc mirror named in eshu-adapter.md exists on disk, and
# every non-README mirror is referenced from skills/eshu/.
while IFS= read -r mirror; do
	if [ -f "${repo_root}/${mirror}" ]; then
		ok "adapter source exists: ${mirror}"
	else
		no "adapter source exists: ${mirror}"
	fi
	if [ "${mirror}" != "docs/eshu/README.md" ]; then
		if rg -q --fixed-strings "${mirror}" "${SKILLS}" 2>/dev/null; then
			ok "skill references mirror: ${mirror}"
		else
			no "skill references mirror: ${mirror} (unreferenced from skills/eshu/)"
		fi
	fi
done < <(rg -o --no-filename 'docs/eshu/[^` )]*\.md' "${ADAPTER}" 2>/dev/null | sort -u)

# 2c. Reverse direction: every docs/eshu/*.md reference in skills/eshu/ exists
# on disk so typos or references to deleted mirrors cannot slip past parity.
while IFS= read -r mirror; do
	if [ -f "${repo_root}/${mirror}" ]; then
		ok "skill mirror reference exists: ${mirror}"
	else
		no "skill mirror reference exists: ${mirror} (missing on disk)"
	fi
done < <(rg -o --no-filename 'docs/eshu/[^` ),;:"'"'"']+\.md' "${SKILLS}" 2>/dev/null | sort -u)

# 3. Fixed-awaiting-push transfer disposition is ported.
REVIEW="${SKILLS}/code-review/SKILL.md"
REBASE_WAIVER="${SKILLS}/code-review/references/rebase-waiver.md"
MERGEBAR="${SKILLS}/code-review/references/merge-bar.md"
VERDICT="${SKILLS}/code-review/references/verdict.md"
REBASE="${SKILLS}/session-lifecycle/references/rebase-verify.md"
if rg -q --fixed-strings "### Fixed-awaiting-push transfer across a content-identical rebase" "${REVIEW}" 2>/dev/null; then
	ok "transfer section present in code-review SKILL"
else
	no "transfer section present in code-review SKILL"
fi
for probe in \
	"${REVIEW}|unless the [fixed-awaiting-push transfer](#fixed-awaiting-push-transfer-across-a-content-identical-rebase) holds" \
	"${REBASE_WAIVER}|git diff <base>..HEAD | git patch-id --stable" \
	"${REBASE_WAIVER}|the same commit count on both sides" \
	"${REBASE_WAIVER}|comm -12 <(git diff --name-only <new-base>..HEAD" \
	"${REBASE_WAIVER}|fixed-awaiting-push transfer above, never as a zero count" \
	"${REBASE_WAIVER}|never as a zero count" \
	"${REBASE_WAIVER}|When the floor runs on a rebase, the waiver note, the fixed-awaiting-push" \
	"${REBASE_WAIVER}|transfer note, and the scoped rebase verdict state its exit, so it runs first:" \
	"${REBASE_WAIVER}|A waiver or transfer receipt proves only that the note and the inputs did" \
	"${REVIEW}|every failing GHA check before merge" \
	"${MERGEBAR}|the fixed-awaiting-push" \
	"${VERDICT}|A row 2 rebase takes the fixed-awaiting-push transfer note only" \
	"${REBASE}|the fixed-awaiting-push transfer note (row 2,"; do
	path="${probe%%|*}"
	need="${probe#*|}"
	if rg -q --fixed-strings "${need}" "${path}" 2>/dev/null; then
		ok "ported disposition text: $(basename "${path}"): ${need:0:60}"
	else
		no "ported disposition text: $(basename "${path}"): ${need:0:60}"
	fi
done

# 3b. Red-GHA escape hatches stay gone from review/drive/rebase skills.
DRIVER="${SKILLS}/issue-driver/SKILL.md"
MONITORING="${SKILLS}/issue-driver/references/monitoring.md"
for ban in \
	"${REVIEW}|inherited-breakage" \
	"${DRIVER}|prove[[:space:]]+pre-existing[[:space:]]+on[[:space:]]+bare[[:space:]]+base" \
	"${REBASE}|Do[[:space:]]+not[[:space:]]+fix[[:space:]]+it[[:space:]]+in[[:space:]]+this[[:space:]]+branch" \
	"${MONITORING}|not[[:space:]]+named[[:space:]]+with[[:space:]]+\`--dispositioned"; do
	path="${ban%%|*}"
	forbid="${ban#*|}"
	if rg -qU "${forbid}" "${path}" 2>/dev/null; then
		no "red-GHA waiver absent: $(basename "${path}") still matches '${forbid}'"
	else
		ok "red-GHA waiver absent: $(basename "${path}"): ${forbid:0:50}"
	fi
done

# 4. RED check: the link scan flags a synthetic docs/eshu link.
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
mkdir -p "${work}/skills/eshu/demo"
printf '# Demo\n\nSee [doc](../../../docs/eshu/agent-guide.md).\n' >"${work}/skills/eshu/demo/SKILL.md"
if rg -l --no-heading '\]\([^)]*docs/eshu' -g '*.md' "${work}/skills" 2>/dev/null | rg -q demo; then
	ok "link scan flags a synthetic docs/eshu link (RED)"
else
	no "link scan flags a synthetic docs/eshu link (RED)"
fi

# 5. Per-session goal and resume-note files are ignored in this checkout,
# so a hook run with the kit as cwd never stages a failure note.
if git -C "${repo_root}" check-ignore -q '.claude/active-goal.deadbeef.resume' 2>/dev/null &&
	git -C "${repo_root}" check-ignore -q '.claude/active-goal.deadbeef' 2>/dev/null; then
	ok "goal and resume-note files are git-ignored"
else
	no "goal and resume-note files are git-ignored"
fi

printf '\nkit-content-parity: %s passed, %s failed\n' "${passed}" "${failed}"
[[ "${failed}" -eq 0 ]]
