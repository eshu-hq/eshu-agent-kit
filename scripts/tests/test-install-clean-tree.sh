#!/usr/bin/env bash
# Regression for #206: a repo install must leave `git status --porcelain`
# empty. The installer records only exact kit-owned entries present on
# disk (never whole parent trees, so consumer files stay visible) in a
# per-prefix managed block in .git/info/exclude (shared by linked
# worktrees), never in the tracked .gitignore. .agent-kit-version stays
# visible so the pin can be committed.
set -euo pipefail

kit="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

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
check() { # <desc> <cmd...>
	local desc="$1"
	shift
	if "$@"; then
		ok "${desc}"
	else
		no "${desc}"
	fi
}
new_repo() { # <dir>
	git init -q -b main "$1"
	git -C "$1" config user.email test@example.invalid
	git -C "$1" config user.name "Kit Test"
	git -C "$1" config commit.gpgsign false
	printf 'consumer\n' >"$1/README.md"
	cp "${kit}/VERSION" "$1/.agent-kit-version"
	git -C "$1" add -A
	git -C "$1" commit -qm initial
}
exclude_of() { printf '%s/%s\n' "$1" "$(git -C "$1" rev-parse --git-path info/exclude)"; }
is_clean() { [ -z "$(git -C "$1" status --porcelain)" ]; }
clean_except_pins() {
	[ -z "$(git -C "$1" status --porcelain --untracked-files=all | rg -v 'agent-kit-version' || true)" ]
}
is_visible() { # <repo> <path> -- not ignored and listed by git status
	! git -C "$1" check-ignore -q "$2"
}
is_ignored() { git -C "$1" check-ignore -q "$2"; }

# --- Main fixture: full install, exact entries, consumer files visible.
repo="${work}/repo"
new_repo "${repo}"
mkdir -p "${repo}/scripts"
printf '# CONSUMER-MARKER\n' >"${repo}/scripts/check-docs-stale.sh"
git -C "${repo}" add -A
git -C "${repo}" commit -qm consumer-script
exclude="$(exclude_of "${repo}")"
printf 'operator-owned.log\n' >>"${exclude}"
check "fixture repo starts clean" is_clean "${repo}"

"${kit}/install.sh" --repo "${repo}" --aliases "${kit}/templates/repo-overlay/eshu-aliases.tsv" >/dev/null 2>&1
"${kit}/install.sh" --agents --repo "${repo}" >/dev/null 2>&1
"${kit}/install.sh" --hooks --repo "${repo}" >/dev/null 2>&1
"${kit}/install.sh" --rules --repo "${repo}" >/dev/null 2>&1

