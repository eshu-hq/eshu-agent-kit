# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
# Keep a repo install invisible to `git status` (#206). Sourced by
# install.sh; extracted to keep the entrypoint under the 500-line cap.
# shellcheck shell=bash
#
# Only exact kit-owned entries found on disk are recorded, never whole
# parent directories, so consumer files under the same trees stay
# visible. Entries live in a per-prefix managed block in the repo's
# .git/info/exclude (local, never committed; resolved into the common
# git dir so linked worktrees share it). The tracked .gitignore is
# never touched and .agent-kit-version stays visible for committing.

KIT_EXCLUDE_BEGIN="# >>> eshu-agent-kit installed paths (managed by install.sh; do not edit) >>>"
KIT_EXCLUDE_END="# <<< eshu-agent-kit installed paths <<<"
KIT_EXCLUDE_START="# eshu-agent-kit:start "
KIT_EXCLUDE_STOP="# eshu-agent-kit:end "

# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/install-exclude-scan.sh"

kit_git() {
	env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE git "$@"
}

kit_exclude_file() {
	local target="$1" rel
	command -v git >/dev/null 2>&1 || return 0
	[ -d "$target" ] || return 0
	[ "$(kit_git -C "$target" rev-parse --is-inside-work-tree 2>/dev/null)" = true ] || return 0
	rel="$(kit_git -C "$target" rev-parse --git-path info/exclude 2>/dev/null)" || return 0
	[ -n "$rel" ] || return 0
	case "$rel" in
	/*) printf '%s\n' "$rel" ;;
	*) printf '%s/%s\n' "$target" "$rel" ;;
	esac
}

kit_exclude_prefix() {
	kit_git -C "$1" rev-parse --show-prefix 2>/dev/null || printf ''
}

kit_exclude_key() {
	local prefix="$1"
	prefix="${prefix%/}"
	if [ -z "$prefix" ]; then
		printf '.\n'
	else
		printf '%s\n' "$prefix"
	fi
}

kit_escape_path() {
	local s="$1"
	s="${s//\\/\\\\}"
	s="${s//\[/\\\[}"
	s="${s//\]/\\\]}"
	s="${s//\*/\\\*}"
	s="${s//\?/\\\?}"
	printf '%s' "$s"
}

