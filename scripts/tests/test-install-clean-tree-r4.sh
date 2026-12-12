#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
# r4 regressions for #206: symlink-only regular files, recorded blob
# hashes for copied files, and pre-#206 kit-root recognition.
set -euo pipefail
kit="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
# shellcheck source=scripts/tests/lib-install-clean-tree.sh
source "${kit}/scripts/tests/lib-install-clean-tree.sh"
shows() { git -C "$1" status --porcelain --untracked-files=all | rg -q "$2"; }

symlink_path_copy() {
	# Finding 2: a copied regular file at a symlink-only agent path is a
	# consumer replacement, even when it carries the Generated marker.
	r="${work}/symlink-copy"
	new_repo "${r}"
	"${kit}/install.sh" --agents --repo "${r}" >/dev/null 2>&1
	cp "${kit}/.claude/agents/review-eshu.md" "${work}/copy.md"
	printf '# consumer customization\n' >>"${work}/copy.md"
	rm "${r}/.claude/agents/review-eshu.md"
	cp "${work}/copy.md" "${r}/.claude/agents/review-eshu.md"
	"${kit}/install.sh" --skills --repo "${r}" >/dev/null 2>&1
	check "regular copy at symlink-only agent path stays visible" is_visible "${r}" .claude/agents/review-eshu.md
	check "regular copy shows in git status" shows "${r}" 'review-eshu\.md'
}

consumer_muse_hooks() {
	# Finding 3a: consumer-written .muse/hooks.json that matches the old
	# shape (exec of a .muse/hooks/*.sh wrapper) is never kit-owned.
	r="${work}/consumer-muse-hooks"
	new_repo "${r}"
	mkdir -p "${r}/.muse/hooks"
	cat >"${r}/.muse/hooks.json" <<'JSON'
{"hooks":{"Stop":[{"matcher":"","hooks":[{"type":"command","command":"r=$(git rev-parse --show-toplevel 2>/dev/null) || exit 0; exec \"$r/.muse/hooks/my-guard.sh\""}]}]}}
JSON
	"${kit}/install.sh" --hooks --repo "${r}" >/dev/null 2>&1
	check "consumer muse hooks.json stays visible after --hooks" is_visible "${r}" .muse/hooks.json
	"${kit}/install.sh" --uninstall --repo "${r}" >/dev/null 2>&1
	check "consumer muse hooks.json stays visible after uninstall" is_visible "${r}" .muse/hooks.json
	check "consumer muse hooks.json survives uninstall" test -f "${r}/.muse/hooks.json"
}

edited_muse_hooks() {
	# Finding 3b: a user-edited kit muse hooks.json becomes visible.
	r="${work}/edited-muse-hooks"
	new_repo "${r}"
	"${kit}/install.sh" --hooks --repo "${r}" >/dev/null 2>&1
	check "kit muse hooks.json is ignored before edit" is_ignored "${r}" .muse/hooks.json
	cat >"${r}/.muse/hooks.json" <<'JSON'
{"hooks":{"Stop":[{"matcher":"","hooks":[{"type":"command","command":"r=$(git rev-parse --show-toplevel 2>/dev/null) || exit 0; exec \"$r/.muse/hooks/goal-continue.sh\""}]}]}}
JSON
	"${kit}/install.sh" --skills --repo "${r}" >/dev/null 2>&1
	check "edited muse hooks.json becomes visible after reinstall" is_visible "${r}" .muse/hooks.json
}

agy_template_upgrade() {
	# Finding 3c: partial upgrade from a second kit checkout whose agy
	# template changed keeps the previously generated file clean.
	cp -a "${kit}" "${work}/kit-agy"
	sed -i 's/"timeout": 10/"timeout": 11/g' "${work}/kit-agy/hooks/agy/hooks.json"
	r="${work}/agy-upgrade"
	new_repo "${r}"
	"${kit}/install.sh" --hooks --repo "${r}" >/dev/null 2>&1
	"${work}/kit-agy/install.sh" --skills --repo "${r}" >/dev/null 2>&1
	check "agy template upgrade keeps .agents/hooks.json ignored" is_ignored "${r}" .agents/hooks.json
	check "agy template upgrade partial reinstall stays clean" is_clean "${r}"
}

