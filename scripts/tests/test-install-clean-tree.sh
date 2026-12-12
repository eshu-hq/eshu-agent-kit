#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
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
# shellcheck source=scripts/tests/lib-install-clean-tree.sh
source "${kit}/scripts/tests/lib-install-clean-tree.sh"

# Sections are independent: each uses its own repos under ${work}.
full_install() {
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
	blocks="$(rg -c '^# eshu-agent-kit:start \.$' "${exclude}" || true)"
	if [ "${blocks}" = 1 ] && is_clean "${repo}"; then
		ok "rerun keeps one dot exclude block and a clean tree"
	else
		no "rerun keeps one dot exclude block and a clean tree (blocks=${blocks})"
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
}

skills_only() {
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
}

linked_first() {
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
}

alias_uninstall() {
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
}

prefixes() {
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
}

inherited_git_env() {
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
}

exclude_file() {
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
	blocks7="$(rg -c '^# eshu-agent-kit:start \.$' "${exclude7}" || true)"
	if [ "${concurrent_rc}" = 0 ] && [ "${blocks7}" = 1 ] && rg -q '^keep-me\.log$' "${exclude7}" && is_clean "${repo7}"; then
		ok "concurrent exclude writes keep operator lines and one block"
	else
		no "concurrent exclude writes keep operator lines and one block (blocks=${blocks7})"
	fi

	# A BEGIN marker with no END must abort without eating operator lines.
	cp "${exclude7}" "${work}/exclude7.bak"
	{
		printf '# eshu-agent-kit:start .\n'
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
}

hooks_and_parts() {
	# --- r2: hooks.json deep-equal, root/ key, union, parts, modified copy.
	repoH="${work}/repoH"
	new_repo "${repoH}"
	mkdir -p "${repoH}/.agents"
	printf '{"consumer":{"Stop":[{"type":"command","command":"echo eshu-agent-kit"}]}}\n' >"${repoH}/.agents/hooks.json"
	"${kit}/install.sh" --hooks --repo "${repoH}" >/dev/null 2>&1
	check "merged consumer+kit hooks.json stays visible" is_visible "${repoH}" .agents/hooks.json
	repoH2="${work}/repoH2"
	new_repo "${repoH2}"
	"${kit}/install.sh" --hooks --repo "${repoH2}" >/dev/null 2>&1
	check "kit-only hooks.json is ignored" is_ignored "${repoH2}" .agents/hooks.json

	repoR="${work}/repoR"
	new_repo "${repoR}"
	mkdir -p "${repoR}/root"
	"${kit}/install.sh" --agents --repo "${repoR}" >/dev/null 2>&1
	"${kit}/install.sh" --agents --repo "${repoR}/root" >/dev/null 2>&1
	check "repo-root install ignored beside root/ install" is_ignored "${repoR}" .agy/agents/review-eshu.md
	check "root/ subdir install is ignored" is_ignored "${repoR}" root/.agy/agents/review-eshu.md
	"${kit}/install.sh" --uninstall --repo "${repoR}/root" >/dev/null 2>&1
	check "uninstalling root/ keeps repo root ignored" is_ignored "${repoR}" .agy/agents/review-eshu.md

	repoU="${work}/repoU"
	new_repo "${repoU}"
	"${kit}/install.sh" --hooks --repo "${repoU}" >/dev/null 2>&1
	rm "${repoU}/scripts/watch-pr.sh"
	printf 'consumer replacement\n' >"${repoU}/scripts/watch-pr.sh"
	"${kit}/install.sh" --skills --repo "${repoU}" >/dev/null 2>&1
	check "reinstall does not keep hiding a consumer replacement" is_visible "${repoU}" scripts/watch-pr.sh

	repoS="${work}/repoS"
	new_repo "${repoS}"
	mkdir -p "${repoS}/scripts"
	cp "${kit}/scripts/watch-pr.sh" "${repoS}/scripts/watch-pr.sh"
	"${kit}/install.sh" --skills --repo "${repoS}" >/dev/null 2>&1
	check "--skills only does not hide byte-identical consumer copy" is_visible "${repoS}" scripts/watch-pr.sh

	repoM="${work}/repoM"
	new_repo "${repoM}"
	"${kit}/install.sh" --agents --repo "${repoM}" >/dev/null 2>&1
	printf 'user edit\n' >>"${repoM}/.agents/agents/review-eshu.md"
	"${kit}/install.sh" --skills --repo "${repoM}" >/dev/null 2>&1
	check "modified agent copy stays visible" is_visible "${repoM}" .agents/agents/review-eshu.md
	"${kit}/install.sh" --uninstall --repo "${repoM}" >/dev/null 2>&1
	check "modified agent copy visible after uninstall" is_visible "${repoM}" .agents/agents/review-eshu.md

	ln -s /etc/passwd "${work}/outside-link"
	if env -u KIT_DIR bash -c 'source "$1/scripts/lib/install-exclude.sh"; ! kit_exclude_owned "$2"' _ "${kit}" "${work}/outside-link"; then
		ok "standalone owned check with no KIT_DIR rejects outside link"
	else
		no "standalone owned check with no KIT_DIR rejects outside link"
	fi

	repoL="${work}/repoL"
	new_repo "${repoL}"
	excludeL="$(exclude_of "${repoL}")"
	rm "${excludeL}"
	ln -s exclude "${excludeL}"
	if "${kit}/install.sh" --agents --repo "${repoL}" >/dev/null 2>&1; then
		no "self-referencing exclude symlink fails closed"
	else
		ok "self-referencing exclude symlink fails closed"
	fi
}

separate_gitdir() {
	# --- r2: separate-git-dir, other-kit sibling, inside-lock, lock signals.
	sep_wt="${work}/sep-wt"
	git init -q --separate-git-dir "${work}/sep-gitdir" "${sep_wt}"
	git -C "${sep_wt}" config user.email test@example.invalid
	git -C "${sep_wt}" config user.name "Kit Test"
	git -C "${sep_wt}" config commit.gpgsign false
	printf 'consumer\n' >"${sep_wt}/README.md"
	cp "${kit}/VERSION" "${sep_wt}/.agent-kit-version"
	git -C "${sep_wt}" add -A && git -C "${sep_wt}" commit -qm initial
	sep_linked="${work}/sep-linked"
	git -C "${sep_wt}" worktree add -q "${sep_linked}" HEAD >/dev/null 2>&1
	"${kit}/install.sh" --agents --repo "${sep_wt}" >/dev/null 2>&1
	"${kit}/install.sh" --agents --repo "${sep_linked}" >/dev/null 2>&1
	"${kit}/install.sh" --uninstall --repo "${sep_linked}" >/dev/null 2>&1
	check "separate-git-dir main stays clean after linked uninstall" is_clean "${sep_wt}"

	cp -a "${kit}" "${work}/other-kit"
	repoO="${work}/repoO"
	new_repo "${repoO}"
	linkedO="${work}/linkedO"
	git -C "${repoO}" worktree add -q "${linkedO}" HEAD >/dev/null 2>&1
	"${work}/other-kit/install.sh" --agents --repo "${linkedO}" >/dev/null 2>&1
	"${kit}/install.sh" --agents --repo "${repoO}" >/dev/null 2>&1
	"${kit}/install.sh" --uninstall --repo "${repoO}" >/dev/null 2>&1
	check "sibling from another kit checkout stays clean" is_clean "${linkedO}"
	"${kit}/install.sh" --agents --repo "${sep_linked}" >/dev/null 2>&1
	rm "${sep_linked}/.agy/agents/review-eshu.md"
	printf 'consumer own\n' >"${sep_linked}/.agy/agents/review-eshu.md"
	"${kit}/install.sh" --skills --repo "${sep_linked}" >/dev/null 2>&1
	check "separate-git-dir consumer replacement in target stays visible" is_visible "${sep_linked}" .agy/agents/review-eshu.md
}

root_and_upgrade() {
	# --- r3: root/ both orders, kit upgrade, never-add, spaces, speed.
	repoR2="${work}/repoR2"
	new_repo "${repoR2}"
	mkdir -p "${repoR2}/root"
	"${kit}/install.sh" --agents --repo "${repoR2}/root" >/dev/null 2>&1
	"${kit}/install.sh" --agents --repo "${repoR2}" >/dev/null 2>&1
	check "root/ installed first stays ignored after repo-root install" is_ignored "${repoR2}" root/.agy/agents/review-eshu.md
	check "repo root ignored after root/-first install order" is_ignored "${repoR2}" .agy/agents/review-eshu.md
	"${kit}/install.sh" --uninstall --repo "${repoR2}" >/dev/null 2>&1
	check "uninstalling repo root keeps root/ ignored" is_ignored "${repoR2}" root/.agy/agents/review-eshu.md
	check "uninstalling repo root keeps root/ clean except pins" clean_except_pins "${repoR2}"
	cp -a "${kit}" "${work}/kitB"
	printf '\nupgraded kit change\n' >>"${work}/kitB/agents/review-eshu.md"
	printf ' ' >>"${work}/kitB/hooks/muse/hooks.json"
	repoUp="${work}/repoUp"
	new_repo "${repoUp}"
	"${kit}/install.sh" --agents --hooks --repo "${repoUp}" >/dev/null 2>&1
	check "pre-upgrade install is clean" is_clean "${repoUp}"
	"${work}/kitB/install.sh" --skills --repo "${repoUp}" >/dev/null 2>&1
	check "kit upgrade keeps copied agent ignored" is_ignored "${repoUp}" .agents/agents/review-eshu.md
	check "kit upgrade keeps preserved muse hooks.json ignored" is_ignored "${repoUp}" .muse/hooks.json
	check "kit upgrade --skills reinstall stays clean" is_clean "${repoUp}"
	repoC="${work}/repoC"
	new_repo "${repoC}"
	mkdir -p "${repoC}/scripts"
	cp "${kit}/scripts/watch-pr.sh" "${repoC}/scripts/watch-pr.sh"
	"${kit}/install.sh" --hooks --repo "${repoC}" >/dev/null 2>&1
	check "byte-identical regular file in symlink-only path stays visible" is_visible "${repoC}" scripts/watch-pr.sh
	repoUA="${work}/repoUA"
	new_repo "${repoUA}"
	"${kit}/install.sh" --agents --repo "${repoUA}" >/dev/null 2>&1
	mkdir -p "${repoUA}/scripts"
	cp "${kit}/scripts/watch-pr.sh" "${repoUA}/scripts/watch-pr.sh"
	check "never-excluded copy is visible before uninstall" is_visible "${repoUA}" scripts/watch-pr.sh
	"${kit}/install.sh" --uninstall --repo "${repoUA}" >/dev/null 2>&1
	check "uninstall never adds a never-excluded copy" is_visible "${repoUA}" scripts/watch-pr.sh
}

spaced_worktrees() {
	mkdir -p "${work}/sp"
	sp_main="${work}/sp/wt 2"
	new_repo "${sp_main}"
	sp_wt="${work}/sp/wt"
	git -C "${sp_main}" worktree add -q "${sp_wt}" HEAD >/dev/null 2>&1
	"${kit}/install.sh" --agents --repo "${sp_main}" >/dev/null 2>&1
	"${kit}/install.sh" --agents --repo "${sp_wt}" >/dev/null 2>&1
	"${kit}/install.sh" --uninstall --repo "${sp_main}" >/dev/null 2>&1
	check "worktree wt stays clean beside wt 2 after its uninstall" is_clean "${sp_wt}"
}

empty_uninstall() {
	repoE="${work}/repoE"
	new_repo "${repoE}"
	excludeE="$(exclude_of "${repoE}")"
	"${kit}/install.sh" --agents --repo "${repoE}" >/dev/null 2>&1
	rm -rf "${repoE}/.agy" "${repoE}/.agents" "${repoE}/.claude" "${repoE}/.codex" "${repoE}/.cursor" "${repoE}/.opencode"
	"${kit}/install.sh" --uninstall --repo "${repoE}" >/dev/null 2>&1
	if ! rg -q 'eshu-agent-kit:start' "${excludeE}"; then ok "uninstall with no remaining entries drops the block"; else no "uninstall with no remaining entries drops the block"; fi
}

lock_signals() {
	repoRace="${work}/repoRace"
	new_repo "${repoRace}"
	linkedRace="${work}/linkedRace"
	git -C "${repoRace}" worktree add -q "${linkedRace}" HEAD >/dev/null 2>&1
	"${kit}/install.sh" --agents --repo "${repoRace}" >/dev/null 2>&1
	"${kit}/install.sh" --agents --repo "${linkedRace}" >/dev/null 2>&1
	race_exclude="$(exclude_of "${repoRace}")"
	mkdir "${race_exclude}.kit-lock"
	KIT_DIR="${kit}" bash -c 'source "$1/scripts/lib/install-exclude.sh"; unexclude_installed_paths "$2"' _ "${kit}" "${repoRace}" >/dev/null 2>&1 &
	race_pid=$!
	sleep 2
	rm "${repoRace}/.agy/agents/review-eshu.md" "${linkedRace}/.agy/agents/review-eshu.md"
	rmdir "${race_exclude}.kit-lock"
	race_rc=0 && wait "${race_pid}" || race_rc=$?
	if [ "${race_rc}" = 0 ] && ! rg -q 'agy/agents/review-eshu\.md$' "${race_exclude}" && rg -q 'eshu-agent-kit:start' "${race_exclude}"; then
		ok "uninstall computes remaining inside the lock"
	else
		no "uninstall computes remaining inside the lock (rc=${race_rc})"
	fi

	repoLock="${work}/repoLock"
	new_repo "${repoLock}"
	"${kit}/install.sh" --agents --repo "${repoLock}" >/dev/null 2>&1
	lock_exclude="$(exclude_of "${repoLock}")"
	setsid bash -c 'source "$1/scripts/lib/install-exclude.sh"; kit_remaining_patterns() { sleep 10; }; KIT_DIR="$1" unexclude_installed_paths "$2"' _ "${kit}" "${repoLock}" >/dev/null 2>&1 &
	term_pid=$!
	lock_seen=0
	for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
		if [ -d "${lock_exclude}.kit-lock" ]; then
			lock_seen=1
			break
		fi
		sleep 0.3
	done
	check "TERM target lock exists before TERM is sent" test "${lock_seen}" = 1
	kill -TERM -"${term_pid}" 2>/dev/null || true
	wait "${term_pid}" 2>/dev/null || true
	for _ in 1 2 3 4 5 6 7 8 9 10; do
		[ ! -d "${lock_exclude}.kit-lock" ] && break
		sleep 0.3
	done
	check "TERM removes the exclude lock" test ! -d "${lock_exclude}.kit-lock"
	mkdir "${lock_exclude}.kit-lock"
	KIT_EXCLUDE_LOCK_TRIES=5 "${kit}/install.sh" --agents --repo "${repoLock}" >"${work}/lock.out" 2>&1 || true
	if rg -q 'exclude\.kit-lock' "${work}/lock.out" && rg -q 'rmdir' "${work}/lock.out"; then
		ok "stale lock error names lock and removal"
	else
		no "stale lock error names lock and removal"
	fi
	rmdir "${lock_exclude}.kit-lock"
}

sixteen_worktrees() {
	repo16="${work}/repo16"
	new_repo "${repo16}"
	"${kit}/install.sh" --agents --hooks --rules --repo "${repo16}" >/dev/null 2>&1
	for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
		git -C "${repo16}" worktree add -q "${work}/wt16-${i}" HEAD >/dev/null 2>&1
		for d in .agy .agents .claude .codex .cursor .opencode .muse; do cp -a "${repo16}/${d}" "${work}/wt16-${i}/${d}"; done
	done
	# Real production path: 16 parallel install.sh runs, one per worktree.
	start16="${SECONDS}"
	pids=()
	for t16 in "${repo16}" "${work}"/wt16-*; do
		"${kit}/install.sh" --skills --repo "${t16}" >/dev/null 2>&1 &
		pids+=($!)
	done
	conc16_rc=0
	for pid in "${pids[@]}"; do wait "${pid}" || conc16_rc=1; done
	for t16 in "${work}"/wt16-*; do is_clean "${t16}" || conc16_rc=1; done
	if [ "${conc16_rc}" = 0 ] && [ "${#pids[@]}" = 16 ] && is_clean "${repo16}"; then ok "16 parallel install.sh across 16 worktrees all exit 0 and stay clean ($((SECONDS - start16))s)"; else no "16 parallel install.sh across 16 worktrees all exit 0 and stay clean (rc=${conc16_rc} n=${#pids[@]} $((SECONDS - start16))s)"; fi
	s16_start="${SECONDS}"
	"${kit}/install.sh" --skills --repo "${repo16}" >/dev/null 2>&1 && s16_el=$((SECONDS - s16_start)) || s16_el=999
	if [ "${s16_el}" -lt 15 ]; then ok "single reinstall with 16 worktrees stays bounded (${s16_el}s < 15s)"; else no "single reinstall with 16 worktrees stays bounded (${s16_el}s >= 15s)"; fi
}

run_parallel full_install skills_only linked_first alias_uninstall prefixes inherited_git_env exclude_file hooks_and_parts separate_gitdir root_and_upgrade spaced_worktrees empty_uninstall
# Timed sleeps and the 15s reinstall bound need an otherwise idle machine.
lock_signals
sixteen_worktrees

finish install-clean-tree 75
