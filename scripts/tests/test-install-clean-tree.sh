#!/usr/bin/env bash
# Regression for #206: a repo install must leave `git status --porcelain`
# empty. The installer materializes symlinks and copies across .agents/,
# .claude/, .codex/, .cursor/, .agy/, .opencode/, .muse/, and scripts/;
# a consumer whose tracked .gitignore misses any of those paths (eshu
# missed .agy/, .cursor/hooks/, scripts/cross-review.sh, and
# scripts/watch-pr.sh) then fails review-attest with "working tree is not
# clean". The installer therefore records the paths it installs in the
# repo's .git/info/exclude (shared by linked worktrees), never in the
# tracked .gitignore. .agent-kit-version is the one deliberate exception:
# it is the consumer's version pin of record and stays visible so it can
# be committed.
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

# A clean consumer repo: the version pin and a consumer-owned staleness
# checker are already tracked, exactly like the eshu repo that filed #206.
repo="${work}/repo"
git init -q -b main "${repo}"
git -C "${repo}" config user.email test@example.invalid
git -C "${repo}" config user.name "Kit Test"
git -C "${repo}" config commit.gpgsign false
printf 'consumer\n' >"${repo}/README.md"
cp "${kit}/VERSION" "${repo}/.agent-kit-version"
mkdir -p "${repo}/scripts"
printf '# CONSUMER-MARKER\n' >"${repo}/scripts/check-docs-stale.sh"
git -C "${repo}" add -A
git -C "${repo}" commit -qm initial

# Pre-existing exclude content is the operator's own; the installer must
# preserve it verbatim outside its managed block.
exclude="${repo}/$(git -C "${repo}" rev-parse --git-path info/exclude)"
printf 'operator-owned.log\n' >>"${exclude}"

[ -z "$(git -C "${repo}" status --porcelain)" ] &&
	ok "fixture repo starts clean" || no "fixture repo starts clean"

# The consumer wrapper sequence from eshu's install-eshu-agent-kit.sh.
"${kit}/install.sh" --repo "${repo}" --aliases "${kit}/templates/repo-overlay/eshu-aliases.tsv" >/dev/null 2>&1
"${kit}/install.sh" --agents --repo "${repo}" >/dev/null 2>&1
"${kit}/install.sh" --hooks --repo "${repo}" >/dev/null 2>&1
"${kit}/install.sh" --rules --repo "${repo}" >/dev/null 2>&1

status_after="$(git -C "${repo}" status --porcelain)"
if [ -z "${status_after}" ]; then
	ok "full repo install leaves git status clean"
else
	no "full repo install leaves git status clean"
	printf '%s\n' "${status_after}" >&2
fi
if [ ! -e "${repo}/.gitignore" ]; then
	ok "installer does not create or modify a tracked .gitignore"
else
	no "installer does not create or modify a tracked .gitignore"
fi
for path in .agy/agents .cursor/hooks scripts/cross-review.sh scripts/watch-pr.sh; do
	if git -C "${repo}" check-ignore -q "${path}"; then
		ok "installed ${path} is ignored"
	else
		no "installed ${path} is ignored"
	fi
done
if git -C "${repo}" check-ignore -q .agent-kit-version; then
	no ".agent-kit-version stays visible for committing"
else
	ok ".agent-kit-version stays visible for committing"
fi
rg -q '^operator-owned\.log$' "${exclude}" &&
	ok "pre-existing exclude lines are preserved" || no "pre-existing exclude lines are preserved"
[ "$(cat "${repo}/scripts/check-docs-stale.sh")" = "# CONSUMER-MARKER" ] &&
	ok "tracked consumer script is preserved" || no "tracked consumer script is preserved"

# Idempotent: a rerun keeps one managed block and a clean tree.
"${kit}/install.sh" --agents --hooks --repo "${repo}" >/dev/null 2>&1
blocks="$(rg -c '>>> eshu-agent-kit installed paths' "${exclude}" || true)"
if [ "${blocks}" = 1 ] && [ -z "$(git -C "${repo}" status --porcelain)" ]; then
	ok "rerun keeps one exclude block and a clean tree"
else
	no "rerun keeps one exclude block and a clean tree (blocks=${blocks})"
fi

# A linked worktree shares the common .git/info/exclude. Installing into
# it must also leave its own status clean, and must not dirty the main
# checkout.
linked="${work}/linked"
git -C "${repo}" worktree add -q "${linked}" HEAD >/dev/null 2>&1
"${kit}/install.sh" --repo "${linked}" --aliases "${kit}/templates/repo-overlay/eshu-aliases.tsv" >/dev/null 2>&1
"${kit}/install.sh" --agents --hooks --rules --repo "${linked}" >/dev/null 2>&1
linked_status="$(git -C "${linked}" status --porcelain)"
if [ -z "${linked_status}" ]; then
	ok "install into a linked worktree leaves its status clean"
else
	no "install into a linked worktree leaves its status clean"
	printf '%s\n' "${linked_status}" >&2
fi
[ -z "$(git -C "${repo}" status --porcelain)" ] &&
	ok "main checkout is still clean after the linked install" || no "main checkout is still clean after the linked install"

# A non-git target has no exclude file to write; the install must still
# succeed (the repo-install suites drive plain directories).
plain="${work}/plain"
if "${kit}/install.sh" --agents --repo "${plain}" >/dev/null 2>&1 && [ -L "${plain}/.agy/agents/review-eshu.md" ]; then
	ok "install into a non-git directory still succeeds"
else
	no "install into a non-git directory still succeeds"
fi

# Uninstalling everything removes the managed block but keeps the
# operator's own exclude lines.
"${kit}/install.sh" --uninstall --repo "${repo}" >/dev/null 2>&1
if ! rg -q 'eshu-agent-kit installed paths' "${exclude}" && rg -q '^operator-owned\.log$' "${exclude}"; then
	ok "uninstall removes the exclude block and keeps operator lines"
else
	no "uninstall removes the exclude block and keeps operator lines"
fi

printf '\ninstall-clean-tree: %s passed, %s failed\n' "${passed}" "${failed}"
[[ "${failed}" -eq 0 ]]
