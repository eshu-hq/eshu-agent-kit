#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/worktree-edit-guard.sh - PreToolUse hook for Edit|MultiEdit|Write.
# Refuses an edit whose target sits in the MAIN checkout of a repo that asked
# for worktree-only work. Linked worktrees (`git worktree add`) pass.
#
# Opt-in, because many kit users do not work in worktrees. A repo opts in with
# a committed marker file `.agents/require-worktree` at its own top level (a
# repo nested inside an opted-in checkout does not inherit it), or a session
# opts in with KIT_REQUIRE_WORKTREE=1 in the harness environment. The
# marker may list exempt path prefixes, one per line relative to the repo top
# (`#` starts a comment), for scratch directories the agent legitimately
# writes to from the main checkout. Gitignored paths and paths under .git/
# are always exempt. A prefix matches whole path components (`.local` covers
# `.local` and `.local/x`, never `.localx`), and `.`/`..` segments in the
# target are normalized before matching, so `.local/../src/x.go` is judged as
# `src/x.go`.
#
# A `..` that follows a symlink is read two ways, because the kernel and a
# lexically normalizing editor disagree: the kernel follows the link and steps
# up from its target, the editor collapses `..` over the whole written path
# first. The guard resolves the target both ways and denies when either lands
# on a protected main-checkout path, so an exempt prefix cannot cover a write
# that either reading puts in tracked code. A symlink as the final component is
# followed to the file a write would reach, and that file is judged too.
#
# The repo under edit is untrusted input: every git call runs with
# core.fsmonitor off and hooks disabled, so a hostile .git/config cannot run
# code from inside this guard.
#
# One rule needs no opt-in: an edit under `eshu-review/owner-orders/` is always
# refused, in any checkout, linked worktree, or repo. That directory holds the
# owner's one-push order tokens (see docs/eshu/owner-order-tokens.md); only the
# owner's prompt hook may write there, so an agent edit would be a forged order.
# It is judged on every view of the path (as written, `..` collapsed, symlinks
# followed) and case-insensitively, and it is checked before every pass-through.
#
# Fail-open contract: exits 0 for repos that did not opt in, outside a git
# repo, on missing python3/git, on unparseable stdin, on a missing file path,
# and when KIT_WORKTREE_GUARD_OFF=1 or CLAUDE_HOOK_ALLOW=1 is set. Edit and
# Write carry no command text, so the override is environment only (the denial
# message leaves that sentence out when KIT_HARNESS=muse, where the environment
# is cleared). A submodule is judged by its superproject: inside a linked
# worktree it passes.
set -uo pipefail

[ "${KIT_WORKTREE_GUARD_OFF:-0}" = "1" ] && exit 0
[ "${CLAUDE_HOOK_ALLOW:-0}" = "1" ] && exit 0
command -v python3 >/dev/null 2>&1 || exit 0
command -v git >/dev/null 2>&1 || exit 0

payload="$(cat)"
[ -n "${payload}" ] || exit 0

# Line 1: cwd. Line 2: the edited file path. A control character in either
# is refused, never stripped: stripping the newline in ".\n." turns it into
# "..", and the guard would judge a shallower path than the editor writes.
# The refusal applies only in scope. Python holds the raw strings, so it walks
# up from the nearest existing directory of both readings of the path (kernel
# and lexical) looking for the opt-in marker. It passes the edit when no marker
# is found and KIT_REQUIRE_WORKTREE is unset, or when each opted-in view sits
# in a linked worktree or outside a git repo.
parsed="$(printf '%s' "${payload}" | python3 -c '
import json, os, subprocess, sys
d = json.load(sys.stdin)
ti = d.get("tool_input")
fp = ti.get("file_path", "") if isinstance(ti, dict) else ""
cwd = d.get("cwd", "")
fp = fp if isinstance(fp, str) else ""
cwd = cwd if isinstance(cwd, str) else ""

def nearest_dir(p):
    p = os.path.dirname(p)
    while p and p != "/" and not os.path.isdir(p):
        p = os.path.dirname(p)
    return os.path.realpath(p) if os.path.isdir(p) else ""

def opted_in(w):
    while True:
        if os.path.isfile(os.path.join(w, ".agents", "require-worktree")):
            return True
        if w == "/":
            return os.environ.get("KIT_REQUIRE_WORKTREE", "0") == "1"
        w = os.path.dirname(w)

def git_dir(w, flag):
    r = subprocess.run(["git", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null",
                        "-C", w, "rev-parse", "--path-format=absolute", flag],
                       capture_output=True, text=True)
    return os.path.realpath(r.stdout.rstrip("\n")) if r.returncode == 0 else ""

def in_scope(target):
    for view in (target, os.path.normpath(target)):
        w = nearest_dir(view)
        if w and opted_in(w):
            gd = git_dir(w, "--git-dir")
            if gd and gd == git_dir(w, "--git-common-dir"):
                return True
    return False

def orders_path(p):
    return "/eshu-review/owner-orders/" in os.path.normpath(p).lower() + "/"

