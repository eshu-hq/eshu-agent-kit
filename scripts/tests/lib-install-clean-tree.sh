# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
# Shared by test-install-clean-tree.sh and its -r4 suite. The caller sets
# kit (repo root) and work (scratch dir) before using these.
# shellcheck shell=bash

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
	cp "${kit:?}/VERSION" "$1/.agent-kit-version"
	git -C "$1" add -A
	git -C "$1" commit -qm initial
}
is_clean() { [ -z "$(git -C "$1" status --porcelain)" ]; }
is_visible() { # <repo> <path> -- not ignored and listed by git status
	! git -C "$1" check-ignore -q "$2"
}
is_ignored() { git -C "$1" check-ignore -q "$2"; }
exclude_of() { printf '%s/%s\n' "$1" "$(git -C "$1" rev-parse --git-path info/exclude)"; }
clean_except_pins() {
	[ -z "$(git -C "$1" status --porcelain --untracked-files=all | rg -v 'agent-kit-version' || true)" ]
}

# run_parallel <section...> -- run independent section functions at once.
# Each must use only its own paths under ${work}. Output is replayed in
# argument order and counted here; a section that dies early is a failure.
run_parallel() {
	local section line i=0 pids=()
	for section in "$@"; do
		("${section}") >"${work:?}/${section}.out" 2>&1 &
		pids+=($!)
	done
	for section in "$@"; do
		wait "${pids[i]}" || no "section ${section} exited early"
		i=$((i + 1))
		while IFS= read -r line || [ -n "${line}" ]; do
			printf '%s\n' "${line}"
			case "${line}" in
			'ok - '*) passed=$((passed + 1)) ;;
			'not ok - '*) failed=$((failed + 1)) ;;
			esac
		done <"${work}/${section}.out"
	done
}

# finish <suite> <expected> -- report, and fail when an assertion failed
# or fewer than <expected> ran (a section that silently skipped some).
finish() {
	printf '\n%s: %s passed, %s failed\n' "$1" "${passed}" "${failed}"
	if [ "$((passed + failed))" -ne "$2" ]; then
		printf '%s: expected %s assertions, ran %s\n' "$1" "$2" "$((passed + failed))" >&2
		return 1
	fi
	[ "${failed}" -eq 0 ]
}