kit_exclude_resolve_dest() {
	local dest="$1" raw dir hops=0
	while [ -L "$dest" ]; do
		hops=$((hops + 1))
		if [ "$hops" -gt 32 ]; then
			echo "error: symlink loop resolving $1 (more than 32 hops); refusing to edit" >&2
			return 1
		fi
		raw="$(readlink "$dest")" || break
		case "$raw" in
		/*) dest="$raw" ;;
		*)
			dir="$(dirname "$dest")"
			dest="$dir/$raw"
			;;
		esac
	done
	printf '%s\n' "$dest"
}

kit_exclude_validate() {
	[ -f "$1" ] || return 0
	KIT_EXCLUDE_BEGIN="$KIT_EXCLUDE_BEGIN" KIT_EXCLUDE_END="$KIT_EXCLUDE_END" \
		KIT_EXCLUDE_START="$KIT_EXCLUDE_START" KIT_EXCLUDE_STOP="$KIT_EXCLUDE_STOP" awk '
		BEGIN { legacy = 0; cur = ""; bad = 0
			sb = ENVIRON["KIT_EXCLUDE_BEGIN"]; se = ENVIRON["KIT_EXCLUDE_END"]
			sp = ENVIRON["KIT_EXCLUDE_START"]; ep = ENVIRON["KIT_EXCLUDE_STOP"] }
		$0 == sb { if (legacy || cur != "") bad = 1; legacy = 1; next }
		$0 == se { if (!legacy) bad = 1; legacy = 0; next }
		index($0, sp) == 1 { if (legacy || cur != "") bad = 1
			cur = substr($0, length(sp) + 1); next }
		index($0, ep) == 1 { if (cur == "" || substr($0, length(ep) + 1) != cur) bad = 1
			cur = ""; next }
		END { if (legacy || cur != "" || bad) exit 1 }
	' "$1"
}

# Print file without the legacy block and without the block for <key>.
# Keys match exactly: "root" is a real root/ subdirectory install, so
# key "." (repo root) must never strip or absorb its block.
kit_exclude_strip_key() {
	[ -f "$1" ] || return 0
	KIT_EXCLUDE_BEGIN="$KIT_EXCLUDE_BEGIN" KIT_EXCLUDE_END="$KIT_EXCLUDE_END" \
		KIT_EXCLUDE_START="$KIT_EXCLUDE_START" KIT_EXCLUDE_STOP="$KIT_EXCLUDE_STOP" \
		KIT_EXCLUDE_KEY="$2" awk '
		BEGIN { skip = 0
			sb = ENVIRON["KIT_EXCLUDE_BEGIN"]; se = ENVIRON["KIT_EXCLUDE_END"]
			sp = ENVIRON["KIT_EXCLUDE_START"]; ep = ENVIRON["KIT_EXCLUDE_STOP"]
			key = ENVIRON["KIT_EXCLUDE_KEY"] }
		$0 == sb { skip = 1; next }
		$0 == se { skip = 0; next }
		index($0, sp) == 1 { k = substr($0, length(sp) + 1)
			if (k == key) skip = 2
			if (skip) next; print; next }
		index($0, ep) == 1 { if (skip == 2) { skip = 0; next }
			if (!skip) print; next }
		!skip { print }
	' "$1"
}

kit_exclude_block_entries() {
	[ -f "$1" ] || return 0
	KIT_EXCLUDE_START="$KIT_EXCLUDE_START" KIT_EXCLUDE_STOP="$KIT_EXCLUDE_STOP" \
		KIT_EXCLUDE_KEY="$2" awk '
		BEGIN { inside = 0; sp = ENVIRON["KIT_EXCLUDE_START"]
			ep = ENVIRON["KIT_EXCLUDE_STOP"]; key = ENVIRON["KIT_EXCLUDE_KEY"] }
		index($0, sp) == 1 { k = substr($0, length(sp) + 1)
			inside = (k == key); next }
		index($0, ep) == 1 { inside = 0; next }
		inside && index($0, "# eshu-agent-kit:blob ") != 1 { print }
	' "$1"
}

kit_exclude_atomic_write() {
	local dest="$1" content="$2" dir tmp mode
	dest="$(kit_exclude_resolve_dest "$dest")" || return 1
	dir="$(dirname "$dest")"
	mkdir -p "$dir" || return 1
	if [ -e "$dest" ] && [ ! -w "$dest" ]; then
		echo "error: exclude file is not writable: $dest" >&2
		return 1
	fi
	mode="0644"
	if [ -e "$dest" ]; then
		mode="$(stat -c %a "$dest" 2>/dev/null || stat -f %Lp "$dest" 2>/dev/null || printf '644')"
		case "$mode" in *[!0-9]* | '') mode="0644" ;; esac
	fi
	tmp="$(mktemp "$dir/.kit-exclude-XXXXXX")" || return 1
	if ! cat "$content" >"$tmp" || ! chmod "$mode" "$tmp" || ! mv -f "$tmp" "$dest"; then
		rm -f "$tmp"
		echo "error: failed to update $dest" >&2
		return 1
	fi
}

# True when <resolved> lives under any kit checkout (this one or a
# sibling worktree's), proved by kit-only files at an ancestor root.
kit_resolved_in_any_kit() {
	local d i=0
	d="$(dirname "$1")"
	while [ "$i" -lt 8 ]; do
		if [ -f "$d/install.sh" ] && [ -f "$d/agents/roles.json" ] && [ -f "$d/agents/agent-roles.py" ]; then
			return 0
		fi
		[ "$d" = / ] && break
		d="$(dirname "$d")"
		i=$((i + 1))
	done
	return 1
}

# kit_exclude_owned <path> [kit-source] -- ownership proof shared with
# prune/uninstall when available, with a self-contained fallback.
kit_exclude_owned() {
	local e="$1" src="${2:-}" raw resolved dir kit_real=""
	if [ -L "$e" ]; then
		if declare -F prune_owns_entry >/dev/null 2>&1 && prune_owns_entry "$e"; then
			return 0
		fi
		raw="$(readlink "$e")" || return 1
		if [[ $raw == "${KIT_DIR:-/nonexistent-kit-dir}"/* && $raw != */../* && $raw != */.. && $raw != */./* && $raw != */. ]]; then return 0; fi
		case "$raw" in
		/*) dir="$(dirname "$raw")" ;;
		*) dir="$(dirname "$e")/$(dirname "$raw")" ;;
		esac
		resolved=""
		if [ -d "$dir" ]; then
			resolved="$(cd "$dir" 2>/dev/null && pwd -P)/$(basename "$raw")"
		fi
		if [ -n "${KIT_DIR:-}" ] && [ -d "$KIT_DIR" ]; then
			kit_real="$(cd "$KIT_DIR" 2>/dev/null && pwd -P)"
		fi
		if [ -n "${KIT_DIR:-}" ]; then
			case "$resolved" in "$KIT_DIR"/*) return 0 ;; esac
		fi
		if [ -n "$kit_real" ]; then
			case "$resolved" in "$kit_real"/*) return 0 ;; esac
		fi
		if [ -n "$resolved" ] && kit_resolved_in_any_kit "$resolved"; then
			return 0
		fi
		case "$resolved" in ?*) return 1 ;; esac
		case "$raw" in
		*/eshu-agent-kit*/* | eshu-agent-kit*/*) return 0 ;;
		esac
		return 1
	elif [ -f "$e" ]; then
		if [ -n "$src" ]; then
			[ -f "$src" ] && cmp -s "$e" "$src"
			return $?
		fi
		return 1
	elif [ -d "$e" ]; then
		if declare -F uninstall_alias_dir >/dev/null 2>&1 && uninstall_alias_dir "$e"; then
			return 0
		fi
		if [ -f "$e/.kit-alias" ]; then
			case "$(cat "$e/.kit-alias" 2>/dev/null)" in
			"alias=$(basename "$e") source="?*) return 0 ;;
			esac
		fi
		return 1
	fi
	return 1
}