check "full repo install leaves git status clean" is_clean "${repo}"
check "installer does not create a tracked .gitignore" test ! -e "${repo}/.gitignore"
check "installed agent file is ignored" is_ignored "${repo}" .agy/agents/review-eshu.md
cursor_hook="$(basename "$(printf '%s\n' "${kit}"/hooks/cursor/*.sh | head -n 1)")"
check "installed cursor hook file is ignored" is_ignored "${repo}" ".cursor/hooks/${cursor_hook}"
check "installed scripts/cross-review.sh is ignored" is_ignored "${repo}" scripts/cross-review.sh
check "installed scripts/watch-pr.sh is ignored" is_ignored "${repo}" scripts/watch-pr.sh
check ".agent-kit-version stays visible" is_visible "${repo}" .agent-kit-version
check "pre-existing exclude lines are preserved" rg -q '^operator-owned\.log$' "${exclude}"
if [ "$(cat "${repo}/scripts/check-docs-stale.sh")" = "# CONSUMER-MARKER" ]; then
	ok "tracked consumer script is preserved"
else
	no "tracked consumer script is preserved"
fi
# Whole parent trees are never ignored.
if rg -q '^/\.claude/(skills|rules|hooks|agents)/$' "${exclude}"; then
	no "no whole-tree ignore patterns are written"
else
	ok "no whole-tree ignore patterns are written"
fi

# (a) Consumer-authored files under kit trees stay visible.
printf 'mine\n' >"${repo}/.claude/rules/my-rule.md"
mkdir -p "${repo}/.claude/skills/my-team-skill"
printf 'mine\n' >"${repo}/.claude/skills/my-team-skill/SKILL.md"
check "consumer rule stays visible after full install" is_visible "${repo}" .claude/rules/my-rule.md
check "consumer skill stays visible after full install" is_visible "${repo}" .claude/skills/my-team-skill/SKILL.md
if git -C "${repo}" status --porcelain --untracked-files=all | rg -q 'my-rule\.md'; then
	ok "consumer rule shows in git status"
else
	no "consumer rule shows in git status"
fi
rm -rf "${repo}/.claude/rules/my-rule.md" "${repo}/.claude/skills/my-team-skill"

"${kit}/install.sh" --agents --hooks --repo "${repo}" >/dev/null 2>&1
blocks="$(rg -c '^# eshu-agent-kit:start root$' "${exclude}" || true)"
if [ "${blocks}" = 1 ] && is_clean "${repo}"; then
	ok "rerun keeps one root exclude block and a clean tree"
else
	no "rerun keeps one root exclude block and a clean tree (blocks=${blocks})"
fi

# Linked worktree sharing the common exclude.
linked="${work}/linked"
git -C "${repo}" worktree add -q "${linked}" HEAD >/dev/null 2>&1
"${kit}/install.sh" --repo "${linked}" --aliases "${kit}/templates/repo-overlay/eshu-aliases.tsv" >/dev/null 2>&1
"${kit}/install.sh" --agents --hooks --rules --repo "${linked}" >/dev/null 2>&1
check "install into a linked worktree leaves its status clean" is_clean "${linked}"
check "main checkout is still clean after the linked install" is_clean "${repo}"

plain="${work}/plain"
if "${kit}/install.sh" --agents --repo "${plain}" >/dev/null 2>&1 && [ -L "${plain}/.agy/agents/review-eshu.md" ]; then
	ok "install into a non-git directory still succeeds"
else
	no "install into a non-git directory still succeeds"
fi

# Uninstalling the main checkout while the linked one stays installed
# must keep the linked checkout clean; uninstalling both drops the block.
"${kit}/install.sh" --uninstall --repo "${repo}" --force >/dev/null 2>&1
check "linked checkout stays clean after main uninstall" is_clean "${linked}"
"${kit}/install.sh" --uninstall --repo "${linked}" --force >/dev/null 2>&1
if ! rg -q 'eshu-agent-kit:start' "${exclude}" && rg -q '^operator-owned\.log$' "${exclude}"; then
	ok "uninstall of last worktree removes block, keeps operator lines"
else
	no "uninstall of last worktree removes block, keeps operator lines"
fi

# (b) --skills only must not hide hooks/rules-owned paths it never made.
repo2="${work}/repo2"
new_repo "${repo2}"
mkdir -p "${repo2}/scripts" "${repo2}/.claude/rules"
printf 'consumer watch\n' >"${repo2}/scripts/watch-pr.sh"
printf 'consumer rule\n' >"${repo2}/.claude/rules/my-rule.md"
"${kit}/install.sh" --skills --repo "${repo2}" >/dev/null 2>&1
check "--skills only does not hide scripts/watch-pr.sh" is_visible "${repo2}" scripts/watch-pr.sh
check "--skills only does not hide consumer rule" is_visible "${repo2}" .claude/rules/my-rule.md
check "--skills only does not hide .muse/hooks.json path" is_visible "${repo2}" .muse/hooks.json

# (c)+(d) Linked worktree installed first; uninstalling it keeps main clean.
repo3="${work}/repo3"
new_repo "${repo3}"
linked3="${work}/linked3"
git -C "${repo3}" worktree add -q "${linked3}" HEAD >/dev/null 2>&1
"${kit}/install.sh" --repo "${linked3}" >/dev/null 2>&1
"${kit}/install.sh" --agents --hooks --rules --repo "${linked3}" >/dev/null 2>&1
check "linked-first install leaves linked status clean" is_clean "${linked3}"
"${kit}/install.sh" --agents --hooks --rules --repo "${repo3}" >/dev/null 2>&1
"${kit}/install.sh" --repo "${repo3}" >/dev/null 2>&1
check "main install after linked leaves main clean" is_clean "${repo3}"
"${kit}/install.sh" --uninstall --repo "${linked3}" >/dev/null 2>&1
check "uninstalling linked keeps main 100% clean" is_clean "${repo3}"

# (e) Non-force uninstall keeps alias wrappers ignored.
repo4="${work}/repo4"
new_repo "${repo4}"
"${kit}/install.sh" --repo "${repo4}" --aliases "${kit}/templates/repo-overlay/eshu-aliases.tsv" >/dev/null 2>&1
"${kit}/install.sh" --uninstall --repo "${repo4}" >/dev/null 2>&1
wrapper_kept=0
for f in "${repo4}"/.claude/skills/*/.kit-alias; do
	if [ -f "${f}" ]; then
		wrapper_kept=1
	fi
done
untracked="$(git -C "${repo4}" status --porcelain --untracked-files=all | rg -c '^\?\?' || true)"
[ -n "${untracked}" ] || untracked=0
if [ "${wrapper_kept}" = 1 ] && [ "${untracked}" = 0 ]; then
	ok "non-force uninstall keeps remaining alias wrappers ignored"
else
	no "non-force uninstall keeps remaining alias wrappers ignored (kept=${wrapper_kept} untracked=${untracked})"
	git -C "${repo4}" status --porcelain >&2 || true
fi

# (f) Glob-metachar prefix and independent sibling prefix blocks.
repo5="${work}/repo5"
new_repo "${repo5}"
mkdir -p "${repo5}/apps/[id]" "${repo5}/a" "${repo5}/b"
"${kit}/install.sh" --agents --repo "${repo5}/apps/[id]" >/dev/null 2>&1
"${kit}/install.sh" --agents --repo "${repo5}/a" >/dev/null 2>&1
"${kit}/install.sh" --agents --repo "${repo5}/b" >/dev/null 2>&1
check "bracket prefix install is ignored" is_ignored "${repo5}" "apps/[id]/.agy/agents/review-eshu.md"
check "sibling a install is ignored" is_ignored "${repo5}" "a/.agy/agents/review-eshu.md"
check "sibling b install is ignored" is_ignored "${repo5}" "b/.agy/agents/review-eshu.md"
check "all prefix installs clean except version pins" clean_except_pins "${repo5}"
"${kit}/install.sh" --uninstall --repo "${repo5}/b" >/dev/null 2>&1
check "uninstalling b keeps a ignored" is_ignored "${repo5}" "a/.agy/agents/review-eshu.md"
check "uninstalling b keeps bracket prefix ignored" is_ignored "${repo5}" "apps/[id]/.agy/agents/review-eshu.md"
check "uninstalling b keeps a clean except pins" clean_except_pins "${repo5}"

# (g) Inherited GIT_DIR never misdirects exclude writes.
repo6="${work}/repo6"
other="${work}/other"
new_repo "${repo6}"
new_repo "${other}"
other_exclude="$(exclude_of "${other}")"
GIT_DIR="${other}/.git" GIT_WORK_TREE="${other}" GIT_COMMON_DIR="${other}/.git" \
	"${kit}/install.sh" --agents --repo "${repo6}" >/dev/null 2>&1
check "inherited GIT_DIR install still leaves target clean" is_clean "${repo6}"
if rg -q 'eshu-agent-kit:start' "${other_exclude}"; then
	no "inherited GIT_DIR does not write into the other repo"
else
	ok "inherited GIT_DIR does not write into the other repo"
fi

# (h) Concurrent exclude writes keep operator lines and one block, a
# symlinked exclude is followed, and write failures propagate.
repo7="${work}/repo7"
new_repo "${repo7}"
exclude7="$(exclude_of "${repo7}")"
printf 'keep-me.log\n' >>"${exclude7}"
"${kit}/install.sh" --agents --repo "${repo7}" >/dev/null 2>&1
pids=()
for _ in 1 2 3 4 5 6 7 8; do
	KIT_DIR="${kit}" bash -c 'source "$1/scripts/lib/install-exclude.sh"; exclude_installed_paths "$2"' _ "${kit}" "${repo7}" &
	pids+=($!)
done
concurrent_rc=0
for pid in "${pids[@]}"; do
	wait "${pid}" || concurrent_rc=1
done
blocks7="$(rg -c '^# eshu-agent-kit:start root$' "${exclude7}" || true)"
if [ "${concurrent_rc}" = 0 ] && [ "${blocks7}" = 1 ] && rg -q '^keep-me\.log$' "${exclude7}" && is_clean "${repo7}"; then
	ok "concurrent exclude writes keep operator lines and one block"
else
	no "concurrent exclude writes keep operator lines and one block (blocks=${blocks7})"
fi

# A BEGIN marker with no END must abort without eating operator lines.
cp "${exclude7}" "${work}/exclude7.bak"
{
	printf '# eshu-agent-kit:start root\n'
	printf 'after-marker.log\n'
} >>"${exclude7}"
if "${kit}/install.sh" --agents --repo "${repo7}" >/dev/null 2>&1; then
	no "malformed exclude block makes install fail"
else
	ok "malformed exclude block makes install fail"
fi
check "malformed block does not eat operator lines" rg -q '^after-marker\.log$' "${exclude7}"
cp "${work}/exclude7.bak" "${exclude7}"

# A read-only exclude file makes both install and uninstall fail loudly.
chmod 0444 "${exclude7}"
if "${kit}/install.sh" --agents --repo "${repo7}" >/dev/null 2>&1; then
	no "read-only exclude makes install fail"
else
	ok "read-only exclude makes install fail"
fi
if "${kit}/install.sh" --uninstall --repo "${repo7}" >/dev/null 2>&1; then
	no "read-only exclude makes uninstall fail"
else
	ok "read-only exclude makes uninstall fail"
fi
chmod 0644 "${exclude7}"

# A symlinked exclude file is written through, not replaced.
repo8="${work}/repo8"
new_repo "${repo8}"
exclude8="$(exclude_of "${repo8}")"
mv "${exclude8}" "${work}/real-exclude"
ln -s "${work}/real-exclude" "${exclude8}"
"${kit}/install.sh" --agents --repo "${repo8}" >/dev/null 2>&1
if [ -L "${exclude8}" ] && rg -q 'eshu-agent-kit:start' "${work}/real-exclude" && is_clean "${repo8}"; then
	ok "symlinked exclude is preserved and written through"
else
	no "symlinked exclude is preserved and written through"
fi

printf '\ninstall-clean-tree: %s passed, %s failed\n' "${passed}" "${failed}"
[[ "${failed}" -eq 0 ]]
