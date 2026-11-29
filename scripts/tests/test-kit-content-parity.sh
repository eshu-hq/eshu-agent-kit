#!/usr/bin/env bash
# Regression coverage for kit content parity with the eshu review regime.
#
# Guards two ported behaviors:
# 1. The fixed-awaiting-push transfer and the fix-every-red-GHA / reviewd-required
#    policy live in the kit review skills (no pre-existing/inherited-breakage
#    waiver for red GHA checks).
# 2. No skill links into docs/eshu: installed skills are symlinks, so a
#    relative ../../../docs/eshu link dangles outside the kit. Eshu values
#    for the generic [fill-in: ...] placeholders live in exactly one place,
#    templates/repo-overlay/eshu-adapter.md.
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
dangling=$(rg -l --no-heading '\]\(.*docs/eshu' -g '*.md' "${repo_root}/skills" 2>/dev/null || true)
if [ -z "${dangling}" ]; then
	ok "no skill links into docs/eshu"
else
	no "no skill links into docs/eshu (found in: ${dangling})"
fi

# 2. Every process-doc placeholder key resolves in the adapter.
# New placeholder key families must extend the frozen keys list below or the
# watcher-exception set in 2b; the 2b probe fails on any other new key.
keys=(
	"fill-in: merge rule"
	"fill-in: model bindings"
	"fill-in: orchestration model"
	"fill-in: orchestration, PR, and CI discipline"
	"fill-in: undecided-design escalation"
	"fill-in: verification details"
	"fill-in: timing proof rules"
	"fill-in: naming standard"
	"fill-in: restack rule"
	"fill-in: contract system"
	"fill-in: telemetry precedent"
	"fill-in: query engineering"
	"fill-in: release process"
	"fill-in: communication standard"
	"fill-in: issue capture hooks"
)
for key in "${keys[@]}"; do
	if rg -q --fixed-strings "${key}" "${SKILLS}" 2>/dev/null; then
		ok "placeholder used: ${key}"
	else
		no "placeholder used: ${key} (no skill references it)"
	fi
	if rg -q --fixed-strings "${key}" "${ADAPTER}" 2>/dev/null; then
		ok "adapter covers: ${key}"
	else
		no "adapter covers: ${key} (missing from eshu-adapter.md)"
	fi
done

# 2b. Every fill-in key family used in skills is known: either in the frozen
# list above (prefix match) or in this watcher-exception set (covered by the
# babysit-prs watcher-values section of eshu-adapter.md, not by key rows).
watcher_keys=(
	"fill-in: account login"
	"fill-in: owner/repo"
	"fill-in: ruleset-required"
	"fill-in: watcher command"
	"fill-in: conflict-recipe list path"
)
covered=1
while IFS= read -r used; do
	stem="${used%% — *}"
	known=0
	for key in "${keys[@]}" "${watcher_keys[@]}"; do
		case "${stem}" in "${key}"*) known=1 && break ;; esac
	done
	if [ "${known}" -eq 0 ]; then
		no "placeholder key covered: ${stem}"
		covered=0
	fi
done < <(rg -o --no-filename 'fill-in: [^]]*' -g '*.md' "${SKILLS}" 2>/dev/null | sort -u)
if [ "${covered}" -eq 1 ]; then
	ok "all skill placeholder keys covered by frozen list or watcher set"
fi

# 2c. Every kit-mirror source the adapter names exists on disk, so the
# Read from column always resolves to a file an agent can open.
while IFS= read -r mirror; do
	if [ -f "${repo_root}/${mirror}" ]; then
		ok "adapter source exists: ${mirror}"
	else
		no "adapter source exists: ${mirror}"
	fi
done < <(rg -o --no-filename 'docs/eshu/[^` )]*' "${ADAPTER}" 2>/dev/null | sort -u)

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
if rg -l --no-heading '\]\(.*docs/eshu' -g '*.md' "${work}/skills" 2>/dev/null | rg -q demo; then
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