inplace_agent_upgrade() {
	# Finding 3d: in-place kit edit of a copied agent, then --skills.
	cp -a "${kit}" "${work}/kit-inplace"
	r="${work}/inplace-upgrade"
	new_repo "${r}"
	"${work}/kit-inplace/install.sh" --agents --repo "${r}" >/dev/null 2>&1
	printf '\nin-place kit upgrade\n' >>"${work}/kit-inplace/agents/review-eshu.md"
	"${work}/kit-inplace/install.sh" --skills --repo "${r}" >/dev/null 2>&1
	check "in-place agent upgrade keeps copied agent ignored" is_ignored "${r}" .agents/agents/review-eshu.md
	check "in-place agent upgrade partial reinstall stays clean" is_clean "${r}"
}

pre206_sibling() {
	# Finding 4: a sibling linked into a pre-#206 kit checkout (no
	# install-exclude.sh) stays clean when the main checkout uninstalls.
	cp -a "${kit}" "${work}/kit-old"
	rm -f "${work}/kit-old/scripts/lib/install-exclude.sh" "${work}/kit-old/scripts/lib/install-exclude-scan.sh"
	r="${work}/old-kit-main"
	new_repo "${r}"
	linked="${work}/old-kit-linked"
	git -C "${r}" worktree add -q "${linked}" HEAD >/dev/null 2>&1
	"${kit}/install.sh" --agents --repo "${linked}" >/dev/null 2>&1
	for f in "${linked}"/.agy/agents/*; do
		ln -sfn "${work}/kit-old/.agy/agents/$(basename "${f}")" "${f}"
	done
	"${kit}/install.sh" --agents --repo "${r}" >/dev/null 2>&1
	"${kit}/install.sh" --uninstall --repo "${r}" >/dev/null 2>&1
	check "sibling in pre-206 kit stays clean after main uninstall" is_clean "${linked}"
}

mixed_version_blobs() {
	# --- r5: mixed-version sibling blobs and relative kit_blob_owned.
	# Finding 2: one worktree holds v1 of a copied agent, the other v2.
	# Reinstalling in the v2 worktree must keep both recorded blob hashes,
	# so the v1 copy still proves kit-owned and stays hidden.
	cp -a "${kit}" "${work}/kit-mix-v1"
	printf '\nmixed version v1\n' >>"${work}/kit-mix-v1/agents/review-eshu.md"
	r="${work}/mix-main"
	new_repo "${r}"
	linked="${work}/mix-linked"
	git -C "${r}" worktree add -q "${linked}" HEAD >/dev/null 2>&1
	"${work}/kit-mix-v1/install.sh" --agents --repo "${linked}" >/dev/null 2>&1
	"${kit}/install.sh" --agents --repo "${r}" >/dev/null 2>&1
	excl="${r}/$(git -C "${r}" rev-parse --git-path info/exclude)"
	oid1="$(git hash-object --no-filters --stdin <"${linked}/.agents/agents/review-eshu.md")"
	oid2="$(git hash-object --no-filters --stdin <"${r}/.agents/agents/review-eshu.md")"
	if [ "${oid1}" != "${oid2}" ]; then ok "mixed-version copies have distinct blob hashes"; else no "mixed-version copies have distinct blob hashes"; fi
	check "v2 reinstall keeps sibling v1 blob hash" rg -q -F "# eshu-agent-kit:blob ${oid1} /.agents/agents/review-eshu.md" "${excl}"
	check "v2 reinstall keeps own v2 blob hash" rg -q -F "# eshu-agent-kit:blob ${oid2} /.agents/agents/review-eshu.md" "${excl}"
	"${kit}/install.sh" --skills --repo "${r}" >/dev/null 2>&1
	check "mixed-version sibling v1 copy stays hidden" is_ignored "${linked}" .agents/agents/review-eshu.md
	check "mixed-version sibling worktree stays clean" is_clean "${linked}"
	check "sibling v1 blob survives partial reinstall" rg -q -F "# eshu-agent-kit:blob ${oid1} /.agents/agents/review-eshu.md" "${excl}"

	# Finding 3: kit_blob_owned must accept a relative path; -C would
	# move cwd before resolving it, while hashing stdin does not.
	printf '%s /.agents/agents/review-eshu.md\n' "${oid1}" >"${work}/blobs.txt"
	rel_ok=0
	(cd "${linked}" && KIT_DIR="${kit}" KIT_BLOBS_FILE="${work}/blobs.txt" KIT_BLOBS_PREFIX='' bash -c 'source "$1/scripts/lib/install-exclude.sh"; kit_blob_owned .agents/agents/review-eshu.md .agents/agents/review-eshu.md' _ "${kit}") && rel_ok=1
	check "kit_blob_owned accepts a relative path" test "${rel_ok}" = 1
}

upgrade_uninstall() {
	# --- r5b: uninstall after an in-place kit upgrade removes copies the
	# recorded blob hashes still prove kit-owned (no hidden orphans).
	cp -a "${kit}" "${work}/kit-upg"
	r="${work}/upgrade-uninstall"
	new_repo "${r}"
	"${work}/kit-upg/install.sh" --agents --repo "${r}" >/dev/null 2>&1
	"${work}/kit-upg/install.sh" --hooks --repo "${r}" >/dev/null 2>&1
	printf '\nkit v2 agent\n' >>"${work}/kit-upg/agents/review-eshu.md"
	printf ' \n' >>"${work}/kit-upg/hooks/muse/hooks.json"
	printf 'v2\n' >>"${work}/kit-upg/VERSION"
	"${work}/kit-upg/install.sh" --uninstall --repo "${r}" >/dev/null 2>&1
	check "upgrade uninstall removes copied agent (no orphan)" test ! -e "${r}/.agents/agents/review-eshu.md"
	check "upgrade uninstall removes muse hooks.json (no orphan)" test ! -e "${r}/.muse/hooks.json"
	check "upgrade uninstall leaves git status clean" is_clean "${r}"
}

upgrade_uninstall_edited() {
	# A genuinely user-edited copy matches neither kit nor recorded blob,
	# so uninstall still preserves it, and the exclude rewrite unhides it.
	cp -a "${kit}" "${work}/kit-upg2"
	r="${work}/upgrade-uninstall-edited"
	new_repo "${r}"
	"${work}/kit-upg2/install.sh" --agents --repo "${r}" >/dev/null 2>&1
	"${work}/kit-upg2/install.sh" --hooks --repo "${r}" >/dev/null 2>&1
	printf '\ngenuine user edit\n' >>"${r}/.agents/agents/review-eshu.md"
	printf '\nkit v2 agent\n' >>"${work}/kit-upg2/agents/review-eshu.md"
	printf 'v2\n' >>"${work}/kit-upg2/VERSION"
	"${work}/kit-upg2/install.sh" --uninstall --repo "${r}" >/dev/null 2>&1
	check "user-edited copy is preserved by uninstall" test -f "${r}/.agents/agents/review-eshu.md"
	check "user-edited copy is visible after uninstall" is_visible "${r}" .agents/agents/review-eshu.md
}

consumer_kit_shape() {
	# --- r5c: install.sh + agents/roles.json alone do not make a consumer
	# repo a kit root (agents/agent-roles.py is also required), so its own
	# .claude/agents symlink into agents/ stays visible.
	r="${work}/consumer-kit-shape"
	new_repo "${r}"
	mkdir -p "${r}/agents" "${r}/.claude/agents"
	printf '#!/bin/sh\n' >"${r}/install.sh"
	printf '{}\n' >"${r}/agents/roles.json"
	printf '# mine\n' >"${r}/agents/mine.md"
	git -C "${r}" add -A
	git -C "${r}" commit -qm consumer-shape
	ln -s ../../agents/mine.md "${r}/.claude/agents/mine.md"
	"${kit}/install.sh" --agents --repo "${r}" >/dev/null 2>&1
	check "consumer agents symlink is not hidden" is_visible "${r}" .claude/agents/mine.md
	check "consumer agents symlink shows in git status" shows "${r}" 'mine\.md'
}

agy_upgrade_uninstall() {
	# --- r6: agy in-place upgrade + --uninstall --repo must not leave a
	# hidden orphan .agents/hooks.json. The current kit template no longer
	# deep-equals the installed kit-only document, so the JSON remover
	# reports KEPT; the recorded blob hash (recorded only for kit-only
	# documents) still proves ownership, so uninstall removes the file.
	cp -a "${kit}" "${work}/kit-agy-upg"
	r="${work}/agy-upgrade-uninstall"
	new_repo "${r}"
	"${work}/kit-agy-upg/install.sh" --hooks --repo "${r}" >/dev/null 2>&1
	check "agy upgrade: kit-only hooks.json ignored before upgrade" is_ignored "${r}" .agents/hooks.json
	sed -i 's/"timeout": 10/"timeout": 11/g' "${work}/kit-agy-upg/hooks/agy/hooks.json"
	printf 'v2\n' >>"${work}/kit-agy-upg/VERSION"
	"${work}/kit-agy-upg/install.sh" --uninstall --repo "${r}" >/dev/null 2>&1
	check "agy upgrade uninstall removes hooks.json (no orphan)" test ! -e "${r}/.agents/hooks.json"
	check "agy upgrade uninstall leaves path unhidden" is_visible "${r}" .agents/hooks.json
	check "agy upgrade uninstall leaves git status clean" is_clean "${r}"
}

agy_merged_uninstall() {
	# A merged consumer+kit hooks.json never gets a recorded blob, so the
	# same upgrade + uninstall must keep the whole file, visible.
	cp -a "${kit}" "${work}/kit-agy-merged"
	r="${work}/agy-merged-uninstall"
	new_repo "${r}"
	mkdir -p "${r}/.agents"
	printf '{"consumer":{"Stop":[{"type":"command","command":"echo mine"}]}}\n' >"${r}/.agents/hooks.json"
	"${work}/kit-agy-merged/install.sh" --hooks --repo "${r}" >/dev/null 2>&1
	sed -i 's/"timeout": 10/"timeout": 11/g' "${work}/kit-agy-merged/hooks/agy/hooks.json"
	"${work}/kit-agy-merged/install.sh" --uninstall --repo "${r}" >/dev/null 2>&1
	check "merged hooks.json is preserved by upgrade uninstall" test -f "${r}/.agents/hooks.json"
	check "merged hooks.json stays visible after upgrade uninstall" is_visible "${r}" .agents/hooks.json
	check "merged hooks.json keeps consumer key" rg -q 'consumer' "${r}/.agents/hooks.json"
}

agy_edited_uninstall() {
	# A user-edited kit-only copy matches neither the new template nor
	# its recorded blob, so upgrade uninstall preserves it, visible.
	cp -a "${kit}" "${work}/kit-agy-edit"
	r="${work}/agy-edited-uninstall"
	new_repo "${r}"
	"${work}/kit-agy-edit/install.sh" --hooks --repo "${r}" >/dev/null 2>&1
	sed -i 's/"timeout": 10/"timeout": 99/g' "${r}/.agents/hooks.json"
	sed -i 's/"timeout": 10/"timeout": 11/g' "${work}/kit-agy-edit/hooks/agy/hooks.json"
	"${work}/kit-agy-edit/install.sh" --uninstall --repo "${r}" >/dev/null 2>&1
	check "user-edited agy hooks.json is preserved by uninstall" test -f "${r}/.agents/hooks.json"
	check "user-edited agy hooks.json is visible after uninstall" is_visible "${r}" .agents/hooks.json
}

nopython_uninstall() {
	# Without python3 the JSON remover cannot run; a kit-only file whose
	# recorded blob still matches must still be removed, not hidden.
	cp -a "${kit}" "${work}/kit-agy-nopy"
	r="${work}/agy-nopython-uninstall"
	new_repo "${r}"
	"${work}/kit-agy-nopy/install.sh" --hooks --repo "${r}" >/dev/null 2>&1
	printf 'v2\n' >>"${work}/kit-agy-nopy/VERSION"
	mkdir -p "${work}/nopybin"
	for t in bash sh git env cat rm mkdir rmdir mktemp awk grep sort chmod mv stat cmp readlink sleep basename dirname ln cp head tail paste sed rg; do
		p="$(command -v "${t}" 2>/dev/null)" && ln -sf "${p}" "${work}/nopybin/${t}"
	done
	PATH="${work}/nopybin" "${work}/kit-agy-nopy/install.sh" --uninstall --repo "${r}" >"${work}/nopy.out" 2>&1 || true
	check "no-python3 uninstall removes kit-only hooks.json" test ! -e "${r}/.agents/hooks.json"
	check "no-python3 uninstall leaves git status clean" is_clean "${r}"
}

hook_key_mismatch() {
	# KIT_HOOK_KEY mismatch on uninstall: Python returns NONE because the
	# default key is absent, so repo scope falls back to the recorded blob
	# and removes the kit-only file instead of leaving a hidden orphan.
	r="${work}/agy-hook-key-mismatch"
	new_repo "${r}"
	git -C "${r}" rm -q .agent-kit-version && git -C "${r}" commit -qm drop-ver
	KIT_HOOK_KEY=custom "${kit}/install.sh" --hooks --repo "${r}" >/dev/null 2>&1
	"${kit}/install.sh" --uninstall --repo "${r}" >/dev/null 2>&1
	check "KIT_HOOK_KEY mismatch uninstall removes kit-only hooks.json" test ! -e "${r}/.agents/hooks.json"
	check "KIT_HOOK_KEY mismatch uninstall leaves path unhidden" is_visible "${r}" .agents/hooks.json
	check "KIT_HOOK_KEY mismatch uninstall leaves git status clean" is_clean "${r}"
}

path_helpers() {
	# The install scan calls kit_base/kit_parent once or more per entry, so
	# they avoid forking; they must still agree with basename/dirname.
	# shellcheck source=scripts/lib/install-path.sh
	if source "${kit}/scripts/lib/install-path.sh" 2>/dev/null; then
		path_rc=0
		for p in a a/b a/b/c /a /a/b / // a/ a//b /a/b/ a/b// /// /a/ . .. ./a ../a ../../agents/mine.md 'w t/x y' 'apps/[id]/*' ''; do
			kit_base "${p}"
			[ "${KIT_BASE}" = "$(basename "${p}")" ] || path_rc=1
			kit_parent "${p}"
			[ "${KIT_PARENT}" = "$(dirname "${p}")" ] || path_rc=1
		done
		check "forkless path helpers match basename and dirname" test "${path_rc}" = 0
	else
		no "forkless path helpers match basename and dirname"
	fi
}

pattern_escaping() {
	# Only patterns with metacharacters pay for the escaping subshell.
	# shellcheck source=scripts/lib/install-exclude.sh
	source "${kit}/scripts/lib/install-exclude.sh"
	printf '%s\n' plain 'b[1]' 'c*' 'd?' 'e\f' 'g]' | kit_exclude_patterns 'p/' >"${work}/patterns"
	printf '%s\n' /p/plain '/p/b\[1\]' '/p/c\*' '/p/d\?' '/p/e\\f' '/p/g\]' >"${work}/patterns.want"
	check "exclude patterns escape every metacharacter" cmp -s "${work}/patterns" "${work}/patterns.want"
}

run_parallel symlink_path_copy consumer_muse_hooks edited_muse_hooks agy_template_upgrade \
	inplace_agent_upgrade pre206_sibling mixed_version_blobs upgrade_uninstall \
	upgrade_uninstall_edited consumer_kit_shape agy_upgrade_uninstall agy_merged_uninstall \
	agy_edited_uninstall nopython_uninstall hook_key_mismatch path_helpers \
	pattern_escaping

finish install-clean-tree-r4 42
