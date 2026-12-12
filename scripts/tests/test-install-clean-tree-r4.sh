#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
# r4 regressions for #206: symlink-only regular files, recorded blob
# hashes for copied files, and pre-#206 kit-root recognition.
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
check() {
	local desc="$1"
	shift
	if "$@"; then ok "${desc}"; else no "${desc}"; fi
}
new_repo() {
	git init -q -b main "$1"
	git -C "$1" config user.email test@example.invalid
	git -C "$1" config user.name "Kit Test"
	git -C "$1" config commit.gpgsign false
	printf 'consumer\n' >"$1/README.md"
	cp "${kit}/VERSION" "$1/.agent-kit-version"
	git -C "$1" add -A
	git -C "$1" commit -qm initial
}
is_clean() { [ -z "$(git -C "$1" status --porcelain)" ]; }
is_visible() { ! git -C "$1" check-ignore -q "$2"; }
is_ignored() { git -C "$1" check-ignore -q "$2"; }
shows() { git -C "$1" status --porcelain --untracked-files=all | rg -q "$2"; }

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

# Finding 3d: in-place kit edit of a copied agent, then --skills.
cp -a "${kit}" "${work}/kit-inplace"
r="${work}/inplace-upgrade"
new_repo "${r}"
"${work}/kit-inplace/install.sh" --agents --repo "${r}" >/dev/null 2>&1
printf '\nin-place kit upgrade\n' >>"${work}/kit-inplace/agents/review-eshu.md"
"${work}/kit-inplace/install.sh" --skills --repo "${r}" >/dev/null 2>&1
check "in-place agent upgrade keeps copied agent ignored" is_ignored "${r}" .agents/agents/review-eshu.md
check "in-place agent upgrade partial reinstall stays clean" is_clean "${r}"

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

printf '\ninstall-clean-tree-r4: %s passed, %s failed\n' "${passed}" "${failed}"
[[ "${failed}" -eq 0 ]]