if fp and any(ord(c) < 32 or ord(c) == 127 for c in fp + cwd):
    target = fp if fp.startswith("/") else os.path.join(cwd, fp)
    if orders_path(target):
        print("\x01ORDERS")
    else:
        print("\x01CTRL" if target.startswith("/") and in_scope(target) else "\x01PASS")
else:
    print(cwd)
    print(fp)
' 2>/dev/null)" || exit 0
[ "${parsed}" = $'\x01PASS' ] && exit 0
orders_msg() {
	printf 'worktree-edit-guard: %s is under eshu-review/owner-orders/, where the owner'"'"'s push-order tokens live; an agent may not write there (the owner'"'"'s prompt hook mints them). Ask the owner to type `push it`, or to push from their own terminal.\n' "$1" >&2
	exit 2
}
[ "${parsed}" = $'\x01ORDERS' ] && orders_msg "the edited path"
# The sentinel starts with a control character, which real output never
# contains, so it cannot collide with a cwd.
if [ "${parsed}" = $'\x01CTRL' ]; then
	printf 'worktree-edit-guard: the edited path or cwd contains a control character (such as a newline or tab); refusing rather than guessing which path is written. Rename the path.\n' >&2
	exit 2
fi
cwd="${parsed%%$'\n'*}"
target="${parsed#*$'\n'}"
[ -n "${target}" ] || exit 0
case "${target}" in
/*) ;;
*)
	[ -n "${cwd}" ] || exit 0
	target="${cwd%/}/${target}"
	;;
esac

# git_safe ARGS...: git with the repo's code-running config switched off.
# core.fsmonitor and core.hooksPath are the knobs a hostile .git/config uses
# to execute a program when git reads the index.
git_safe() {
	git -c core.fsmonitor=false -c core.hooksPath=/dev/null "$@"
}

# resolve_once: sets dir_real and target_real from ${target}, or returns 1 when
# no ancestor directory exists. This is the kernel view: the nearest existing
# ancestor is resolved with `cd -P`, so symlinks are followed first and a `..`
# then steps up from the symlink's target. A Write may create a file in a
# directory that does not exist yet, and that unresolved tail stays as text.
resolve_once() {
	local dir tail_part
	dir="$(dirname "${target}")"
	while [ -n "${dir}" ] && [ "${dir}" != "/" ] && [ ! -d "${dir}" ]; do
		dir="$(dirname "${dir}")"
	done
	[ -d "${dir}" ] || return 1
	dir_real="$(cd -P "${dir}" 2>/dev/null && pwd -P)" || return 1
	tail_part="${target#"${dir}"}"
	target_real="${dir_real}${tail_part}"
}

# normalize_path ABS: collapses `.`, `..`, and repeated slashes lexically.
# This is the textual view of a path: it never touches the filesystem, so a
# `..` collapses against the written path whatever the components are. It is
# also applied to a resolved view's missing tail, which holds no symlinks.
normalize_path() {
	local segs seg out=() n out_path=""
	IFS=/ read -r -a segs <<<"$1"
	for seg in "${segs[@]}"; do
		case "${seg}" in
		"" | .) ;;
		..)
			n=${#out[@]}
			[ "${n}" -gt 0 ] && unset "out[$((n - 1))]"
			out=("${out[@]+"${out[@]}"}")
			;;
		*) out+=("${seg}") ;;
		esac
	done
	for seg in "${out[@]+"${out[@]}"}"; do
		out_path="${out_path}/${seg}"
	done
	printf '%s\n' "${out_path:-/}"
}

# resolve_view: resolve_once, then clean up what survives as text. A `..`, `.`,
# or doubled slash after a component that does not exist yet is normalized, and
# the result is resolved again so a symlink that the collapsed path now crosses
# is followed too. Leaves the view in dir_real/target_real.
resolve_view() {
	resolve_once || return 1
	case "${target_real}/" in
	*/../* | */./* | *//*)
		target="$(normalize_path "${target_real}")"
		resolve_once || return 1
		;;
	esac
}

# follow_final: when the resolved target is itself a symlink (dangling or not),
# a write goes through it to the link's final target. Re-resolves ${target} as
# that final path, leaving the view in dir_real/target_real. Returns 1 when the
# target is not a symlink or cannot be followed.
follow_final() {
	local final
	[ -L "${target_real}" ] || return 1
	final="$(python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "${target_real}" 2>/dev/null)" || return 1
	[ -n "${final}" ] || return 1
	target="${final}"
	resolve_once
}

# is_linked_worktree DIR: 0 when DIR belongs to a linked worktree, whose git
# dir sits under <common>/worktrees/<name> instead of being the common dir.
is_linked_worktree() {
	local gd cd_
	gd="$(git_safe -C "$1" rev-parse --git-dir 2>/dev/null)" || return 1
	cd_="$(git_safe -C "$1" rev-parse --git-common-dir 2>/dev/null)" || return 1
	gd="$(cd "$1" && cd "${gd}" 2>/dev/null && pwd -P)" || return 1
	cd_="$(cd "$1" && cd "${cd_}" 2>/dev/null && pwd -P)" || return 1
	[ "${gd}" != "${cd_}" ]
}

# judge: decides one resolved view (dir_real, target_real). Returns 0 to allow
# and 1 to deny; on deny it leaves the printable path in deny_rel and the repo
# top in deny_top.
judge() {
	local marker walk top top_real super rel line

	# Opt-in check first, in pure bash, so repos that did not opt in never pay
	# for a git call.
	marker=""
	walk="${dir_real}"
	while [ -n "${walk}" ]; do
		if [ -f "${walk}/.agents/require-worktree" ]; then
			marker="${walk}/.agents/require-worktree"
			break
		fi
		[ "${walk}" = "/" ] && break
		walk="$(dirname "${walk}")"
	done
	if [ -z "${marker}" ] && [ "${KIT_REQUIRE_WORKTREE:-0}" != "1" ]; then
		return 0
	fi

	top="$(git_safe -C "${dir_real}" rev-parse --show-toplevel 2>/dev/null)" || return 0
	top_real="$(cd "${top}" 2>/dev/null && pwd -P)" || return 0

	# The prefilter walk crosses repository boundaries, so an independent repo
	# nested under an opted-in checkout would inherit the marker. Opt-in is
	# decided at the resolved top of the repo that owns the file, or by the
	# environment.
	marker="${top_real}/.agents/require-worktree"
	if [ ! -f "${marker}" ]; then
		marker=""
		[ "${KIT_REQUIRE_WORKTREE:-0}" = "1" ] || return 0
	fi

	# A submodule has its own git dir, which equals its common dir even inside
	# a linked worktree; judge it by the superproject instead.
	super="$(git_safe -C "${dir_real}" rev-parse --show-superproject-working-tree 2>/dev/null || true)"
	if [ -n "${super}" ]; then
		is_linked_worktree "${super}" && return 0
	else
		is_linked_worktree "${dir_real}" && return 0
	fi

	case "${target_real}" in
	"${top_real}"/*) ;;
	*) return 0 ;;
	esac
	rel="${target_real#"${top_real}"/}"
	case "${rel}" in
	.git | .git/*) return 0 ;;
	esac

	# Exempt prefixes from the marker, then gitignored paths.
	if [ -n "${marker}" ]; then
		while IFS= read -r line || [ -n "${line}" ]; do
			line="${line%%#*}"
			line="${line#"${line%%[![:space:]]*}"}"
			line="${line%"${line##*[![:space:]]}"}"
			while [ "${line}" != "${line%/}" ]; do line="${line%/}"; done
			[ -n "${line}" ] || continue
			case "${rel}" in
			"${line}" | "${line}"/*) return 0 ;;
			esac
		done <"${marker}"
	fi
	git_safe -C "${dir_real}" check-ignore -q -- "${target_real}" 2>/dev/null && return 0

	deny_rel="${rel}"
	deny_top="${top_real}"
	return 1
}

# check_view: judges the current view (dir_real, target_real) once. Returns 1
# when it is denied. Views that resolve to a path already judged are skipped.
seen=""
deny_rel=""
deny_top=""
check_view() {
	case "${seen}" in
	*$'\n'"${target_real}"$'\n'*) return 0 ;;
	esac
	seen="${seen}"$'\n'"${target_real}"$'\n'
	judge
}

# Judge the target under both readings of `..` and deny when either one lands
# on a protected main-checkout path. P is the kernel view of the path as
# written. L collapses `..` over the whole absolute path first and then resolves
# the result the kernel way. A final symlink is followed in either view and the
# path it leads to is judged too. Allow only when every view that resolves is
# allowed.
orig_target="${target}"
denied=0
# is_orders_path PATH: succeeds when PATH sits in or at the owner-orders
# directory. Lower-cased, because macOS file systems ignore case.
is_orders_path() {
	local low
	low="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
	case "${low}/" in
	*/eshu-review/owner-orders/*) return 0 ;;
	esac
	return 1
}
is_orders_path "$(normalize_path "${orig_target}")" && orders_msg "${orig_target}"
for mode in P L; do
	target="${orig_target}"
	[ "${mode}" = "L" ] && target="$(normalize_path "${orig_target}")"
	resolve_view || continue
	is_orders_path "${target_real}" && orders_msg "${target_real}"
	check_view || {
		denied=1
		break
	}
	if follow_final; then
		is_orders_path "${target_real}" && orders_msg "${target_real}"
		check_view || {
			denied=1
			break
		}
	fi
done
[ "${denied}" -eq 1 ] || exit 0

# Muse clears the hook environment, so an env override cannot reach the hook
# there: name only the marker-prefix remedy for a Muse session.
override="; one-off override: start the session with CLAUDE_HOOK_ALLOW=1 in its environment"
[ "${KIT_HARNESS:-}" = "muse" ] && override=""
printf 'worktree-edit-guard: %s is in the main checkout of %s, which requires worktree-only edits. Create a worktree (git worktree add) and edit there. Scratch paths can be listed in .agents/require-worktree%s.\n' "${deny_rel}" "${deny_top}" "${override}" >&2
exit 2