kit_exclude_kit_dir() {
	if [ -n "${KIT_DIR:-}" ]; then
		printf '%s\n' "$KIT_DIR"
	else
		(cd "$(dirname "${BASH_SOURCE[0]}")/../.." 2>/dev/null && pwd -P)
	fi
}

# Convert target-relative entries to escaped repo-relative patterns.
kit_exclude_patterns() {
	local prefix="$1" rel
	while IFS= read -r rel || [ -n "$rel" ]; do
		[ -n "$rel" ] || continue
		printf '/%s\n' "$(kit_escape_path "$prefix$rel")"
	done
}

kit_canon_dir() {
	[ -d "$1" ] || return 1
	(cd "$1" 2>/dev/null && pwd -P)
}

# Resolve a gitdir reported in place of its worktree (submodule or
# --separate-git-dir) via core.worktree, when git recorded one.
kit_resolve_gitdir_worktree() {
	local gd="$1" wt
	wt="$(kit_git --git-dir="$gd" config --get core.worktree 2>/dev/null)" || return 1
	[ -n "$wt" ] || return 1
	case "$wt" in /*) : ;; *) wt="$gd/$wt" ;; esac
	kit_canon_dir "$wt"
}

# Newline-delimited dedupe: worktree paths may contain spaces ("wt 2"
# must not shadow "wt"), so a space-delimited seen-list is unsafe.
kit_candidate_seen() {
	if [ -n "${KIT_SEEN_CANDIDATES:-}" ] && printf '%s' "$KIT_SEEN_CANDIDATES" | grep -F -x -q -- "$1"; then
		return 0
	fi
	KIT_SEEN_CANDIDATES="${KIT_SEEN_CANDIDATES:-}$1
"
	return 1
}

# Undo kit_escape_path for one stored pattern.
kit_unescape_path() {
	local s="$1" out="" i=0 c
	case "$s" in *\\*) ;; *)
		printf '%s' "$s"
		return 0
		;;
	esac
	while [ "$i" -lt "${#s}" ]; do
		c="${s:i:1}"
		if [ "$c" = "\\" ] && [ "$((i + 1))" -lt "${#s}" ]; then
			i=$((i + 1))
			c="${s:i:1}"
		fi
		out="${out}${c}"
		i=$((i + 1))
	done
	printf '%s' "$out"
}

# Set KIT_ROOTS to canonical roots of every enumerable worktree of
# <target>'s repo (its own root first, each once). A worktree git
# reports only as a gitdir (main under --separate-git-dir) with no
# core.worktree cannot be enumerated; unless it is the target's own
# placeholder, also set KIT_PRESERVE_UNSEEN=1. Globals, not stdout:
# command substitution would lose the flag in a subshell.
kit_worktree_roots() {
	local target="$1" top tgd wt line wtop resolved bare cand
	KIT_ROOTS=""
	KIT_ROOTS_FOR="$target"
	KIT_PRESERVE_UNSEEN=0
	KIT_SEEN_CANDIDATES=""
	top="$(kit_git -C "$target" rev-parse --show-toplevel 2>/dev/null || true)"
	tgd="$(kit_git -C "$target" rev-parse --absolute-git-dir 2>/dev/null || true)"
	if [ -n "$top" ]; then
		cand="$(kit_canon_dir "$top" 2>/dev/null || printf '%s' "$top")"
		kit_candidate_seen "$cand" || KIT_ROOTS="${cand}
"
	fi
	while IFS= read -r line || [ -n "$line" ]; do
		case "$line" in
		worktree\ *)
			wt="${line#worktree }"
			wtop="$(kit_git -C "$wt" rev-parse --show-toplevel 2>/dev/null || true)"
			resolved=""
			if [ -n "$wtop" ] && [ "$(kit_canon_dir "$wtop" 2>/dev/null)" = "$(kit_canon_dir "$wt" 2>/dev/null)" ]; then
				resolved="$wt"
			else
				resolved="$(kit_resolve_gitdir_worktree "$wt" 2>/dev/null || true)"
			fi
			if [ -n "$resolved" ]; then
				cand="$(kit_canon_dir "$resolved" 2>/dev/null || printf '%s' "$resolved")"
				kit_candidate_seen "$cand" || KIT_ROOTS="${KIT_ROOTS}${cand}
"
			else
				bare="$(kit_git --git-dir="$wt" config --get core.bare 2>/dev/null || true)"
				if [ -d "$wt" ] && [ "$bare" != true ] && { [ -z "$tgd" ] || [ "$(kit_canon_dir "$wt" 2>/dev/null)" != "$(kit_canon_dir "$tgd" 2>/dev/null)" ]; }; then
					KIT_PRESERVE_UNSEEN=1
				fi
			fi
			;;
		esac
	done < <(kit_git -C "$target" worktree list --porcelain 2>/dev/null)
}

# kit_remaining_patterns <target> <prefix> <old-file> -- of the block's
# patterns, print those still kit-owned in target or a sibling. Only
# each entry's own path is probed, so this stays fast inside the lock.
# A consumer replacement in any enumerable tree drops the entry even
# when an unseen worktree exists; absence everywhere keeps it then.
kit_remaining_patterns() {
	local target="$1" prefix="$2" old="$3" roots pat repo_rel trel root p kept replaced
	[ -s "$old" ] || return 0
	if [ "${KIT_ROOTS_FOR:-}" != "$target" ]; then kit_worktree_roots "$target"; fi
	roots="${KIT_ROOTS:-}"
	[ -n "$roots" ] || roots="$(kit_canon_dir "$target" 2>/dev/null || printf '%s' "$target")"
	while IFS= read -r pat || [ -n "$pat" ]; do
		[ -n "$pat" ] || continue
		case "$pat" in *\\*) repo_rel="$(kit_unescape_path "${pat#/}")" ;; *) repo_rel="${pat#/}" ;; esac
		repo_rel="${repo_rel%/}"
		case "$repo_rel" in
		"$prefix"*) trel="${repo_rel#"$prefix"}" ;;
		*)
			printf '%s\n' "$pat"
			continue
			;;
		esac
		kept=0
		replaced=0
		while IFS= read -r root || [ -n "$root" ]; do
			[ -n "$root" ] || continue
			p="$root/$repo_rel"
			if [ -e "$p" ] || [ -L "$p" ]; then
				if kit_owned_at "$p" "$trel"; then
					kept=1
					break
				fi
				replaced=1
			fi
		done <<<"$roots"
		if [ "$kept" = 1 ] || { [ "${KIT_PRESERVE_UNSEEN:-0}" = 1 ] && [ "$replaced" = 0 ]; }; then
			printf '%s\n' "$pat"
		fi
	done <"$old" | LC_ALL=C sort -u
}

# Locked read-modify-write of one prefix block. With <target> given, all
# remaining-pattern computation happens inside the lock: install unions
# <patterns-file> with only those old entries still kit-owned somewhere,
# and uninstall replaces the block with the inside-lock remaining set.
kit_exclude_update_block() {
	local file="$1" key="$2" mode="$3" patterns="${4:-}"
	local target="${5:-}" prefix="${6:-}" dest lock
	dest="$(kit_exclude_resolve_dest "$file")" || return 1
	lock="${dest}.kit-lock"
	(
		acquired=0
		workdir=""
		# shellcheck disable=SC2329 # invoked via the traps below
		cleanup() {
			# Clear state at once: a signal trap runs cleanup and
			# then the EXIT trap runs it again, and a second rmdir
			# could remove a lock another process just acquired.
			if [ "$acquired" = 1 ]; then
				acquired=0
				rmdir "$lock" 2>/dev/null || true
			fi
			if [ -n "$workdir" ]; then
				rm -rf "$workdir"
				workdir=""
			fi
		}
		trap cleanup EXIT
		trap 'cleanup; exit 129' HUP
		trap 'cleanup; exit 130' INT
		trap 'cleanup; exit 143' TERM
		mkdir -p "$(dirname "$dest")" || exit 1
		i=0
		tries="${KIT_EXCLUDE_LOCK_TRIES:-600}" # default 60s at 0.1s/tick (16 parallel installs need >10s); env shortens it for lock-timeout tests only
		case "$tries" in *[!0-9]* | '' | 0) tries=600 ;; esac
		while ! mkdir "$lock" 2>/dev/null; do
			i=$((i + 1))
			if [ "$i" -ge "$tries" ]; then
				echo "error: timed out waiting for exclude lock: $lock; if no install is running, remove the stale lock dir with: rmdir \"$lock\"" >&2
				exit 1
			fi
			sleep 0.1
		done
		acquired=1
		if ! kit_exclude_validate "$dest"; then
			echo "error: malformed eshu-agent-kit block in $dest (missing end marker); refusing to edit" >&2
			exit 1
		fi
		workdir="$(mktemp -d)" || exit 1
		kit_exclude_strip_key "$dest" "$key" >"$workdir/content"
		kit_exclude_block_entries "$dest" "$key" >"$workdir/old"
		kit_exclude_block_blobs "$dest" "$key" >"$workdir/oldblobs"
		KIT_BLOBS_FILE="$workdir/oldblobs"
		KIT_BLOBS_PREFIX="$prefix"
		if [ -n "$target" ]; then
			kit_worktree_roots "$target"
			kit_remaining_patterns "$target" "$prefix" "$workdir/old" >"$workdir/allowed"
			# Intersect with the old block (an empty -f file is
			# undefined on BSD grep, so guard it): neither mode may
			# keep or add a pattern that was not already excluded.
			if [ -s "$workdir/allowed" ]; then
				grep -F -x -f "$workdir/allowed" "$workdir/old" >"$workdir/kept" || true
			else
				: >"$workdir/kept"
			fi
		else
			cp "$workdir/old" "$workdir/kept"
		fi
		if [ "$mode" = install ]; then
			if [ -n "$patterns" ] && [ -f "$patterns" ]; then
				cat "$workdir/kept" "$patterns" | LC_ALL=C sort -u >"$workdir/merged"
			else
				LC_ALL=C sort -u "$workdir/kept" >"$workdir/merged"
			fi
		elif [ -n "$target" ]; then
			LC_ALL=C sort -u "$workdir/kept" >"$workdir/merged"
		else
			LC_ALL=C sort -u "$patterns" >"$workdir/merged"
		fi
		if [ -s "$workdir/merged" ]; then
			kit_exclude_collect_blobs "$target" "$workdir/merged" "$workdir/oldblobs" >"$workdir/blobs"
			{
				printf '%s%s\n' "$KIT_EXCLUDE_START" "$key"
				cat "$workdir/merged" "$workdir/blobs"
				printf '%s%s\n' "$KIT_EXCLUDE_STOP" "$key"
			} >>"$workdir/content"
		fi
		kit_exclude_atomic_write "$dest" "$workdir/content" || exit 1
	)
}

exclude_installed_paths() { # <target> [parts]
	local target="$1" parts="${2-${KIT_EXCLUDE_PARTS:-all}}" file prefix key patterns
	file="$(kit_exclude_file "$target")"
	[ -n "$file" ] || return 0
	prefix="$(kit_exclude_prefix "$target")"
	key="$(kit_exclude_key "$prefix")"
	patterns="$(mktemp)" || return 1
	kit_installed_entries "$target" "$parts" | kit_exclude_patterns "$prefix" | LC_ALL=C sort -u >"$patterns"
	if ! kit_exclude_update_block "$file" "$key" install "$patterns" "$target" "$prefix"; then
		rm -f "$patterns"
		echo "error: failed to update $file" >&2
		return 1
	fi
	rm -f "$patterns"
}

unexclude_installed_paths() {
	local target="$1" file prefix key patterns
	file="$(kit_exclude_file "$target")"
	[ -n "$file" ] || return 0
	[ -e "$file" ] || [ -L "$file" ] || return 0
	prefix="$(kit_exclude_prefix "$target")"
	key="$(kit_exclude_key "$prefix")"
	patterns="$(mktemp)" || return 1
	if ! kit_exclude_update_block "$file" "$key" uninstall "$patterns" "$target" "$prefix"; then
		rm -f "$patterns"
		echo "error: failed to update $file" >&2
		return 1
	fi
	rm -f "$patterns"
}
